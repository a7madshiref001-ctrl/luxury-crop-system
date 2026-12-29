-- Manager phone reads the day summary from the server, so it works while the cashier device is asleep, closed or offline.
-- Additive only: no existing table, policy or function is changed.
--   One row per store. The cashier account that owns the server copy writes it. Nobody can read the table directly.
--   The phone has no account: it proves itself with a token derived from the pairing QR. Only the token's hash is stored,
--   and "Unlink all" on the cashier replaces it.

create table if not exists public.pos_phone (
  store_key text primary key check (store_key ~ '^[a-z0-9:_-]{1,60}$'),
  device text not null check (char_length(device) between 1 and 40),
  token_hash text not null check (token_hash ~ '^[0-9a-f]{64}$'),
  stats jsonb,
  ver bigint not null default 0,
  seen_at timestamptz not null default now()
);
alter table public.pos_phone enable row level security;
revoke all on public.pos_phone from public, anon, authenticated;

-- p_stats null = the cashier is only saying "still open".
create or replace function public.pos_phone_put(p_key text, p_device text, p_hash text, p_stats jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_owner text;
begin
  if not (select private.is_pos_member()) then raise exception 'not_authorized' using errcode = '42501'; end if;
  if p_stats is not null and (jsonb_typeof(p_stats) <> 'object' or pg_column_size(p_stats) > 400000) then
    raise exception 'invalid_stats' using errcode = '22023';
  end if;
  select s.device into v_owner from public.pos_state s where s.store_key = p_key order by s.day desc limit 1;
  if v_owner is distinct from p_device then return jsonb_build_object('ok', false, 'reason', 'device'); end if;
  insert into public.pos_phone as t (store_key, device, token_hash, stats, ver, seen_at)
  values (p_key, p_device, p_hash, p_stats, 1, now())
  on conflict (store_key) do update
    set device = excluded.device,
        token_hash = excluded.token_hash,
        stats = coalesce(excluded.stats, t.stats),
        ver = case when excluded.stats is null then t.ver else t.ver + 1 end,
        seen_at = now();
  return jsonb_build_object('ok', true);
end;
$$;
revoke all on function public.pos_phone_put(text, text, text, jsonb) from public, anon;
grant execute on function public.pos_phone_put(text, text, text, jsonb) to authenticated;

-- Read only. Returns the summary only when it changed since the version the phone already has.
create or replace function public.pos_phone_read(p_key text, p_token text, p_ver bigint default -1)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  r public.pos_phone;
begin
  if p_token is null or char_length(p_token) not between 32 and 100 then return jsonb_build_object('ok', false, 'reason', 'key'); end if;
  select * into r from public.pos_phone t where t.store_key = p_key;
  if not found then return jsonb_build_object('ok', false, 'reason', 'none'); end if;
  if r.token_hash <> encode(sha256(convert_to(p_token, 'UTF8')), 'hex') then return jsonb_build_object('ok', false, 'reason', 'key'); end if;
  return jsonb_build_object('ok', true, 'ver', r.ver, 'seen', r.seen_at, 'now', now(),
    'stats', case when r.ver = p_ver then null else r.stats end);
end;
$$;
revoke all on function public.pos_phone_read(text, text, bigint) from public;
grant execute on function public.pos_phone_read(text, text, bigint) to anon, authenticated;

notify pgrst, 'reload schema';
