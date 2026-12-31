-- The server keeps less, and only for phones that use it. The same functions as in schema.sql, for adding to a
-- database that has the rest. Safe to run again, and nothing already stored is touched.
--
--  1. A phone gets a row when it makes its first key, not for asking. At most 300 new phones an hour.
--  2. A summary is only taken while a key that can read exists, and goes when the last such key is revoked.
--  3. sc_suggestions shows a key the suggestions it sent, not another key's.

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

-- Revoke a key. With no key left that can read, the summary goes too.
create or replace function public.sc_revoke_key(p_device text, p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare did uuid := public._sc_device(p_device);
begin
  update public.sc_keys set revoked = true where id = p_id and device_id = did;
  if not public._sc_has_reader(did) then delete from public.sc_snapshots where device_id = did; end if;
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

create index if not exists sc_devices_created_idx on public.sc_devices (created_at);
revoke all on function public._sc_device(text) from public, anon, authenticated;
revoke all on function public._sc_has_reader(uuid) from public, anon, authenticated;
