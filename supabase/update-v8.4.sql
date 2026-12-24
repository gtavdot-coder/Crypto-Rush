-- Crypto Rush update v8.4: card tables. Leaving Blackjack mid-hand plays the hand out and pays you if you win. After 15 minutes
-- without activity you're removed from a table, and your chips go back to your wallet. Paste in a new query in the SQL Editor and press Run.
alter table public.bj_players add column if not exists active timestamptz not null default now();
alter table public.pk_players add column if not exists active timestamptz not null default now();
alter table public.profiles add column if not exists table_kick jsonb;
create or replace function public._bj_out(uid uuid) returns jsonb language plpgsql as $$
declare p record; t public.bj_tables; s jsonb; h int; played boolean := false; bet numeric := 0;
begin
  select * into p from public.bj_players where user_id = uid for update;
  if not found then return null; end if;
  select * into t from public.bj_tables where id = p.table_id for update;
  delete from public.bj_players where user_id = uid;
  s := t.seats->p.seat;
  if s ? 'join' and s->>'join' = uid::text then s := s - 'join' - 'jnick';
  elsif t.phase = 'bet' or jsonb_array_length(s->'hands') = 0 then
    if (s->>'bet')::numeric > 0 and t.phase = 'bet' then update public.profiles set cash = cash + (s->>'bet')::numeric where id = uid; end if;
    s := public._bj_bot(p.seat);
  else
    s := s || '{"lv":true}';
    if t.phase = 'play' then
      played := true;
      select sum((x->>'b')::numeric) into bet from jsonb_array_elements(s->'hands') x;
      for h in 0 .. jsonb_array_length(s->'hands') - 1 loop s := jsonb_set(s, array['hands', h::text, 'd'], 'true'); end loop;
    end if;
  end if;
  t.seats := jsonb_set(t.seats, array[p.seat::text], s);
  if exists (select 1 from jsonb_array_elements(t.seats) e where e ? 'join' or (not (e->>'bot')::boolean and not coalesce((e->>'lv')::boolean, false))) then
    update public.bj_tables set seats = t.seats, updated = now() where id = t.id;
    return case when played then jsonb_build_object('bet', bet) else '{}'::jsonb end;
  end if;
  if t.phase = 'play' then t := public._bj_settle(t); end if;
  delete from public.bj_tables where id = t.id;
  return case when played then jsonb_build_object('bet', bet, 'pay', t.seats->p.seat->'pay') else '{}'::jsonb end;
end $$;
create or replace function public._pk_finish(t public.pk_tables) returns void language plpgsql as $$
declare n int := 0; e jsonb; mv text;
begin
  while t.phase in ('pre', 'flop', 'turn', 'river') and n < 300
    and exists (select 1 from jsonb_array_elements(t.seats) x where coalesce((x->>'lv')::boolean, false) and (x->>'in')::boolean and not (x->>'f')::boolean) loop
    n := n + 1; mv := 'fold';   -- _pk_apply turns a fold into a check when there's nothing to call
    if (t.seats->t.turn->>'bot')::boolean then
      mv := 'call';
      if n <= 60 then begin mv := public._pk_bmove(t, t.turn); exception when others then mv := 'call'; end; end if;
    end if;
    begin t := public._pk_apply(t, t.turn, mv); exception when others then t := public._pk_apply(t, t.turn, 'fold'); end;
    t := public._pk_next(t);
  end loop;
  for e in select * from jsonb_array_elements(t.seats) loop
    if coalesce((e->>'lv')::boolean, false) and (e->>'st')::numeric > 0 then update public.profiles set cash = cash + (e->>'st')::numeric where id = (e->>'u')::uuid; end if;
  end loop;
  delete from public.pk_tables where id = t.id;
