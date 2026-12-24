-- Crypto Rush update v7.9: Blackjack tables. Paste in a new query in the SQL Editor and press Run.
-- ===== Blackjack (v7.9, JZ): 5-seat tables. Computer players fill empty seats; friends can join and take a seat. =====
-- The server shuffles (6 decks, fresh every round), deals and plays the dealer. Dealer stands on all 17s, blackjack pays 3 to 2,
-- double on any first two cards, split once. Computer players bet pretend chips (not anyone's money) and play basic strategy.
-- The round moves forward whenever anyone at the table asks for the state (every second or so), so there is no background job.
create table if not exists public.bj_tables (
  id bigserial primary key, host uuid not null references public.profiles(id) on delete cascade,
  phase text not null default 'bet', phase_at timestamptz not null default now(), bet_at timestamptz,
  shoe int[] not null default '{}', dealer int[] not null default '{}', turn int not null default -1,
  seats jsonb not null, round int not null default 0, updated timestamptz not null default now());
create table if not exists public.bj_players (user_id uuid primary key references public.profiles(id) on delete cascade,
  table_id bigint not null references public.bj_tables(id) on delete cascade, seat int not null);
alter table public.bj_tables enable row level security; alter table public.bj_players enable row level security;

create or replace function public._bj_val(c int[]) returns int language sql immutable as $$
  select case when s + 10 <= 21 and a > 0 then s + 10 else s end from (
    select coalesce(sum(case when x % 13 = 0 then 1 when x % 13 >= 9 then 10 else x % 13 + 1 end), 0)::int s,
           count(*) filter (where x % 13 = 0) a from unnest(c) x) t $$;
create or replace function public._bj_soft(c int[]) returns boolean language sql immutable as $$
  select exists (select 1 from unnest(c) x where x % 13 = 0) and
    (select coalesce(sum(case when x % 13 = 0 then 1 when x % 13 >= 9 then 10 else x % 13 + 1 end), 0) from unnest(c) x) + 10 <= 21 $$;
create or replace function public._bj_bot(i int) returns jsonb language sql immutable as $$
  select jsonb_build_object('u', null, 'nick', (array['Ace Bot','Lucky Bot','Chip Bot','Ivy Bot','Max Bot'])[i + 1], 'bot', true, 'bet', 0, 'hands', '[]'::jsonb) $$;
-- basic strategy for computer players: h(it), s(tand), d(ouble)
create or replace function public._bj_move(c int[], up int) returns text language plpgsql immutable as $$
declare v int := public._bj_val(c); d int := case when up % 13 = 0 then 11 when up % 13 >= 9 then 10 else up % 13 + 1 end;
begin
  if array_length(c, 1) = 2 and not public._bj_soft(c) and (v = 11 or (v = 10 and d <= 9) or (v = 9 and d between 3 and 6)) then return 'd'; end if;
  if public._bj_soft(c) then return case when v >= 19 or (v = 18 and d <= 8) then 's' else 'h' end; end if;
  if v >= 17 then return 's'; end if;
  if v >= 13 then return case when d <= 6 then 's' else 'h' end; end if;
  if v = 12 then return case when d between 4 and 6 then 's' else 'h' end; end if;
  return 'h';
end $$;

-- deal a new round
create or replace function public._bj_deal(t public.bj_tables) returns public.bj_tables language plpgsql as $$
declare i int; s jsonb; sh int[];
begin
  select array_agg(c % 52 order by random()) into sh from generate_series(0, 311) c;
  for i in 0 .. 4 loop
    s := t.seats->i;
    if (s->>'bot')::boolean then s := s || jsonb_build_object('bet', (array[25, 50, 100, 250])[1 + floor(random() * 4)::int]); end if;
    if (s->>'bet')::numeric > 0 then
      s := s || jsonb_build_object('hands', jsonb_build_array(jsonb_build_object('c', jsonb_build_array(sh[1], sh[2]), 'b', (s->>'bet')::numeric, 'd', false, 'x', false)), 'pu', s->'u');
      sh := sh[3:];
    end if;
    t.seats := jsonb_set(t.seats, array[i::text], s);
  end loop;
  t.dealer := array[sh[1], sh[2]]; t.shoe := sh[3:]; t.round := t.round + 1;
  -- blackjacks stand by themselves
  for i in 0 .. 4 loop
    if jsonb_array_length(t.seats->i->'hands') > 0 and public._bj_val(array(select jsonb_array_elements_text(t.seats->i->'hands'->0->'c')::int)) = 21 then
      t.seats := jsonb_set(t.seats, array[i::text, 'hands', '0', 'd'], 'true'); end if;
  end loop;
  t.phase := 'play'; t.phase_at := now(); t.turn := -1;
  return t;
end $$;

-- settle: dealer draws to 17, then everyone is paid
create or replace function public._bj_settle(t public.bj_tables) returns public.bj_tables language plpgsql as $$
declare i int; h int; s jsonb; hd jsonb; c int[]; v int; dv int; dbj boolean; pay numeric; tot numeric; live boolean := false; bj boolean;
begin
  dbj := public._bj_val(t.dealer) = 21 and array_length(t.dealer, 1) = 2;
  for i in 0 .. 4 loop for h in 0 .. coalesce(jsonb_array_length(t.seats->i->'hands'), 0) - 1 loop
    if public._bj_val(array(select jsonb_array_elements_text(t.seats->i->'hands'->h->'c')::int)) <= 21 then live := true; end if; end loop; end loop;
  if live and not dbj then
    while public._bj_val(t.dealer) < 17 loop t.dealer := t.dealer || t.shoe[1]; t.shoe := t.shoe[2:]; end loop;
  end if;
  dv := public._bj_val(t.dealer);
  for i in 0 .. 4 loop
    s := t.seats->i; tot := 0;
    for h in 0 .. coalesce(jsonb_array_length(s->'hands'), 0) - 1 loop
      hd := s->'hands'->h; c := array(select jsonb_array_elements_text(hd->'c')::int); v := public._bj_val(c);
      bj := v = 21 and array_length(c, 1) = 2 and jsonb_array_length(s->'hands') = 1;
      pay := case when v > 21 then 0
                  when bj and dbj then (hd->>'b')::numeric
                  when bj then (hd->>'b')::numeric * 2.5
                  when dbj then 0
                  when dv > 21 or v > dv then (hd->>'b')::numeric * 2
                  when v = dv then (hd->>'b')::numeric else 0 end;
      s := jsonb_set(s, array['hands', h::text, 'p'], to_jsonb(pay));
      s := jsonb_set(s, array['hands', h::text, 'r'], to_jsonb(case when v > 21 then 'Bust' when bj and not dbj then 'Blackjack!' when pay > (hd->>'b')::numeric then 'Win' when pay = (hd->>'b')::numeric and pay > 0 then 'Push' else 'Lose' end));
      tot := tot + pay;
    end loop;
    s := s || jsonb_build_object('pay', tot);
    if s->>'pu' is not null and tot > 0 then update public.profiles set cash = cash + tot where id = (s->>'pu')::uuid; end if;
    t.seats := jsonb_set(t.seats, array[i::text], s);
  end loop;
  t.phase := 'done'; t.phase_at := now(); t.turn := -1;
  return t;
end $$;

-- move the table forward by however much time has passed
create or replace function public._bj_tick(tid bigint) returns void language plpgsql as $$
declare t public.bj_tables; n int := 0; i int; h int; s jsonb; hd jsonb; c int[]; m text; humans int; ready int; moved boolean := false;
begin
  select * into t from public.bj_tables where id = tid for update;
  if not found then return; end if;
  loop
    n := n + 1; exit when n > 40;
    if t.phase = 'bet' then
      select count(*) filter (where not (x->>'bot')::boolean and x->>'u' is not null), count(*) filter (where not (x->>'bot')::boolean and (x->>'bet')::numeric > 0)
        into humans, ready from jsonb_array_elements(t.seats) x;
      exit when ready = 0 or (ready < humans and now() - t.bet_at < interval '15 seconds');
      t := public._bj_deal(t); moved := true;
    elsif t.phase = 'play' then
      -- whose turn: first seat with a hand that isn't done
      i := null;
      for i2 in 0 .. 4 loop
        for h2 in 0 .. coalesce(jsonb_array_length(t.seats->i2->'hands'), 0) - 1 loop
          if not (t.seats->i2->'hands'->h2->>'d')::boolean then i := i2; h := h2; exit; end if;
        end loop;
        exit when i is not null;
      end loop;
      if public._bj_val(t.dealer) = 21 and t.dealer[1] % 13 in (0, 9, 10, 11, 12) then i := null; end if;   -- dealer peeks: blackjack ends it
      if i is null then t := public._bj_settle(t); moved := true; continue; end if;
      if t.turn <> i * 10 + h then t.turn := i * 10 + h; t.phase_at := now(); moved := true; end if;
      s := t.seats->i; hd := s->'hands'->h; c := array(select jsonb_array_elements_text(hd->'c')::int);
      if (s->>'bot')::boolean then
        exit when now() - t.phase_at < interval '900 milliseconds';
        m := public._bj_move(c, t.dealer[1]);
      else
        exit when now() - t.phase_at < interval '25 seconds';
        m := 's';   -- out of time: stand
      end if;
      if m = 's' then hd := hd || '{"d":true}';
      else
        c := c || t.shoe[1]; t.shoe := t.shoe[2:];
        hd := hd || jsonb_build_object('c', to_jsonb(c));
        if m = 'd' then hd := hd || jsonb_build_object('b', (hd->>'b')::numeric * 2, 'x', true, 'd', true); end if;
        if public._bj_val(c) >= 21 then hd := hd || '{"d":true}'; end if;
      end if;
      t.seats := jsonb_set(t.seats, array[i::text, 'hands', h::text], hd); t.phase_at := now(); moved := true;
    elsif t.phase = 'done' then
      exit when now() - t.phase_at < interval '6 seconds';
      -- new round: apply joins and leaves, clear hands
      for i in 0 .. 4 loop
        s := t.seats->i;
        if s ? 'join' then s := jsonb_build_object('u', s->'join', 'nick', s->'jnick', 'bot', false, 'bet', 0, 'hands', '[]'::jsonb);
        elsif coalesce((s->>'lv')::boolean, false) then s := public._bj_bot(i);
        else s := (s - 'pay' - 'pu') || jsonb_build_object('bet', 0, 'hands', '[]'::jsonb); end if;
        t.seats := jsonb_set(t.seats, array[i::text], s);
      end loop;
      t.phase := 'bet'; t.phase_at := now(); t.bet_at := null; t.dealer := '{}'; t.turn := -1; moved := true;
      if not exists (select 1 from jsonb_array_elements(t.seats) x where not (x->>'bot')::boolean) then delete from public.bj_tables where id = tid; return; end if;
    else exit;
    end if;
  end loop;
  if moved then
    update public.bj_tables set phase = t.phase, phase_at = t.phase_at, bet_at = t.bet_at, shoe = t.shoe, dealer = t.dealer, turn = t.turn, seats = t.seats, round = t.round, updated = now() where id = tid;
  end if;
end $$;

-- what a player sees (the dealer's hole card and the shoe stay hidden during the round)
create or replace function public._bj_view(tid bigint, u uuid) returns jsonb language plpgsql as $$
declare t public.bj_tables; me int; secs numeric; hid boolean;
begin
  select * into t from public.bj_tables where id = tid;
  if not found then return jsonb_build_object('table', null, 'cash', (select cash from public.profiles where id = u)); end if;
  select seat into me from public.bj_players where user_id = u;
  hid := t.phase in ('bet', 'play');
  secs := case when t.phase = 'bet' and t.bet_at is not null then 15 - extract(epoch from now() - t.bet_at)
               when t.phase = 'play' then 25 - extract(epoch from now() - t.phase_at)
               when t.phase = 'done' then 6 - extract(epoch from now() - t.phase_at) end;
  return jsonb_build_object('table', t.id, 'host', (select nickname from public.profiles where id = t.host), 'phase', t.phase, 'round', t.round, 'turn', t.turn, 'secs', greatest(0, round(secs)),
    'dealer', case when hid and array_length(t.dealer, 1) >= 2 then jsonb_build_array(t.dealer[1], -1) else to_jsonb(t.dealer) end,
    'dval', case when hid and array_length(t.dealer, 1) >= 2 then public._bj_val(array[t.dealer[1]]) else public._bj_val(t.dealer) end,
    'seats', (select jsonb_agg(jsonb_build_object('nick', x->'nick', 'bot', x->'bot', 'bet', x->'bet', 'me', (x->>'u') = u::text or (x->>'join') = u::text, 'join', x ? 'join', 'pay', x->'pay',
        'hands', (select coalesce(jsonb_agg(hd || jsonb_build_object('v', public._bj_val(array(select jsonb_array_elements_text(hd->'c')::int)))), '[]') from jsonb_array_elements(x->'hands') hd)) order by o)
      from jsonb_array_elements(t.seats) with ordinality a(x, o)),
    'me', me, 'cash', (select cash from public.profiles where id = u));
end $$;

create or replace function public.bj_state() returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._me(); tid bigint;
begin
  select table_id into tid from public.bj_players where user_id = u;
  if tid is null then return jsonb_build_object('table', null, 'cash', (select cash from public.profiles where id = u)); end if;
  perform public._bj_tick(tid);
  return public._bj_view(tid, u);
end $$;

-- sit at your own table (or stay at the one you're at)
create or replace function public.bj_open() returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._play(); tid bigint;
begin
  delete from public.bj_tables where updated < now() - interval '2 hours';
  select table_id into tid from public.bj_players where user_id = u;
  if tid is null then
    insert into public.bj_tables(host, seats) values (u, jsonb_build_array(public._bj_bot(0), public._bj_bot(1),
      jsonb_build_object('u', u, 'nick', (select nickname from public.profiles where id = u), 'bot', false, 'bet', 0, 'hands', '[]'::jsonb), public._bj_bot(3), public._bj_bot(4))) returning id into tid;
    insert into public.bj_players values (u, tid, 2);
  end if;
  return public.bj_state();
end $$;

create or replace function public.bj_leave() returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._me(); p record; t public.bj_tables; s jsonb;
begin
  select * into p from public.bj_players where user_id = u;
  if not found then return jsonb_build_object('table', null); end if;
  select * into t from public.bj_tables where id = p.table_id for update;
  delete from public.bj_players where user_id = u;
  s := t.seats->p.seat;
  if s ? 'join' and s->>'join' = u::text then s := s - 'join' - 'jnick';
  elsif t.phase = 'bet' or jsonb_array_length(s->'hands') = 0 then   -- no money on the table: hand the seat back now (a bet placed is refunded)
    if (s->>'bet')::numeric > 0 and t.phase = 'bet' then update public.profiles set cash = cash + (s->>'bet')::numeric where id = u; end if;
    s := public._bj_bot(p.seat);
  else s := s || '{"lv":true}'; end if;   -- mid-round: your hands stand and still pay you
  update public.bj_tables set seats = jsonb_set(seats, array[p.seat::text], s), updated = now() where id = t.id;
  if not exists (select 1 from public.bj_tables x, jsonb_array_elements(x.seats) e where x.id = t.id and not (e->>'bot')::boolean and not coalesce((e->>'lv')::boolean, false)) then
    delete from public.bj_tables where id = t.id; end if;
  return jsonb_build_object('table', null, 'cash', (select cash from public.profiles where id = u));
end $$;

-- join a friend's table: take a computer seat now, or at the start of the next round
create or replace function public.bj_join(nick text) returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._play(); f uuid; tid bigint; t public.bj_tables; i int; k int := null;
begin
  select id into f from public.profiles where lower(nickname) = lower(nick);
  if f is null or not exists (select 1 from public.friendships where status = 'accepted' and ((a = u and b = f) or (a = f and b = u))) then raise exception 'You can only join a friend''s table'; end if;
  select table_id into tid from public.bj_players where user_id = f;
  if tid is null then raise exception '% isn''t at a table right now', nick; end if;
  if exists (select 1 from public.bj_players where user_id = u and table_id = tid) then return public.bj_state(); end if;
  perform public.bj_leave();
  select * into t from public.bj_tables where id = tid for update;
  for i in 0 .. 4 loop if (t.seats->i->>'bot')::boolean and not (t.seats->i ? 'join') then k := i; exit; end if; end loop;
  if k is null then raise exception 'That table is full'; end if;
  if t.phase = 'bet' then t.seats := jsonb_set(t.seats, array[k::text], jsonb_build_object('u', u, 'nick', (select nickname from public.profiles where id = u), 'bot', false, 'bet', 0, 'hands', '[]'::jsonb));
  else t.seats := jsonb_set(t.seats, array[k::text], (t.seats->k) || jsonb_build_object('join', u, 'jnick', (select nickname from public.profiles where id = u))); end if;
  update public.bj_tables set seats = t.seats, updated = now() where id = tid;
  insert into public.bj_players values (u, tid, k);
  return public.bj_state();
end $$;

create or replace function public.bj_bet(amount numeric) returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._play(); p record; t public.bj_tables; s jsonb;
begin
  amount := round(amount, 2);
  if amount is null or amount < 1 or amount > 10000 then raise exception 'Bets are $1 to $10,000'; end if;
  select * into p from public.bj_players where user_id = u;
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
  select * into p from public.bj_players where user_id = u;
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

-- friends sitting at a table you could join
create or replace function public.bj_friends() returns jsonb language sql security definer set search_path = public, extensions as $$
  select coalesce(jsonb_agg(jsonb_build_object('nick', pr.nickname, 'open', (select count(*) from jsonb_array_elements(t.seats) e where (e->>'bot')::boolean and not e ? 'join'))), '[]')
  from public.friendships f join public.profiles pr on pr.id = case when f.a = public._me() then f.b else f.a end
  join public.bj_players bp on bp.user_id = pr.id join public.bj_tables t on t.id = bp.table_id
  where f.status = 'accepted' and public._me() in (f.a, f.b)
    and not exists (select 1 from public.bj_players m where m.user_id = public._me() and m.table_id = t.id) $$;

revoke all on function public._bj_val(int[]), public._bj_soft(int[]), public._bj_bot(int), public._bj_move(int[], int), public._bj_deal(public.bj_tables),
  public._bj_settle(public.bj_tables), public._bj_tick(bigint), public._bj_view(bigint, uuid) from public, anon, authenticated;
grant execute on function public.bj_state(), public.bj_open(), public.bj_leave(), public.bj_join(text), public.bj_bet(numeric), public.bj_act(text), public.bj_friends() to authenticated;
notify pgrst, 'reload schema';
