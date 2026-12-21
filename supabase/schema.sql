-- simple complex: let Grok (or any assistant that makes web requests) read your modes, tasks
-- and time, and suggest changes. Same shape as Uptempo's coach keys and Print Run's Your AI.
--
-- The phone signs in anonymously (no account screen) and uploads a summary after changes.
-- You make a key in the app; only its hash is kept. The assistant passes the key to
-- ai_read, ai_send and ai_suggestions. Nothing it sends changes anything: each suggestion
-- waits until you tap Add or Let go in the app.
--
-- Run once in the Supabase SQL editor (or through the management API). Safe to run again.

create extension if not exists pgcrypto with schema extensions;

-- ---------- the summary the phone uploads ----------
create table if not exists public.snapshots (
  user_id uuid primary key references auth.users(id) on delete cascade,
  data jsonb not null,
  pushed_at timestamptz not null default now(),
  last_read_at timestamptz
);

-- ---------- keys ----------
create table if not exists public.ai_keys (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  label text not null default 'Grok' check (char_length(label) between 1 and 40),
  can_read boolean not null default true,
  key_hash text not null unique,
  created_at timestamptz not null default now(),
  last_used_at timestamptz,
  revoked boolean not null default false
);
create index if not exists ai_keys_user_idx on public.ai_keys (user_id, created_at desc);

-- ---------- suggestions ----------
create table if not exists public.suggestions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  key_id uuid references public.ai_keys(id) on delete set null,
  from_label text,
  type text not null check (type in ('add_tasks','move_task','daily_target','auto_switch')),
  payload jsonb not null,
  note text check (char_length(note) <= 300),
  status text not null default 'waiting' check (status in ('waiting','added','let_go')),
  created_at timestamptz not null default now(),
  decided_at timestamptz
);
create index if not exists suggestions_user_idx on public.suggestions (user_id, status, created_at desc);

alter table public.snapshots enable row level security;
alter table public.ai_keys enable row level security;
alter table public.suggestions enable row level security;

drop policy if exists snapshots_own on public.snapshots;
create policy snapshots_own on public.snapshots for select to authenticated using (user_id = auth.uid());
drop policy if exists ai_keys_own on public.ai_keys;
create policy ai_keys_own on public.ai_keys for select to authenticated using (user_id = auth.uid());
drop policy if exists suggestions_own on public.suggestions;
create policy suggestions_own on public.suggestions for select to authenticated using (user_id = auth.uid());

-- ---------- called by the app (signed in) ----------

-- Upload the latest summary.
create or replace function public.push_snapshot(p_data jsonb)
returns timestamptz language plpgsql security definer set search_path = public as $$
declare t timestamptz := now();
begin
  if auth.uid() is null then raise exception 'sign in first'; end if;
  if jsonb_typeof(p_data) is distinct from 'object' then raise exception 'data must be an object'; end if;
  if pg_column_size(p_data) > 500000 then raise exception 'summary too large'; end if;
  insert into public.snapshots (user_id, data, pushed_at) values (auth.uid(), p_data, t)
  on conflict (user_id) do update set data = excluded.data, pushed_at = excluded.pushed_at;
  return t;
end $$;

-- A new key. The raw key comes back once and is never kept.
create or replace function public.create_ai_key(p_label text, p_read boolean)
returns text language plpgsql security definer set search_path = public, extensions as $$
declare raw text; l text := nullif(trim(coalesce(p_label, '')), '');
begin
  if auth.uid() is null then raise exception 'sign in first'; end if;
  if (select count(*) from public.ai_keys where user_id = auth.uid() and not revoked) >= 10 then
    raise exception 'That''s ten keys. Revoke one first.';
  end if;
  raw := 'sck_' || encode(extensions.gen_random_bytes(24), 'hex');
  insert into public.ai_keys (user_id, label, can_read, key_hash)
  values (auth.uid(), left(coalesce(l, 'Grok'), 40), coalesce(p_read, true), encode(extensions.digest(raw, 'sha256'), 'hex'));
  return raw;
end $$;

create or replace function public.revoke_ai_key(p_id uuid)
returns void language sql security definer set search_path = public as $$
  update public.ai_keys set revoked = true where id = p_id and user_id = auth.uid();
$$;

-- Add or Let go. The app applies an added suggestion on the phone itself.
create or replace function public.decide_suggestion(p_id uuid, p_add boolean)
returns void language sql security definer set search_path = public as $$
  update public.suggestions set status = case when p_add then 'added' else 'let_go' end, decided_at = now()
   where id = p_id and user_id = auth.uid() and status = 'waiting';
