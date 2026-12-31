-- simple complex: let Grok (or any assistant that makes web requests) read your modes, tasks
-- and time, and suggest changes. Same shape as Uptempo's coach keys and Print Run's Your AI.
--
-- Everything is named sc_ so it can live in a project shared with another app (it touches
-- nothing else, and needs no auth settings). The phone identifies itself with a random
-- device code it keeps in its keychain; only its hash is stored. The phone uploads a
-- summary after changes. You make a key in the app; only its hash is kept. The assistant
-- passes the key to sc_read, sc_send and sc_suggestions. Nothing it sends changes
-- anything: each suggestion waits until you tap Add or Let go in the app.
--
-- No table is readable directly: row security is on with no policies, and every call goes
-- through the functions below.
--
-- Run once in the Supabase SQL editor (or through the management API). Safe to run again.

create extension if not exists pgcrypto with schema extensions;

-- ---------- devices (one per phone) ----------
create table if not exists public.sc_devices (
  id uuid primary key default gen_random_uuid(),
  secret_hash text not null unique,
  created_at timestamptz not null default now(),
  last_seen_at timestamptz not null default now()
);
create index if not exists sc_devices_created_idx on public.sc_devices (created_at);

-- ---------- the summary the phone uploads ----------
create table if not exists public.sc_snapshots (
  device_id uuid primary key references public.sc_devices(id) on delete cascade,
  data jsonb not null,
  pushed_at timestamptz not null default now(),
  last_read_at timestamptz
);

-- ---------- keys ----------
create table if not exists public.sc_keys (
  id uuid primary key default gen_random_uuid(),
  device_id uuid not null references public.sc_devices(id) on delete cascade,
  label text not null default 'Grok' check (char_length(label) between 1 and 40),
  can_read boolean not null default true,
  key_hash text not null unique,
  created_at timestamptz not null default now(),
  last_used_at timestamptz,
  revoked boolean not null default false
);
create index if not exists sc_keys_device_idx on public.sc_keys (device_id, created_at desc);

-- ---------- suggestions ----------
create table if not exists public.sc_suggestions (
  id uuid primary key default gen_random_uuid(),
  device_id uuid not null references public.sc_devices(id) on delete cascade,
  key_id uuid references public.sc_keys(id) on delete set null,
  from_label text,
  type text not null check (type in ('add_tasks','move_task','drop_task','daily_target','auto_switch','add_mode','edit_mode','remove_mode','start_mode','plan_day','add_project','edit_project','week_review')),
  payload jsonb not null,
  note text check (char_length(note) <= 300),
  status text not null default 'waiting' check (status in ('waiting','added','let_go')),
  created_at timestamptz not null default now(),
  decided_at timestamptz
);
-- (re-running upgrades the list of types on a table made by an earlier version)
alter table public.sc_suggestions drop constraint if exists sc_suggestions_type_check;
alter table public.sc_suggestions add constraint sc_suggestions_type_check check (type in ('add_tasks','move_task','drop_task','daily_target','auto_switch','add_mode','edit_mode','remove_mode','start_mode','plan_day','add_project','edit_project','week_review'));
create index if not exists sc_suggestions_device_idx on public.sc_suggestions (device_id, status, created_at desc);

alter table public.sc_devices enable row level security;
alter table public.sc_snapshots enable row level security;
alter table public.sc_keys enable row level security;
alter table public.sc_suggestions enable row level security;
revoke all on public.sc_devices, public.sc_snapshots, public.sc_keys, public.sc_suggestions from anon, authenticated;

-- ---------- helpers ----------

-- The phone's row, or null when it has none. The code is 'scd_' plus 64 hex characters.
create or replace function public._sc_device(p_device text)
returns uuid language plpgsql security definer set search_path = public, extensions as $$
declare did uuid;
begin
  if p_device is null or p_device !~ '^scd_[0-9a-f]{64}$' then raise exception 'invalid device'; end if;
  update public.sc_devices set last_seen_at = now()
   where secret_hash = encode(extensions.digest(p_device, 'sha256'), 'hex') returning id into did;
  return did;
end $$;

-- Whether any of the phone's keys can read its summary.
create or replace function public._sc_has_reader(p_did uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.sc_keys where device_id = p_did and can_read and not revoked);
$$;