end $$;
create or replace function public._pk_out(uid uuid, idle boolean default false) returns jsonb language plpgsql as $$
declare p record; t public.pk_tables; s jsonb; stays boolean := false;
begin
  select * into p from public.pk_players where user_id = uid for update;
  if not found then return null; end if;
  select * into t from public.pk_tables where id = p.table_id for update;
  delete from public.pk_players where user_id = uid;
  s := t.seats->p.seat;
  if s ? 'join' and s->>'join' = uid::text then
    update public.profiles set cash = cash + (s->>'jbuy')::numeric where id = uid;
    s := s - 'join' - 'jnick' - 'jbuy';
  elsif t.phase in ('pre', 'flop', 'turn', 'river') and (s->>'in')::boolean and not (s->>'f')::boolean and (idle or (s->>'a')::boolean) then
    stays := true; s := s || '{"lv":true}';
  else
    update public.profiles set cash = cash + (s->>'st')::numeric where id = uid;
    if t.phase in ('pre', 'flop', 'turn', 'river') and (s->>'in')::boolean then s := s || '{"st":0,"lv":true,"f":true,"lm":"Fold"}';
    else s := public._pk_bot(p.seat, t.sb * 2); end if;
  end if;
  t.seats := jsonb_set(t.seats, array[p.seat::text], s);
  if exists (select 1 from jsonb_array_elements(t.seats) e where e ? 'join' or (not (e->>'bot')::boolean and not coalesce((e->>'lv')::boolean, false))) then
    update public.pk_tables set seats = t.seats, updated = now() where id = t.id;
    if t.phase in ('pre', 'flop', 'turn', 'river') and t.turn = p.seat then perform public._pk_tick(t.id); end if;
  else perform public._pk_finish(t); end if;
  return jsonb_build_object('stays', stays);
end $$;
create or replace function public._table_idle(who uuid default null) returns void language plpgsql security definer set search_path = public, extensions as $$
declare r record; lim timestamptz := now() - interval '15 minutes';
begin
  select * into r from (select 'bj' g, user_id, active from public.bj_players union all select 'pk', user_id, active from public.pk_players) z
    where active < lim and (who is null or user_id = who) order by active limit 1;
  if not found then return; end if;
  if r.g = 'bj' then
    perform 1 from public.bj_players where user_id = r.user_id and active < lim for update skip locked; if not found then return; end if;
    perform public._bj_out(r.user_id);
  else
    perform 1 from public.pk_players where user_id = r.user_id and active < lim for update skip locked; if not found then return; end if;
    perform public._pk_out(r.user_id, true);
  end if;
  update public.profiles set table_kick = jsonb_build_object('g', r.g, 'at', now()) where id = r.user_id;
end $$;
create or replace function public.table_here(seen boolean default false) returns void language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._me();
begin
  update public.bj_players set active = now() where user_id = u;
  update public.pk_players set active = now() where user_id = u;
  if seen then update public.profiles set table_kick = null where id = u; end if;
end $$;
create or replace function public._pk_tick(tid bigint) returns void language plpgsql as $$
declare t public.pk_tables; n int := 0; s jsonb; mv text; moved boolean := false; j int; bb numeric;
begin
  select * into t from public.pk_tables where id = tid for update;
  if not found then return; end if;
  bb := t.sb * 2;
  loop
    n := n + 1; exit when n > 60;
    if t.phase = 'wait' then
      exit when now() - t.phase_at < interval '2 seconds';
      exit when not exists (select 1 from jsonb_array_elements(t.seats) e where e->>'u' is not null and (e->>'st')::numeric >= bb and not coalesce((e->>'lv')::boolean, false));
      t := public._pk_deal(t); moved := true;
      exit when t.phase = 'wait';
    elsif t.phase in ('pre', 'flop', 'turn', 'river') then
      s := t.seats->t.turn;
      if (s->>'bot')::boolean then
        exit when now() - t.phase_at < interval '1100 milliseconds';
        begin mv := public._pk_bmove(t, t.turn); exception when others then mv := 'call'; end;
      elsif coalesce((s->>'lv')::boolean, false) then mv := 'fold';
      else
        exit when now() - t.phase_at < interval '25 seconds';
        mv := case when t.cur <= (s->>'b')::numeric then 'check' else 'fold' end;   -- out of time
      end if;
      begin t := public._pk_apply(t, t.turn, mv); exception when others then t := public._pk_apply(t, t.turn, 'fold'); end;
      t := public._pk_next(t); moved := true;
    elsif t.phase = 'done' then
      exit when now() - t.phase_at < case when t.shown then interval '8 seconds' else interval '5 seconds' end;
      -- between hands: seat friends who joined, hand left seats back to computer players, reload broke computer players
      for j in 0 .. 5 loop
        s := t.seats->j;
        if s ? 'join' then s := jsonb_build_object('u', s->'join', 'nick', s->'jnick', 'bot', false, 'st', s->'jbuy', 'b', 0, 'p', 0, 'c', '[]'::jsonb, 'in', false, 'f', false, 'a', false, 'ac', false);
        elsif coalesce((s->>'lv')::boolean, false) then
          if (s->>'st')::numeric > 0 then update public.profiles set cash = cash + (s->>'st')::numeric where id = (s->>'u')::uuid; end if;   -- left while still in the hand
          s := public._pk_bot(j, bb);
        elsif (s->>'bot')::boolean and (s->>'st')::numeric < bb then s := s || jsonb_build_object('st', bb * 100);
        end if;
        t.seats := jsonb_set(t.seats, array[j::text], s);
      end loop;
      if not exists (select 1 from jsonb_array_elements(t.seats) e where not (e->>'bot')::boolean) then delete from public.pk_tables where id = tid; return; end if;
      t.phase := 'wait'; t.phase_at := now() - interval '2 seconds'; moved := true;
    else exit;
    end if;
  end loop;
  if moved then
    update public.pk_tables set phase = t.phase, phase_at = t.phase_at, deck = t.deck, board = t.board, btn = t.btn, turn = t.turn, cur = t.cur, minr = t.minr,
      seats = t.seats, hand = t.hand, shown = t.shown, updated = now() where id = tid;
  end if;