$$;

-- ---------- called by the assistant (with a key) ----------

create or replace function public._key_user(p_token text, p_need_read boolean, out uid uuid, out kid uuid, out klabel text)
language plpgsql security definer set search_path = public, extensions as $$
declare r public.ai_keys;
begin
  select * into r from public.ai_keys
   where key_hash = encode(extensions.digest(coalesce(p_token, ''), 'sha256'), 'hex') and not revoked;
  if not found then raise exception 'invalid key'; end if;
  if p_need_read and not r.can_read then raise exception 'this key can only send suggestions'; end if;
  update public.ai_keys set last_used_at = now() where id = r.id;
  uid := r.user_id; kid := r.id; klabel := r.label;
end $$;

-- Read the latest summary: modes, projects, open and done tasks, time today, this week and lately.
create or replace function public.ai_read(p_token text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare k record; j jsonb; t timestamptz;
begin
  select * into k from public._key_user(p_token, true);
  update public.snapshots set last_read_at = now() where user_id = k.uid returning data, pushed_at into j, t;
  if j is null then return jsonb_build_object('error', 'The app has not uploaded a summary yet. Open simple complex once.'); end if;
  return j || jsonb_build_object('uploaded_at', t);
end $$;

-- Send a suggestion. It waits until the person taps Add or Let go.
--   add_tasks:    {"mode":"Build","project":"Print Run","tasks":["Draft the launch post","Fix the share sheet"]}
--   move_task:    {"task_id":"<id from ai_read>","mode":"Admin","project":null}
--   daily_target: {"mode":"Build","minutes":180}
--   auto_switch:  {"mode":"Work","times":[{"time":"09:00","days":"weekdays"}]}   days: weekdays | everyDay | weekends
create or replace function public.ai_send(p_token text, p_type text, p_payload jsonb, p_note text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare k record; sid uuid;
begin
  select * into k from public._key_user(p_token, false);
  if p_type not in ('add_tasks','move_task','daily_target','auto_switch') then
    raise exception 'unknown type %, use add_tasks, move_task, daily_target or auto_switch', p_type;
  end if;
  if jsonb_typeof(p_payload) is distinct from 'object' then raise exception 'payload must be an object'; end if;
  if pg_column_size(p_payload) > 20000 then raise exception 'payload too large'; end if;
  if p_type = 'add_tasks' and (jsonb_typeof(p_payload->'tasks') is distinct from 'array' or jsonb_array_length(p_payload->'tasks') = 0) then
    raise exception 'add_tasks needs a non-empty tasks array';
  end if;
  if (select count(*) from public.suggestions where user_id = k.uid and status = 'waiting') >= 40 then
    raise exception 'Forty suggestions are already waiting. Let the person catch up first.';
  end if;
  insert into public.suggestions (user_id, key_id, from_label, type, payload, note)
  values (k.uid, k.kid, k.klabel, p_type, p_payload, left(p_note, 300)) returning id into sid;
  return jsonb_build_object('ok', true, 'id', sid, 'status', 'waiting');
end $$;

-- See what happened to recent suggestions.
create or replace function public.ai_suggestions(p_token text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare k record; j jsonb;
begin
  select * into k from public._key_user(p_token, false);
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'type', type, 'payload', payload, 'note', note, 'status', status,
                                               'created_at', created_at, 'decided_at', decided_at) order by created_at desc), '[]'::jsonb)
    into j from (select * from public.suggestions where user_id = k.uid order by created_at desc limit 30) s;
  return j;
end $$;

-- ---------- who can call what ----------
revoke all on function public._key_user(text, boolean) from public, anon, authenticated;
revoke all on function public.push_snapshot(jsonb) from public, anon;
revoke all on function public.create_ai_key(text, boolean) from public, anon;
revoke all on function public.revoke_ai_key(uuid) from public, anon;
revoke all on function public.decide_suggestion(uuid, boolean) from public, anon;
grant execute on function public.push_snapshot(jsonb) to authenticated;
grant execute on function public.create_ai_key(text, boolean) to authenticated;
grant execute on function public.revoke_ai_key(uuid) to authenticated;
grant execute on function public.decide_suggestion(uuid, boolean) to authenticated;
revoke all on function public.ai_read(text) from public;
revoke all on function public.ai_send(text, text, jsonb, text) from public;
revoke all on function public.ai_suggestions(text) from public;
grant execute on function public.ai_read(text) to anon, authenticated;
grant execute on function public.ai_send(text, text, jsonb, text) to anon, authenticated;
grant execute on function public.ai_suggestions(text) to anon, authenticated;
