-- The follow-up page (/live) shows whether the cashier is open right now, from the cashier's own heartbeat
-- (pos_phone.seen_at, about once a minute), instead of guessing from the time of the last saved invoice.
-- Additive and read only: signed-in shop accounts only, and it returns two timestamps and nothing else.

create or replace function public.pos_seen(p_key text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_seen timestamptz;
begin
  if not (select private.is_pos_member()) then raise exception 'not_authorized' using errcode = '42501'; end if;
  select t.seen_at into v_seen from public.pos_phone t where t.store_key = p_key;
  return jsonb_build_object('seen', v_seen, 'now', now());
end;
$$;
revoke all on function public.pos_seen(text) from public, anon;
grant execute on function public.pos_seen(text) to authenticated;

notify pgrst, 'reload schema';