end $$;
create or replace function public.bj_state() returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._me(); tid bigint; act timestamptz;
begin
  perform public._table_idle(u);
  select table_id, active into tid, act from public.bj_players where user_id = u;
  if tid is null then return (select jsonb_build_object('table', null, 'cash', cash, 'kick', table_kick) from public.profiles where id = u); end if;
  perform public._bj_tick(tid);
  return public._bj_view(tid, u) || jsonb_build_object('idle', greatest(0, round(900 - extract(epoch from now() - act))));
end $$;
create or replace function public.bj_open() returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._play(); tid bigint;
begin
  perform public._table_idle(u);
  delete from public.bj_tables t where updated < now() - interval '2 hours' and not exists (select 1 from public.bj_players p where p.table_id = t.id);
  update public.bj_players set active = now() where user_id = u returning table_id into tid;
  if tid is null then
    insert into public.bj_tables(host, seats) values (u, jsonb_build_array(public._bj_bot(0), public._bj_bot(1),
      jsonb_build_object('u', u, 'nick', (select nickname from public.profiles where id = u), 'bot', false, 'bet', 0, 'hands', '[]'::jsonb), public._bj_bot(3), public._bj_bot(4))) returning id into tid;
    insert into public.bj_players values (u, tid, 2);
  end if;
  return public.bj_state();
end $$;
create or replace function public.bj_leave() returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._me(); r jsonb;
begin
  r := public._bj_out(u);
  return jsonb_build_object('table', null, 'left', r, 'cash', (select cash from public.profiles where id = u));
end $$;
create or replace function public.bj_bet(amount numeric) returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._play(); p record; t public.bj_tables; s jsonb;
begin
  amount := round(amount, 2);
  if amount is null or amount < 1 or amount > 10000 then raise exception 'Bets are $1 to $10,000'; end if;
  update public.bj_players set active = now() where user_id = u returning * into p;
  if not found then raise exception 'Sit at a table first'; end if;
  perform public._bj_tick(p.table_id);
  select * into t from public.bj_tables where id = p.table_id for update;
  s := t.seats->p.seat;
  if t.phase <> 'bet' or (s->>'bot')::boolean or s->>'u' <> u::text then raise exception 'Wait for the next round'; end if;
  if (s->>'bet')::numeric > 0 then raise exception 'Your bet is in'; end if;
  update public.profiles set cash = cash - amount where id = u and cash >= amount;
  if not found then raise exception 'Not enough cash'; end if;
  t.seats := jsonb_set(t.seats, array[p.seat::text, 'bet'], to_jsonb(amount));
  update public.bj_tables set seats = t.seats, bet_at = coalesce(bet_at, now()), updated = now() where id = t.id;
  return public.bj_state();
