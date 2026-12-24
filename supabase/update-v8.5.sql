-- Crypto Rush update v8.5: Guess the close. Paste in a new query in the SQL Editor and press Run.
-- Keeps all player data. Needs v8.4 to be in already.
-- Guess the close (JZ, v8.5): everyone guesses Bitcoin's exact 9 PM Central price; the closest guess wins the pot.
create table if not exists public.guess_days (   -- one row per finished night
  day date primary key, price numeric, n int not null default 0, pot numeric not null default 0,
  status text not null check (status in ('done','void')), closed_at timestamptz not null default now());
create table if not exists public.guess_entries (
  day date not null, user_id uuid not null references public.profiles(id) on delete cascade,
  guess numeric not null check (guess > 0), fee numeric not null check (fee >= 0),
  status text not null default 'open' check (status in ('open','win','lose','void')), pay numeric not null default 0,
  at timestamptz not null default now(), primary key (day, user_id));   -- the key allows one guess a night
create index if not exists guess_entries_user on public.guess_entries(user_id, status);
alter table public.guess_days enable row level security;
alter table public.guess_entries enable row level security;
-- Tonight's entry still counts in your total until the result is in
create or replace function public._values() returns table(id uuid, nickname text, value numeric, created_at timestamptz, hidden boolean)
language sql stable security definer set search_path = public, extensions as $$
  select p.id, p.nickname::text,
         p.cash
         + coalesce((select sum(h.q * c.price) from public.holdings h join public.price_cache c on c.sym = h.sym where h.user_id = p.id), 0)
         + coalesce((select sum(b.stake) from public.bets b where b.user_id = p.id and b.status = 'open'), 0)
         + coalesce((select sum(e.stake) from public.ebets e where e.user_id = p.id and e.status = 'open'), 0)
         + coalesce((select sum(x.stake) from public.parlays x where x.user_id = p.id and x.status = 'open'), 0)
         + coalesce((select sum(d.wager) from public.duels d where (d.a = p.id and d.status in ('pending','active')) or (d.b = p.id and d.status = 'active')), 0)
         + coalesce((select sum(s.amount) from public.side_bets s where (s.a = p.id and s.status in ('pending','active')) or (s.b = p.id and s.status = 'active')), 0)
         + coalesce((select sum(g.fee) from public.guess_entries g where g.user_id = p.id and g.status = 'open'), 0)
         + coalesce((select sum(t.amount) from public.slot_tokens t where t.user_id = p.id and t.status = 'ready'), 0)
         + public._pk_held(p.id) + public._bj_held(p.id),
         p.created_at, p.hidden or p.banned
  from public.profiles p $$;
create or replace function public.start_over() returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._play();
begin
  if (select cash from public.profiles where id = u) >= 100
     or exists (select 1 from public.holdings where user_id = u and q > 0)
     or exists (select 1 from public.bets where user_id = u and status = 'open')
     or exists (select 1 from public.slot_tokens where user_id = u and status = 'ready')
     or exists (select 1 from public.ebets where user_id = u and status = 'open')
     or public._pk_held(u) + public._bj_held(u) > 0
     or exists (select 1 from public.side_bets where (a = u and status in ('pending','active')) or (b = u and status = 'active'))
     or exists (select 1 from public.parlays where user_id = u and status = 'open')
     or exists (select 1 from public.guess_entries where user_id = u and status = 'open')
     or exists (select 1 from public.duels where (a = u or b = u) and status in ('pending','active')) then
    raise exception 'Reset only works when you''re bankrupt: under $100 cash and nothing open';
  end if;
  delete from public.holdings where user_id = u;
  delete from public.bets where user_id = u and status = 'open';
  delete from public.ebets where user_id = u and status = 'open';
  update public.profiles set cash = 10000 where id = u;
  return public.my_state();
end $$;
------------------------------------------------------------------
-- Guess the close (v8.5). Opens at noon, guesses lock at 8:30 PM, the result is Bitcoin's price at 9 PM. All Central, every day.
-- Change a setting with one line, for example:  update public.app_settings set v = '20:00' where k = 'gc_lock';
------------------------------------------------------------------
insert into public.app_settings values ('gc_open', '12:00'), ('gc_lock', '20:30'), ('gc_end', '21:00'), ('gc_fee', '500'), ('gc_house', '10000') on conflict (k) do nothing;
create or replace function public._gc_num(key text) returns numeric language sql stable security definer set search_path = public as $$
  select v::numeric from public.app_settings where k = key $$;