create or replace function public._sc_key(p_token text, p_need_read boolean, out did uuid, out kid uuid, out klabel text)
language plpgsql security definer set search_path = public, extensions as $$
declare r public.sc_keys;
begin
  select * into r from public.sc_keys
   where key_hash = encode(extensions.digest(coalesce(p_token, ''), 'sha256'), 'hex') and not revoked;
  if not found then raise exception 'invalid key'; end if;
  if p_need_read and not r.can_read then raise exception 'this key can only send suggestions'; end if;
  update public.sc_keys set last_used_at = now() where id = r.id;
  did := r.device_id; kid := r.id; klabel := r.label;
end $$;

-- ---------- called by the app (with its device code) ----------

-- Upload the latest summary.
create or replace function public.sc_push(p_device text, p_data jsonb)
returns timestamptz language plpgsql security definer set search_path = public as $$
declare did uuid := public._sc_device(p_device); t timestamptz := now();
begin
  if jsonb_typeof(p_data) is distinct from 'object' then raise exception 'data must be an object'; end if;
  if pg_column_size(p_data) > 500000 then raise exception 'summary too large'; end if;
  if did is null or not public._sc_has_reader(did) then
    -- An empty one is the app clearing what's here.
    if p_data = '{}'::jsonb then delete from public.sc_snapshots where device_id = did; return t; end if;
    raise exception 'no key can read this';
  end if;
  insert into public.sc_snapshots (device_id, data, pushed_at) values (did, p_data, t)
  on conflict (device_id) do update set data = excluded.data, pushed_at = excluded.pushed_at;
  return t;
end $$;

-- A new key. The raw key comes back once and is never kept. The first one makes the phone's row.
create or replace function public.sc_create_key(p_device text, p_label text, p_read boolean)
returns text language plpgsql security definer set search_path = public, extensions as $$
declare did uuid := public._sc_device(p_device); raw text; l text := nullif(trim(coalesce(p_label, '')), '');
begin
  if did is null then
    if (select count(*) from public.sc_devices where created_at > now() - interval '1 hour') >= 300 then
      raise exception 'Too many new phones just now. Try again in an hour.';
    end if;
    insert into public.sc_devices (secret_hash) values (encode(extensions.digest(p_device, 'sha256'), 'hex'))
    on conflict (secret_hash) do update set last_seen_at = now() returning id into did;
  end if;
  if (select count(*) from public.sc_keys where device_id = did and not revoked) >= 10 then
    raise exception 'That''s ten keys. Revoke one first.';
  end if;
  raw := 'sck_' || encode(extensions.gen_random_bytes(24), 'hex');
  insert into public.sc_keys (device_id, label, can_read, key_hash)
  values (did, left(coalesce(l, 'Grok'), 40), coalesce(p_read, true), encode(extensions.digest(raw, 'sha256'), 'hex'));
  return raw;
end $$;

-- Your keys, and when the summary was last sent and read.
create or replace function public.sc_status(p_device text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare did uuid := public._sc_device(p_device); j jsonb;
begin
  select jsonb_build_object(
    'keys', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'label', label, 'can_read', can_read,
                                                          'created_at', created_at, 'last_used_at', last_used_at) order by created_at desc)
                       from public.sc_keys where device_id = did and not revoked), '[]'::jsonb),
    'pushed_at', (select pushed_at from public.sc_snapshots where device_id = did),
    'last_read_at', (select last_read_at from public.sc_snapshots where device_id = did)) into j;
  return j;
end $$;

-- Revoke a key. With no key left that can read, the summary goes too.
create or replace function public.sc_revoke_key(p_device text, p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare did uuid := public._sc_device(p_device);
begin
  update public.sc_keys set revoked = true where id = p_id and device_id = did;
  if not public._sc_has_reader(did) then delete from public.sc_snapshots where device_id = did; end if;
end $$;

-- Suggestions waiting for Add or Let go.
create or replace function public.sc_waiting(p_device text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare did uuid := public._sc_device(p_device); j jsonb;
begin
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'type', type, 'payload', payload, 'note', note,
                                               'from_label', from_label, 'created_at', created_at) order by created_at), '[]'::jsonb)
    into j from (select * from public.sc_suggestions where device_id = did and status = 'waiting' order by created_at limit 40) s;
  return j;
end $$;

-- Add or Let go. The app applies an added suggestion on the phone itself.
create or replace function public.sc_decide(p_device text, p_id uuid, p_add boolean)
returns void language plpgsql security definer set search_path = public as $$
begin
  update public.sc_suggestions set status = case when p_add then 'added' else 'let_go' end, decided_at = now()
   where id = p_id and device_id = public._sc_device(p_device) and status = 'waiting';