end $$;
create or replace function public.bj_act(act text) returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._play(); p record; t public.bj_tables; hd jsonb; c int[]; i int; h int; b numeric; c2 int[];
begin
  update public.bj_players set active = now() where user_id = u returning * into p;
  if not found then raise exception 'Sit at a table first'; end if;
  perform public._bj_tick(p.table_id);
  select * into t from public.bj_tables where id = p.table_id for update;
  i := t.turn / 10; h := t.turn % 10;
  if t.phase <> 'play' or t.turn < 0 or i <> p.seat or t.seats->i->>'u' <> u::text then raise exception 'It isn''t your turn'; end if;
  hd := t.seats->i->'hands'->h; c := array(select jsonb_array_elements_text(hd->'c')::int); b := (hd->>'b')::numeric;
  if act = 'stand' then hd := hd || '{"d":true}';
  elsif act = 'hit' then c := c || t.shoe[1]; t.shoe := t.shoe[2:]; hd := hd || jsonb_build_object('c', to_jsonb(c)); if public._bj_val(c) >= 21 then hd := hd || '{"d":true}'; end if;
  elsif act = 'double' then
    if array_length(c, 1) <> 2 then raise exception 'Double only on your first two cards'; end if;
    update public.profiles set cash = cash - b where id = u and cash >= b; if not found then raise exception 'Not enough cash to double'; end if;
    c := c || t.shoe[1]; t.shoe := t.shoe[2:]; hd := hd || jsonb_build_object('c', to_jsonb(c), 'b', b * 2, 'x', true, 'd', true);
  elsif act = 'split' then
    if array_length(c, 1) <> 2 or jsonb_array_length(t.seats->i->'hands') <> 1 or least(c[1] % 13, 9) <> least(c[2] % 13, 9) then raise exception 'You can split two cards of the same value, once'; end if;
    update public.profiles set cash = cash - b where id = u and cash >= b; if not found then raise exception 'Not enough cash to split'; end if;
    c2 := array[c[2], t.shoe[2]]; c := array[c[1], t.shoe[1]]; t.shoe := t.shoe[3:];
    t.seats := jsonb_set(t.seats, array[i::text, 'hands'], jsonb_build_array(
      jsonb_build_object('c', to_jsonb(c), 'b', b, 'd', c[1] % 13 = 0 or public._bj_val(c) = 21, 'x', false, 's', true),
      jsonb_build_object('c', to_jsonb(c2), 'b', b, 'd', c2[1] % 13 = 0 or public._bj_val(c2) = 21, 'x', false, 's', true)));
    update public.bj_tables set seats = t.seats, shoe = t.shoe, phase_at = now(), updated = now() where id = t.id;
    perform public._bj_tick(t.id);
    return public.bj_state();
  else raise exception 'Unknown move';
  end if;
  t.seats := jsonb_set(t.seats, array[i::text, 'hands', h::text], hd);
  update public.bj_tables set seats = t.seats, shoe = t.shoe, phase_at = now(), updated = now() where id = t.id;
  return public.bj_state();
end $$;
create or replace function public.pk_state() returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._me(); tid bigint; act timestamptz;
begin
  perform public._table_idle(u);
  select table_id, active into tid, act from public.pk_players where user_id = u;
  if tid is null then return (select jsonb_build_object('table', null, 'cash', cash, 'kick', table_kick) from public.profiles where id = u); end if;
  perform public._pk_tick(tid);
  return public._pk_view(tid, u) || jsonb_build_object('idle', greatest(0, round(900 - extract(epoch from now() - act))));
end $$;
create or replace function public.pk_open(sb numeric default 5) returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._play(); tid bigint; buy numeric; bb numeric;
begin
  perform public._table_idle(u);
  perform public._pk_clean();
  update public.pk_players set active = now() where user_id = u returning table_id into tid;
  if tid is null then
    if sb not in (1, 5, 25, 100, 500) then raise exception 'Pick a table size'; end if;
    bb := sb * 2;
    select least(cash, bb * 100) into buy from public.profiles where id = u;
    if buy < bb * 20 then raise exception 'You need at least % to sit at this table', to_char(bb * 20, 'FM$999,999,990'); end if;
    update public.profiles set cash = cash - buy where id = u;
    insert into public.pk_tables(host, sb, seats) values (u, sb, jsonb_build_array(
      jsonb_build_object('u', u, 'nick', (select nickname from public.profiles where id = u), 'bot', false, 'st', buy, 'b', 0, 'p', 0, 'c', '[]'::jsonb, 'in', false, 'f', false, 'a', false, 'ac', false),
      public._pk_bot(1, bb), public._pk_bot(2, bb), public._pk_bot(3, bb), public._pk_bot(4, bb), public._pk_bot(5, bb))) returning id into tid;
    insert into public.pk_players values (u, tid, 0);
  end if;
  return public.pk_state();
end $$;
create or replace function public.pk_leave() returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._me(); r jsonb;
begin
  r := public._pk_out(u);
  return jsonb_build_object('table', null, 'left', r, 'cash', (select cash from public.profiles where id = u));
