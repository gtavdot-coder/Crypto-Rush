-- Crypto Rush update v8.3: daily prize wheel. Paste in a new query in the SQL Editor and press Run.
-- Daily prize wheel (JZ, v8.3): one free spin per Central day. The server picks the slice, so nobody can choose it.
-- Slices go clockwise from the top. w = chance out of 1000. The client WHEEL list must match.
create table if not exists public.wheel_spins (
  user_id uuid not null references public.profiles(id) on delete cascade,
  day date not null, idx int not null, cash numeric not null default 0, spins int not null default 0,
  at timestamptz not null default now(), primary key (user_id, day));   -- the key allows one spin a day
alter table public.wheel_spins enable row level security;
create or replace function public._wheel() returns table(idx int, cash numeric, spins int, w int) language sql immutable as $$
  values (0, 1000000::numeric, 0, 4), (1, 5000, 0, 200), (2, 50000, 0, 70), (3, 0, 10, 100), (4, 100000, 0, 25), (5, 10000, 0, 190),
         (6, 500000, 0, 6), (7, 15000, 0, 150), (8, 75000, 0, 35), (9, 0, 25, 80), (10, 250000, 0, 10), (11, 25000, 0, 130) $$;
create or replace function public.spin_wheel() returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._play(); d date := (now() at time zone 'America/Chicago')::date; x float8 := random() * 1000; p record; left_cash numeric;
begin
  select t.* into p from (select z.*, sum(z.w) over (order by z.idx) as upto from public._wheel() z) t where t.upto > x order by t.idx limit 1;
  insert into public.wheel_spins(user_id, day, idx, cash, spins) values (u, d, p.idx, p.cash, p.spins) on conflict do nothing;
  if not found then raise exception 'You already spun today. Come back after midnight Central.'; end if;
  update public.profiles set cash = cash + p.cash where id = u returning cash into left_cash;
  if p.spins > 0 then
    insert into public.slot_state(user_id) values (u) on conflict do nothing;
    update public.slot_state set earned = earned + p.spins where user_id = u;
  end if;
  if p.cash > 0 then   -- a wheel prize is luck, so it doesn't count as a gain in a running duel
    update public.duels set a0 = a0 + p.cash where a = u and status = 'active';
    update public.duels set b0 = b0 + p.cash where b = u and status = 'active';
  end if;
  return jsonb_build_object('idx', p.idx, 'amount', p.cash, 'spins', p.spins, 'cash', left_cash);
end $$;
revoke execute on function public._wheel() from public, anon, authenticated;
revoke execute on function public.spin_wheel() from public, anon;
grant execute on function public.spin_wheel() to authenticated;

-- Everything the game needs for the signed in player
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
    'nickname', pr.nickname::text, 'cash', pr.cash, 'welcome', wb, 'imported', pr.imported, 'is_admin', pr.is_admin, 'admin_role', pr.admin_role, 'hidden', pr.hidden, 'banned', pr.banned, 'suspended_until', case when pr.suspended_until > now() then pr.suspended_until end,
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
