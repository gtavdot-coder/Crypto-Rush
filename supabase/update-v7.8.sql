-- Crypto Rush update v7.8 (Dec 23). Paste this in the Supabase SQL Editor and press Run.
-- It only adds tonight's changes: administrators giving themselves money, and Buy Bonus.
create or replace function public.admin_cash(amount numeric, set_to numeric default null) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._me(); c numeric;
begin
  if not coalesce((select is_admin or admin_role from public.profiles where id = u), false) then raise exception 'Admins only'; end if;   -- owner and administrators (JZ)
  if set_to is not null then
    if set_to < 0 or set_to > 1000000000 then raise exception 'Pick an amount from $0 to $1,000,000,000'; end if;
    update public.profiles set cash = round(set_to, 2) where id = u returning cash into c;
  else
    if amount is null or abs(amount) > 1000000000 then raise exception 'Amount too big'; end if;
    update public.profiles set cash = greatest(0, round(cash + amount, 2)) where id = u returning cash into c;
  end if;
  return jsonb_build_object('cash', c);
end $$;

create or replace function public.buy_bonus(bet numeric, den numeric, mach text, what text default 'own') returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._play(); s record; price numeric; g int[] := '{}'; pos int[]; cv jsonb; hs jsonb; tm numeric := 0; dn numeric;
        jpool numeric; jamt numeric := 0; left_cash numeric; won numeric; i int;
begin
  if mach is null or mach not in ('rush', 'vault', 'press') then raise exception 'Pick a machine'; end if;
  if den is null or den not in (0.01, 0.05, 0.25, 1, 5, 25) or round(bet / den, 6) not in (20, 40, 80, 200, 400) then raise exception 'Pick a denomination and a bet of 20, 40, 80, 200 or 400 credits'; end if;
  bet := round(bet, 2); dn := den;
  insert into public.slot_state(user_id) values (u) on conflict do nothing;
  select * into s from public.slot_state where user_id = u for update;
  if exists (select 1 from public.slot_bonus where user_id = u) then raise exception 'Open your Pick Bonus first'; end if;
  if s.free_left > 0 then raise exception 'Finish your free spins first'; end if;
  price := round(bet * public._buyx(case when what = 'pick' then 'pick' else mach end), 2);
  perform 1 from public.profiles where id = u and cash >= price for update;
  if not found then raise exception 'Not enough cash'; end if;
  if what = 'pick' then   -- same 12 prizes as the Pick Bonus a spin can give
    update public.profiles set cash = cash - price where id = u returning cash into left_cash;
    insert into public.slot_bonus(user_id, mach, bet, prizes) select u, mach, bet, jsonb_agg(p order by random()) from jsonb_array_elements(
      '[{"k":"cash","x":2},{"k":"cash","x":3},{"k":"cash","x":4},{"k":"cash","x":5},{"k":"cash","x":6},{"k":"cash","x":8},{"k":"cash","x":10},{"k":"cash","x":15},{"k":"mini","x":5},{"k":"minor","x":20},{"k":"bet","x":10},{"k":"stock","x":10}]'::jsonb) p;
    insert into public.spins(user_id, bet, reels, pay, kind, mach, mult) values (u, price, '{}', 0, 'buy', mach, 1);
    return jsonb_build_object('kind', 'buy', 'price', price, 'cash', left_cash, 'bonus', jsonb_build_object('mach', mach, 'bet', bet));
  end if;
  if mach <> 'press' then
    update public.profiles set cash = cash - price where id = u returning cash into left_cash;
    update public.slot_state set free_left = 8, free_bet = bet, free_mach = mach where user_id = u returning * into s;
    insert into public.spins(user_id, bet, reels, pay, kind, mach, mult) values (u, price, '{}', 0, 'buy', mach, 1);
    return jsonb_build_object('kind', 'buy', 'price', price, 'cash', left_cash, 'free_left', s.free_left, 'free_bet', s.free_bet, 'free_mach', s.free_mach);
  end if;
  -- Coin Press: 6 coins in random spots; the rest are high symbols that can't make a way (reels 1,3,5 Bitcoin/Ether, reels 2,4 gold/cash)
  for i in 0 .. 14 loop g := g || (case when (i / 3) % 2 = 0 then 2 else 4 end + floor(random() * 2)::int); end loop;
  select array_agg(p order by random()) into pos from generate_series(1, 15) p;
  for i in 1 .. 6 loop g[pos[i]] := 1; end loop;
  select jsonb_agg(case when z = 1 then public._coinv() end order by n) into cv from unnest(g) with ordinality v(z, n);
  hs := public._press_feature(g, cv);
  tm := (hs->>'x')::numeric;
  select j.pool into jpool from public.slot_pools j where j.denom = dn for update;
  if (hs->>'full')::boolean then
    jamt := round(jpool * least(1, bet / (dn * 400)), 2);
    update public.slot_pools set pool = dn * 200000, last_amount = jamt, last_at = now(), last_nick = (select nickname from public.profiles where id = u) where denom = dn;
    jpool := dn * 200000;
  end if;
  won := round(bet * tm, 2) + jamt;
  update public.profiles set cash = cash - price + won where id = u returning cash into left_cash;
  insert into public.spins(user_id, bet, reels, pay, kind, mach, mult) values (u, price, g, won, 'buy', mach, 1);
  return jsonb_build_object('grid', to_jsonb(g), 'wins', '[]'::jsonb, 'coins', 6, 'free_add', 0, 'kind', 'buy', 'bet', bet, 'price', price, 'jackpot', jamt, 'tier', null, 'mach', mach, 'mult', 1, 'bonus', false, 'cv', cv, 'hs', hs,
    'pool', greatest(dn * 200000, round(jpool, 2)), 'denom', dn, 'pools', public._pools(), 'pay', won, 'cash', left_cash, 'free_left', s.free_left, 'free_bet', s.free_bet, 'free_mach', s.free_mach, 'earned', s.earned);
end $$;

create or replace function public._buyx(mach text) returns numeric language sql immutable as $$
  select case mach when 'rush' then 8.2 when 'vault' then 12.4 when 'pick' then 8.6 else 36 end::numeric $$;

grant execute on function public.buy_bonus(numeric, numeric, text, text) to authenticated;
notify pgrst, 'reload schema';