end $$;
create or replace function public.pk_rebuy() returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._play(); p record; t public.pk_tables; s jsonb; buy numeric; bb numeric;
begin
  update public.pk_players set active = now() where user_id = u returning * into p;
  if not found then raise exception 'Sit at a table first'; end if;
  select * into t from public.pk_tables where id = p.table_id for update;
  s := t.seats->p.seat; bb := t.sb * 2;
  if s->>'u' <> u::text then raise exception 'Wait for your seat'; end if;
  if (s->>'in')::boolean and not (s->>'f')::boolean and t.phase in ('pre', 'flop', 'turn', 'river') then raise exception 'Finish this hand first'; end if;
  buy := least((select cash from public.profiles where id = u), bb * 100 - (s->>'st')::numeric);
  if buy <= 0 or (s->>'st')::numeric + buy < bb * 20 then raise exception 'Not enough cash to buy in'; end if;
  update public.profiles set cash = cash - buy where id = u;
  update public.pk_tables set seats = jsonb_set(seats, array[p.seat::text, 'st'], to_jsonb((s->>'st')::numeric + buy)), updated = now() where id = t.id;
  return public.pk_state();
end $$;
create or replace function public.pk_act(act text, amount numeric default 0) returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._play(); p record; t public.pk_tables;
begin
  update public.pk_players set active = now() where user_id = u returning * into p;
  if not found then raise exception 'Sit at a table first'; end if;
  perform public._pk_tick(p.table_id);
  select * into t from public.pk_tables where id = p.table_id for update;
  if t.phase not in ('pre', 'flop', 'turn', 'river') or t.turn <> p.seat or t.seats->p.seat->>'u' <> u::text then raise exception 'It isn''t your turn'; end if;
  if act not in ('fold', 'check', 'call', 'raise') then raise exception 'Unknown move'; end if;
  t := public._pk_apply(t, p.seat, case when act = 'raise' then 'raise:' || amount else act end);
  t := public._pk_next(t);
  update public.pk_tables set phase = t.phase, phase_at = t.phase_at, deck = t.deck, board = t.board, turn = t.turn, cur = t.cur, minr = t.minr,
    seats = t.seats, shown = t.shown, updated = now() where id = t.id;
  return public.pk_state();
end $$;
create or replace function public.presence(dev text) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare n int; d date := (now() at time zone 'America/Chicago')::date;
begin
  if dev is null or length(dev) < 8 or length(dev) > 64 then return; end if;
  -- anyone online clears one idle card player a minute, even one whose game is closed (v8.4)
  begin perform public._table_idle(); exception when others then raise warning 'table_idle: %', sqlerrm; end;
  insert into public.presence(dev, user_id, at) values (dev, auth.uid(), now())
    on conflict on constraint presence_pkey do update set at = now(), user_id = coalesce(excluded.user_id, presence.user_id);
  if random() < 0.02 then delete from public.presence where at < now() - interval '2 days'; end if;
  n := (select count(*) from public.presence where at > now() - interval '2 minutes');
  insert into public.peak_players(day, peak, at) values (d, n, now())
    on conflict (day) do update set peak = excluded.peak, at = now() where peak_players.peak < excluded.peak;
end $$;
create or replace function public.my_state() returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := auth.uid(); pr record; wb numeric := 0;
begin
  if u is null then return null; end if;
  begin perform public._table_idle(u); exception when others then raise warning 'table_idle: %', sqlerrm; end;
  update public.profiles set last_seen = now() where id = u returning * into pr;
  if not found then return jsonb_build_object('nickname', null); end if;
  if not pr.welcome_bonus then
    update public.profiles set cash = cash + 20000, welcome_bonus = true where id = u returning * into pr; wb := 20000;
  end if;
  return jsonb_build_object(
    'nickname', pr.nickname::text, 'cash', pr.cash, 'held', jsonb_build_object('pk', public._pk_held(u), 'bj', public._bj_held(u)), 'kick', pr.table_kick,
    'seat', (select g from (select 'bj' g, active from public.bj_players where user_id = u union all select 'pk', active from public.pk_players where user_id = u) z order by active desc limit 1), 'welcome', wb, 'imported', pr.imported, 'is_admin', pr.is_admin, 'admin_role', pr.admin_role, 'hidden', pr.hidden, 'banned', pr.banned, 'suspended_until', case when pr.suspended_until > now() then pr.suspended_until end,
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
revoke all on function public._bj_out(uuid), public._pk_finish(public.pk_tables), public._pk_out(uuid, boolean), public._table_idle(uuid), public.table_here(boolean) from public, anon, authenticated;
grant execute on function public.table_here(boolean) to authenticated;
notify pgrst, 'reload schema';