create or replace function public._gc_at(d date, key text) returns timestamptz language sql stable security definer set search_path = public as $$
  select (d + (select v::time from public.app_settings where k = key)) at time zone 'America/Chicago' $$;
-- Pays out every finished night that still has open guesses. Safe to call often: only one caller works at a time.
create or replace function public._gc_settle() returns void
language plpgsql security definer set search_path = public, extensions as $$
declare d date; e timestamptz; px numeric; fin boolean; best numeric; nw int; cnt int; pot numeric; share numeric; r record;
begin
  if not exists (select 1 from public.guess_entries g where g.status = 'open' and public._gc_at(g.day, 'gc_end') <= now()) then return; end if;
  if not pg_try_advisory_xact_lock(850021) then return; end if;
  for d in select distinct g.day from public.guess_entries g where g.status = 'open' and public._gc_at(g.day, 'gc_end') <= now() order by g.day limit 3 loop
    e := public._gc_at(d, 'gc_end');
    px := round(public._avg60('BTC', e), 2);   -- average over the minute before 9 PM, like the Up/Down rounds
    fin := coalesce((select a.final from public.avg60 a where a.sym = 'BTC' and a.t = e), false);
    if (px is null or not fin) and now() < e + interval '12 hours' then continue; end if;   -- try again on the next call
    select count(*), sum(g.fee) + public._gc_num('gc_house') into cnt, pot from public.guess_entries g where g.day = d and g.status = 'open';
    select min(abs(g.guess - px)) into best from public.guess_entries g join public.profiles p on p.id = g.user_id where g.day = d and g.status = 'open' and not p.banned;
    if px is null or best is null then   -- no price in 12 hours, or nobody who can win: everyone gets their entry back
      update public.profiles p set cash = p.cash + g.fee from public.guess_entries g where g.day = d and g.status = 'open' and g.user_id = p.id;
      update public.guess_entries g set status = 'void', pay = g.fee where g.day = d and g.status = 'open';
      insert into public.guess_days(day, price, n, pot, status) values (d, px, cnt, pot, 'void') on conflict (day) do nothing;
      continue;
    end if;
    select count(*) into nw from public.guess_entries g join public.profiles p on p.id = g.user_id
      where g.day = d and g.status = 'open' and not p.banned and abs(g.guess - px) = best;
    share := floor(pot / nw * 100) / 100;   -- a tie splits the pot evenly
    insert into public.guess_days(day, price, n, pot, status) values (d, px, cnt, pot, 'done') on conflict (day) do nothing;
    for r in select g.user_id, g.fee, (not p.banned and abs(g.guess - px) = best) w from public.guess_entries g join public.profiles p on p.id = g.user_id
             where g.day = d and g.status = 'open' order by g.user_id loop
      update public.guess_entries g set status = case when r.w then 'win' else 'lose' end, pay = case when r.w then share else 0 end where g.day = d and g.user_id = r.user_id;
      if r.w then update public.profiles set cash = cash + share where id = r.user_id; end if;
      perform public._close(r.user_id, 'guess', null, 'Guess the close', r.fee, case when r.w then share else 0 end, case when r.w then 'win' else 'lose' end, null, null, null, false);
    end loop;
  end loop;
end $$;
-- One night's guesses, closest first. Only used once guesses are locked.
create or replace function public._gc_list(d date, px numeric, u uuid) returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  select coalesce(jsonb_agg(jsonb_build_object('nickname', z.nick, 'guess', z.guess, 'me', z.me, 'status', z.status, 'pay', z.pay) order by z.rk), '[]')
  from (select p.nickname::text nick, g.guess, g.user_id is not distinct from u me, g.status, g.pay,
               row_number() over (order by abs(g.guess - coalesce(px, 0)), g.at) rk
        from public.guess_entries g join public.profiles p on p.id = g.user_id where g.day = d and not p.banned) z
  where z.rk <= 100 or z.me $$;