end $$;

-- Turn the link off: delete the phone's row, and with it the summary, the keys and the suggestions.
-- Looks the phone up without making a row, so asking twice is harmless.
create or replace function public.sc_forget(p_device text)
returns void language plpgsql security definer set search_path = public, extensions as $$
begin
  if p_device is null or p_device !~ '^scd_[0-9a-f]{64}$' then raise exception 'invalid device'; end if;
  delete from public.sc_devices where secret_hash = encode(extensions.digest(p_device, 'sha256'), 'hex');
end $$;

-- ---------- called by the assistant (with a key) ----------

-- Read the latest summary: modes, projects, open and done tasks, time today, this week and lately.
create or replace function public.sc_read(p_token text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare k record; j jsonb; t timestamptz;
begin
  select * into k from public._sc_key(p_token, true);
  update public.sc_snapshots set last_read_at = now() where device_id = k.did returning data, pushed_at into j, t;
  if j is null then return jsonb_build_object('error', 'The app has not uploaded a summary yet. Open simple complex once.'); end if;
  return j || jsonb_build_object('uploaded_at', t);
end $$;

-- Send a suggestion. It waits until the person taps Add or Let go.
--   add_tasks:    {"mode":"Build","project":"Print Run","tasks":["Draft the launch post","Fix the share sheet"]}
--                 a task can be {"title":"Evening skincare","repeat":"everyDay","steps":["Cleanser",{"title":"Retinol","days":["mon","wed","fri"]}],"note":"..."}
--                 and "replaces":"<task id>" splits that task into these
--   move_task:    {"task_id":"<id from sc_read>","mode":"Admin","project":null}
--   drop_task:    {"task_id":"<id from sc_read>"}
--   daily_target: {"mode":"Build","minutes":180}
--   auto_switch:  {"mode":"Work","times":[{"time":"09:00","days":"weekdays"}]}   days: weekdays | everyDay | weekends
--   add_mode:     {"name":"Study","color":"#9CC3E6","daily_target_minutes":60,"projects":[{"name":"Thesis","goal":"Draft by March"}]}
--   edit_mode:    {"mode":"Admin","name":"Life admin","color":"#DDAA3A"}           (name and color optional)
--   remove_mode:  {"mode":"Off"}                                                    (deletes it with its tasks and projects)
--   start_mode:   {"mode":"Build"}                                                  (switch to it and start the clock)
--   plan_day:     {"mode":"Build","task_ids":["<id>","<id>","<id>"]}               (morning plan: start there, those tasks first)
--   add_project:  {"mode":"Build","name":"Rooms","goal":"Beta by February"}
--   edit_project: {"mode":"Build","project":"Print Run","name":"Print Run 2","goal":"Ship 1.1"}
--   week_review:  {"headline":"Build got 14h…","slipped":"…","change_text":"Start Admin at 9 on Mondays",
--                  "change":{"type":"auto_switch","payload":{"mode":"Admin","times":[{"time":"09:00","days":"weekdays"}]}}}
--                 (the Sunday review, with one change to try)
create or replace function public.sc_send(p_token text, p_type text, p_payload jsonb, p_note text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare k record; sid uuid;
begin
  select * into k from public._sc_key(p_token, false);
  if p_type not in ('add_tasks','move_task','drop_task','daily_target','auto_switch','add_mode','edit_mode','remove_mode','start_mode','plan_day','add_project','edit_project','week_review') then
    raise exception 'unknown type %, use add_tasks, move_task, drop_task, daily_target, auto_switch, add_mode, edit_mode, remove_mode, start_mode, plan_day, add_project, edit_project or week_review', p_type;
  end if;
  if jsonb_typeof(p_payload) is distinct from 'object' then raise exception 'payload must be an object'; end if;
  if pg_column_size(p_payload) > 20000 then raise exception 'payload too large'; end if;
  if p_type = 'add_tasks' and (jsonb_typeof(p_payload->'tasks') is distinct from 'array' or jsonb_array_length(p_payload->'tasks') = 0) then
    raise exception 'add_tasks needs a non-empty tasks array';
  end if;
  if p_type in ('add_mode','add_project') and coalesce(trim(p_payload->>'name'), '') = '' then
    raise exception '% needs a name', p_type;
  end if;
  if p_type in ('move_task','daily_target','auto_switch','edit_mode','remove_mode','start_mode','plan_day','add_project','edit_project')
     and coalesce(trim(p_payload->>'mode'), '') = '' then
    raise exception '% needs the mode it is for', p_type;
  end if;
  if p_type in ('move_task','drop_task') and coalesce(trim(p_payload->>'task_id'), '') = '' then
    raise exception '% needs the task_id it is for', p_type;
  end if;
  if p_type = 'plan_day' and p_payload ? 'task_ids' and jsonb_typeof(p_payload->'task_ids') is distinct from 'array' then
    raise exception 'plan_day task_ids must be a list of task ids';
  end if;
  if p_type = 'week_review' then
    if coalesce(trim(p_payload->>'headline'), '') = '' then raise exception 'week_review needs a headline'; end if;
    if p_payload ? 'change' then
      if jsonb_typeof(p_payload->'change') is distinct from 'object' or jsonb_typeof(p_payload->'change'->'payload') is distinct from 'object' then
        raise exception 'week_review change must be {"type": ..., "payload": {...}}';
      end if;
      if coalesce(p_payload->'change'->>'type', '') not in ('add_tasks','move_task','drop_task','daily_target','auto_switch','add_mode','edit_mode','start_mode','add_project','edit_project') then
        raise exception 'week_review change type must be one of add_tasks, move_task, drop_task, daily_target, auto_switch, add_mode, edit_mode, start_mode, add_project or edit_project';
      end if;
      if p_payload->'change'->>'type' <> 'add_mode' and p_payload->'change'->>'type' <> 'drop_task' and p_payload->'change'->>'type' <> 'add_tasks'
         and coalesce(trim(p_payload->'change'->'payload'->>'mode'), '') = '' then
        raise exception 'week_review change needs the mode it is for';
      end if;
    end if;
  end if;
  if p_type = 'edit_project' and coalesce(trim(p_payload->>'project'), '') = '' then
    raise exception 'edit_project needs the project it is for';
  end if;
  if (select count(*) from public.sc_suggestions where device_id = k.did and status = 'waiting') >= 40 then
    raise exception 'Forty suggestions are already waiting. Let the person catch up first.';
  end if;
  insert into public.sc_suggestions (device_id, key_id, from_label, type, payload, note)
  values (k.did, k.kid, k.klabel, p_type, p_payload, left(p_note, 300)) returning id into sid;
  return jsonb_build_object('ok', true, 'id', sid, 'status', 'waiting');
end $$;

-- See what happened to the suggestions this key sent.
create or replace function public.sc_suggestions(p_token text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare k record; j jsonb;
begin
  select * into k from public._sc_key(p_token, false);
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'type', type, 'payload', payload, 'note', note, 'status', status,
                                               'created_at', created_at, 'decided_at', decided_at) order by created_at desc), '[]'::jsonb)
    into j from (select * from public.sc_suggestions where device_id = k.did and key_id = k.kid order by created_at desc limit 30) s;
  return j;
