-- Crypto Rush update v8.3.2: count Hold'em chips in total value (leaderboard, profiles, friends, duels), and block a
-- bankrupt reset while you have chips on a table. Paste in a new query in the SQL Editor and press Run.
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
         -- Hold'em chips (v8.3.2): your stack, plus what you have in the pot of a live hand unless you folded; or a buy-in waiting for a seat
         + coalesce((select case when e.s->>'u' = p.id::text then (e.s->>'st')::numeric
                                   + case when k.phase in ('pre','flop','turn','river') and not coalesce((e.s->>'f')::boolean, false) then coalesce((e.s->>'p')::numeric, 0) else 0 end
                                 when e.s->>'join' = p.id::text then (e.s->>'jbuy')::numeric else 0 end
                     from public.pk_players y join public.pk_tables k on k.id = y.table_id cross join lateral (select k.seats->y.seat s) e where y.user_id = p.id), 0),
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
     or exists (select 1 from public.pk_players y join public.pk_tables k on k.id = y.table_id cross join lateral (select k.seats->y.seat s) e where y.user_id = u
                  and (e.s->>'join' = u::text or (e.s->>'st')::numeric > 0 or (k.phase in ('pre','flop','turn','river') and not coalesce((e.s->>'f')::boolean, false) and coalesce((e.s->>'p')::numeric, 0) > 0)))   -- chips on a Hold'em table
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

notify pgrst, 'reload schema';
