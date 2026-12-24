-- Crypto Rush update v8.3.4: count money on card tables (Hold'em chips and live blackjack bets) in total value, and send it
-- to the game with your cash. Includes everything from v8.3.2. Paste in a new query in the SQL Editor and press Run.
-- Money on card tables that is still yours (v8.3.4). Read only: it never moves a table forward.
-- Hold'em: your stack, plus what you have in the pot of a live hand unless you folded; or a buy-in waiting for a seat.
create or replace function public._pk_held(uid uuid) returns numeric language plpgsql stable security definer set search_path = public, extensions as $$
declare s jsonb; ph text;
begin
  select k.seats->y.seat, k.phase into s, ph from public.pk_players y join public.pk_tables k on k.id = y.table_id where y.user_id = uid;
  if s->>'u' = uid::text then
    return coalesce((s->>'st')::numeric, 0)
         + case when ph in ('pre','flop','turn','river') and not coalesce((s->>'f')::boolean, false) then coalesce((s->>'p')::numeric, 0) else 0 end;
  elsif s->>'join' = uid::text then return coalesce((s->>'jbuy')::numeric, 0); end if;
  return 0;
end $$;
-- Blackjack: your bet until the round is settled (every hand after a split, doubles included), except hands that already went over 21.
create or replace function public._bj_held(uid uuid) returns numeric language plpgsql stable security definer set search_path = public, extensions as $$
declare s jsonb; ph text;
begin
  select k.seats->y.seat, k.phase into s, ph from public.bj_players y join public.bj_tables k on k.id = y.table_id where y.user_id = uid;
  if s->>'u' is distinct from uid::text then return 0; end if;
  if ph = 'bet' then return coalesce((s->>'bet')::numeric, 0); end if;
  if ph <> 'play' then return 0; end if;
  return coalesce((select sum((h->>'b')::numeric) from jsonb_array_elements(s->'hands') h
                   where public._bj_val(array(select jsonb_array_elements_text(h->'c')::int)) <= 21), 0);
end $$;
revoke all on function public._pk_held(uuid), public._bj_held(uuid) from public, anon, authenticated;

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
     or exists (select 1 from public.duels where (a = u or b = u) and status in ('pending','active')) then
    raise exception 'Reset only works when you''re bankrupt: under $100 cash and nothing open';
  end if;
  delete from public.holdings where user_id = u;
  delete from public.bets where user_id = u and status = 'open';
  delete from public.ebets where user_id = u and status = 'open';
  update public.profiles set cash = 10000 where id = u;
  return public.my_state();
end $$;

create or replace function public.my_state() returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := auth.uid(); pr record; wb numeric := 0;
begin
  if u is null then return null; end if;
  update public.profiles set last_seen = now() where id = u returning * into pr;
  if not found then return jsonb_build_object('nickname', null); end if;
  if not pr.welcome_bonus then
    update public.profiles set cash = cash + 20000, welcome_bonus = true where id = u returning * into pr; wb := 20000;
  end if;
  return jsonb_build_object(
    'nickname', pr.nickname::text, 'cash', pr.cash, 'held', jsonb_build_object('pk', public._pk_held(u), 'bj', public._bj_held(u)), 'welcome', wb, 'imported', pr.imported, 'is_admin', pr.is_admin, 'admin_role', pr.admin_role, 'hidden', pr.hidden, 'banned', pr.banned, 'suspended_until', case when pr.suspended_until > now() then pr.suspended_until end,
    'requests', (select count(*) from public.friendships f where f.b = u and f.status = 'pending'), 'created_at', pr.created_at,
    'bonus_ready', pr.bonus_day is null or pr.bonus_day < (now() at time zone 'America/Chicago')::date,
    'login_streak', case when pr.bonus_day >= (now() at time zone 'America/Chicago')::date - 1 then pr.login_streak else 0 end,
    'wheel_ready', not exists (select 1 from public.wheel_spins w where w.user_id = u and w.day = (now() at time zone 'America/Chicago')::date),
    'wheel_idx', (select w.idx from public.wheel_spins w where w.user_id = u and w.day = (now() at time zone 'America/Chicago')::date),
    'hold', coalesce((select jsonb_object_agg(sym, jsonb_build_object('q', q, 'cost', cost)) from public.holdings where user_id = u and q > 0), '{}'),
    'bets', coalesce((select jsonb_agg(to_jsonb(b) order by b.placed_at) from public.bets b where b.user_id = u and b.status = 'open'), '[]'),
    'log',  coalesce((select jsonb_agg(x order by x->>'closed_at' desc) from (select to_jsonb(b) x from public.bets b where b.user_id = u and b.status <> 'open' order by b.closed_at desc limit 100) t), '[]'),
    'hist', coalesce((select jsonb_agg(x order by x->>'at' desc) from (select to_jsonb(t) x from public.trades t where t.user_id = u order by t.at desc limit 200) z), '[]')
  );
end $$;

notify pgrst, 'reload schema';
