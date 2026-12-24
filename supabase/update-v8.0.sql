-- Crypto Rush v8.0 update: daily login calendar and $20,000 welcome bonus. Run once in a new query.
-- Daily login calendar (Central days). Day 1-7 rewards, then it starts again at Day 1.
-- Missing a day starts the streak over. Free spins go to the earned slot spins ($25 each).
alter table public.profiles add column if not exists login_streak int not null default 0;
-- One-time $20,000 welcome bonus for every signed-in account (given on the next load).
alter table public.profiles add column if not exists welcome_bonus boolean not null default false;
create or replace function public._login_rw(n int) returns int[] language sql immutable as $$
  select (array[[5000,0],[10000,0],[20000,5],[30000,0],[45000,10],[65000,0],[100000,25]])[n:n][1:2] $$;
create or replace function public.claim_bonus() returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._play(); d date := (now() at time zone 'America/Chicago')::date; pr record; n int; rw int[];
begin
  select * into pr from public.profiles where id = u for update;
  if pr.bonus_day >= d then raise exception 'Already claimed today. Come back after midnight Central.'; end if;
  n := case when pr.bonus_day = d - 1 then (coalesce(pr.login_streak, 0) % 7) + 1 else 1 end;
  rw := public._login_rw(n);
  update public.profiles set cash = cash + rw[1][1], bonus_day = d, login_streak = n where id = u;
  if rw[1][2] > 0 then
    insert into public.slot_state(user_id) values (u) on conflict do nothing;
    update public.slot_state set earned = earned + rw[1][2] where user_id = u;
  end if;
  return jsonb_build_object('day', n, 'amount', rw[1][1], 'spins', rw[1][2], 'cash', (select cash from public.profiles where id = u));
end $$;

-- Bonuses claimed late in the evening were dated by UTC (the next day). Move them back to the Central date once.
update public.profiles set bonus_day = (now() at time zone 'America/Chicago')::date where bonus_day > (now() at time zone 'America/Chicago')::date;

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
    'hold', coalesce((select jsonb_object_agg(sym, jsonb_build_object('q', q, 'cost', cost)) from public.holdings where user_id = u and q > 0), '{}'),
    'bets', coalesce((select jsonb_agg(to_jsonb(b) order by b.placed_at) from public.bets b where b.user_id = u and b.status = 'open'), '[]'),
    'log',  coalesce((select jsonb_agg(x order by x->>'closed_at' desc) from (select to_jsonb(b) x from public.bets b where b.user_id = u and b.status <> 'open' order by b.closed_at desc limit 100) t), '[]'),
    'hist', coalesce((select jsonb_agg(x order by x->>'at' desc) from (select to_jsonb(t) x from public.trades t where t.user_id = u order by t.at desc limit 200) z), '[]')
  );
end $$;

grant execute on function public.claim_bonus() to authenticated;
