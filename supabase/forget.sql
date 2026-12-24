-- Only the delete function, as it stands in schema.sql, for adding to a database that has the rest.
-- Turn the link off: delete the phone's row, and with it the summary, the keys and the suggestions.
-- Looks the phone up without making a row, so asking twice is harmless.
create or replace function public.sc_forget(p_device text)
returns void language plpgsql security definer set search_path = public, extensions as $$
begin
  if p_device is null or p_device !~ '^scd_[0-9a-f]{64}$' then raise exception 'invalid device'; end if;
  delete from public.sc_devices where secret_hash = encode(extensions.digest(p_device, 'sha256'), 'hex');
end $$;
revoke all on function public.sc_forget(text) from public;
grant execute on function public.sc_forget(text) to anon, authenticated;
