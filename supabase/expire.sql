-- Once a day, delete what's held for a phone that hasn't been in touch for 90 days: its row, and with it
-- the summary, the keys and the suggestions. The privacy policy (section 7) promises this.
create extension if not exists pg_cron;
create or replace function public._sc_expire()
returns void language sql security definer set search_path = public as $$
  delete from public.sc_devices where last_seen_at < now() - interval '90 days';
$$;
revoke all on function public._sc_expire() from public, anon, authenticated;
select cron.schedule('sc-expire', '37 16 * * *', 'select public._sc_expire()');