end $$;

-- ---------- who can call what ----------
revoke all on function public._sc_device(text) from public, anon, authenticated;
revoke all on function public._sc_has_reader(uuid) from public, anon, authenticated;
revoke all on function public._sc_key(text, boolean) from public, anon, authenticated;
revoke all on function public.sc_push(text, jsonb) from public;
revoke all on function public.sc_create_key(text, text, boolean) from public;
revoke all on function public.sc_status(text) from public;
revoke all on function public.sc_revoke_key(text, uuid) from public;
revoke all on function public.sc_waiting(text) from public;
revoke all on function public.sc_decide(text, uuid, boolean) from public;
revoke all on function public.sc_forget(text) from public;
revoke all on function public.sc_read(text) from public;
revoke all on function public.sc_send(text, text, jsonb, text) from public;
revoke all on function public.sc_suggestions(text) from public;
grant execute on function public.sc_push(text, jsonb) to anon, authenticated;
grant execute on function public.sc_create_key(text, text, boolean) to anon, authenticated;
grant execute on function public.sc_status(text) to anon, authenticated;
grant execute on function public.sc_revoke_key(text, uuid) to anon, authenticated;
grant execute on function public.sc_waiting(text) to anon, authenticated;
grant execute on function public.sc_decide(text, uuid, boolean) to anon, authenticated;
grant execute on function public.sc_forget(text) to anon, authenticated;
grant execute on function public.sc_read(text) to anon, authenticated;
grant execute on function public.sc_send(text, text, jsonb, text) to anon, authenticated;
grant execute on function public.sc_suggestions(text) to anon, authenticated;