-- Everything the screen needs. Other players' guesses stay secret until the lock, so nobody can copy or undercut one.
create or replace function public.guess_state() returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := auth.uid(); d date := (now() at time zone 'America/Chicago')::date; t1 timestamptz := public._gc_at(d, 'gc_open'); t2 timestamptz := public._gc_at(d, 'gc_lock');
  t3 timestamptz := public._gc_at(d, 'gc_end'); ph text; cnt int; fees numeric; mine record; l record; lp numeric;
begin
  if u is not null then
    begin perform public._gc_settle(); exception when others then raise warning 'gc_settle: %', sqlerrm; end;
  end if;
  select count(*), coalesce(sum(g.fee), 0) into cnt, fees from public.guess_entries g where g.day = d;
  select * into mine from public.guess_entries g where g.day = d and g.user_id = u;
  ph := case when now() < t1 then 'soon' when now() < t2 then 'open' when now() < t3 then 'locked'
             when exists (select 1 from public.guess_entries g where g.day = d and g.status = 'open') then 'closing' else 'done' end;
  select * into l from public.guess_days x order by x.day desc limit 1;
  if ph in ('locked', 'closing') then select c.price into lp from public.price_cache c where c.sym = 'BTC'; end if;
  return jsonb_build_object('now', now(), 'day', d, 'phase', ph, 'open_at', t1, 'lock_at', t2, 'end_at', t3, 'next_open', public._gc_at(d + 1, 'gc_open'),
    'fee', public._gc_num('gc_fee'), 'house', public._gc_num('gc_house'), 'n', cnt, 'pot', fees + public._gc_num('gc_house'),
    'mine', case when mine.day is not null then jsonb_build_object('guess', mine.guess, 'fee', mine.fee, 'status', mine.status, 'pay', mine.pay) end,
    'list', case when ph in ('locked', 'closing') then public._gc_list(d, lp, u) else '[]'::jsonb end,
    'last', case when l.day is not null then jsonb_build_object('day', l.day, 'price', l.price, 'n', l.n, 'pot', l.pot, 'status', l.status, 'at', public._gc_at(l.day, 'gc_end'),
              'list', public._gc_list(l.day, l.price, u)) end,
    'log', coalesce((select jsonb_agg(jsonb_build_object('day', g.day, 'guess', g.guess, 'fee', g.fee, 'status', g.status, 'pay', g.pay, 'price', x.price, 'at', x.closed_at) order by g.day desc)
              from (select * from public.guess_entries where user_id = u and status <> 'open' order by day desc limit 30) g left join public.guess_days x on x.day = g.day), '[]'));
end $$;
-- Enter tonight's game, or change your guess. The entry is paid once; changes are free until the lock.
create or replace function public.guess_enter(guess numeric) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._play(); d date := (now() at time zone 'America/Chicago')::date; f numeric := public._gc_num('gc_fee'); v numeric := round(guess, 2); c numeric; pr numeric;
begin
  if clock_timestamp() < public._gc_at(d, 'gc_open') then raise exception 'Guess the close opens at noon Central'; end if;
  if clock_timestamp() >= public._gc_at(d, 'gc_lock') then raise exception 'Guesses are locked for tonight'; end if;
  if v is null or v = 'NaN'::numeric or v <= 0 then raise exception 'Enter a price first'; end if;
  select price into pr from public.price_cache where sym = 'BTC' and at > now() - interval '1 day';
  if v > 100000000 or v > pr * 3 or v < pr / 3 then raise exception 'That is too far from Bitcoin''s price. Check your number.'; end if;
  update public.guess_entries g set guess = v, at = now() where g.day = d and g.user_id = u;
  if found then return jsonb_build_object('guess', v, 'changed', true); end if;
  insert into public.guess_entries(day, user_id, guess, fee) values (d, u, v, f) on conflict do nothing;
  if not found then raise exception 'You already entered. Try again to change your guess.'; end if;   -- a double tap
  update public.profiles set cash = cash - f where id = u and cash >= f returning cash into c;
  if not found then raise exception 'Not enough cash. It costs $% to enter.', f; end if;
  return jsonb_build_object('guess', v, 'changed', false, 'cash', c);
end $$;
revoke all on function public._gc_num(text), public._gc_at(date, text), public._gc_settle(), public._gc_list(date, numeric, uuid), public.guess_state(), public.guess_enter(numeric) from public, anon, authenticated;
grant execute on function public.guess_state() to anon, authenticated;
grant execute on function public.guess_enter(numeric) to authenticated;
notify pgrst, 'reload schema';
