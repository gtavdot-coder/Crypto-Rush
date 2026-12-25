-- v8.7 Profit calendar: records each finished Blackjack and Hold'em hand, and adds my_calendar().
-- Profit calendar (JZ, v8.7). A day is a Central day. Slots, trades and predictions already keep their own history;
-- card tables didn't, so each finished hand adds to one running total per player, day and game.
create table if not exists public.table_pl (
  user_id uuid not null references public.profiles(id) on delete cascade,
  day date not null, game text not null check (game in ('bj','pk')), amt numeric not null default 0, n int not null default 0,
  primary key (user_id, day, game));
alter table public.table_pl enable row level security;
revoke all on public.table_pl from public, anon, authenticated;
insert into public.app_settings values ('table_pl_from', (now() at time zone 'America/Chicago')::date::text) on conflict (k) do nothing;   -- first day card tables count
-- select ... from profiles: a seat can outlive its player's account, and that must never stop the table for everyone else
create or replace function public._pl_log(uid uuid, g text, a numeric) returns void language sql security definer set search_path = public as $$
  insert into public.table_pl as t (user_id, day, game, amt, n) select p.id, (now() at time zone 'America/Chicago')::date, g, a, 1 from public.profiles p where p.id = uid
  on conflict (user_id, day, game) do update set amt = t.amt + excluded.amt, n = t.n + 1 $$;
-- one finished Hold'em hand: what each player won minus what they put in
create or replace function public._pk_log(seats jsonb) returns void language sql security definer set search_path = public as $$
  select public._pl_log((e->>'u')::uuid, 'pk', coalesce((e->>'w')::numeric, 0) - coalesce((e->>'p')::numeric, 0))
  from jsonb_array_elements(seats) e where e->>'u' is not null and not (e->>'bot')::boolean and (e->>'in')::boolean $$;
-- One month of my daily profit or loss. Counts what finished that day. Bonuses, mission rewards, the prize wheel and admin money never count.
create or replace function public.my_calendar(month date default null) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare u uuid := public._me(); m date := date_trunc('month', coalesce(month, (now() at time zone 'America/Chicago')::date))::date;
  a timestamptz := m::timestamp at time zone 'America/Chicago'; z timestamptz := (m + interval '1 month') at time zone 'America/Chicago';
begin
  return jsonb_build_object('month', to_char(m, 'YYYY-MM'), 'today', (now() at time zone 'America/Chicago')::date,
    'first', to_char((select created_at from public.profiles where id = u) at time zone 'America/Chicago', 'YYYY-MM'),
    'tables_from', (select v from public.app_settings where k = 'table_pl_from'),
    'days', coalesce((select jsonb_object_agg(d, jsonb_build_object('n', n, 'parts', parts)) from (
      select d, sum(n) n, jsonb_object_agg(g, round(amt, 2)) parts from (
        select (r.at at time zone 'America/Chicago')::date d, case r.kind when 'sell' then 'trade' when 'bet' then 'ud' when 'ebet' then 'pick' else r.kind end g, sum(r.pay - r.stake) amt, count(*) n
          from public.results r where r.user_id = u and r.at >= a and r.at < z and r.kind in ('sell','bet','ebet','parlay','duel','side','guess') group by 1, 2
        union all select (s.at at time zone 'America/Chicago')::date, 'slot', sum(s.pay - case when s.kind in ('cash','buy') then s.bet else 0 end), count(*)
          from public.spins s where s.user_id = u and s.at >= a and s.at < z group by 1
        union all select t.day, t.game, t.amt, t.n from public.table_pl t where t.user_id = u and t.day >= m and t.day < m + interval '1 month') x group by d) y), '{}'));
end $$;
revoke all on function public._pl_log(uuid, text, numeric), public._pk_log(jsonb), public.my_calendar(date) from public, anon, authenticated;
grant execute on function public.my_calendar(date) to authenticated;
-- The five functions below are unchanged except for the _pl_log / _pk_log calls.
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
    if s->>'pu' is not null then perform public._pl_log((s->>'pu')::uuid, 'bj', tot - coalesce((select sum((x->>'b')::numeric) from jsonb_array_elements(s->'hands') x), 0)); end if;
    t.seats := jsonb_set(t.seats, array[i::text], s);
  end loop;
  t.phase := 'done'; t.phase_at := now(); t.turn := -1;
  return t;
end $$;
create or replace function public._pk_show(t public.pk_tables) returns public.pk_tables language plpgsql as $$
declare lv numeric[]; L numeric; prev numeric := 0; slice numeric; best int; nw int; share numeric; rest numeric; j int; sc int[]; won numeric[] := array_fill(0::numeric, array[6]); first int;
begin
  sc := array_fill(-1, array[6]);
  for j in 0 .. 5 loop
    if (t.seats->j->>'in')::boolean and not (t.seats->j->>'f')::boolean then
      sc[j + 1] := public._pk_rank(public._pk_cards(t.seats->j) || t.board);
      t.seats := jsonb_set(t.seats, array[j::text, 'hn'], to_jsonb(public._pk_name(sc[j + 1])));
    end if;
  end loop;
  select array_agg(distinct (e->>'p')::numeric order by (e->>'p')::numeric) into lv from jsonb_array_elements(t.seats) e
    where (e->>'in')::boolean and not (e->>'f')::boolean and (e->>'p')::numeric > 0;
  foreach L in array coalesce(lv, '{}') loop
    select coalesce(sum(least((e->>'p')::numeric, L) - least((e->>'p')::numeric, prev)), 0) into slice from jsonb_array_elements(t.seats) e;
    best := -1; nw := 0;
    for j in 0 .. 5 loop if sc[j + 1] >= 0 and (t.seats->j->>'p')::numeric >= L then
      if sc[j + 1] > best then best := sc[j + 1]; nw := 1; elsif sc[j + 1] = best then nw := nw + 1; end if; end if; end loop;
    share := trunc(slice / nw, 2); rest := slice - share * nw; first := null;
    for j in 0 .. 5 loop if sc[j + 1] = best and (t.seats->j->>'p')::numeric >= L then
      won[j + 1] := won[j + 1] + share + case when first is null then rest else 0 end; first := j; end if; end loop;
    prev := L;
  end loop;
  -- chips folded players put in above every live player's total go to the best live hand
  select coalesce(sum((e->>'p')::numeric - least((e->>'p')::numeric, prev)), 0) into slice from jsonb_array_elements(t.seats) e;
  if slice > 0 then
    best := -1; first := null;
    for j in 0 .. 5 loop if sc[j + 1] > best then best := sc[j + 1]; first := j; end if; end loop;
    won[first + 1] := won[first + 1] + slice;
  end if;
  for j in 0 .. 5 loop
    if won[j + 1] > 0 or sc[j + 1] >= 0 then
      t.seats := jsonb_set(t.seats, array[j::text], (t.seats->j) || jsonb_build_object('st', round((t.seats->j->>'st')::numeric + won[j + 1], 2), 'w', round(won[j + 1], 2),
        'r', case when won[j + 1] <= 0 then 'Lose' else 'Win' end));
    end if;
  end loop;
  perform public._pk_log(t.seats);
  t.phase := 'done'; t.phase_at := now(); t.turn := -1; t.shown := true;
  return t;
end $$;
create or replace function public._pk_take(t public.pk_tables, w int) returns public.pk_tables language plpgsql as $$
declare pot numeric;
begin
  select coalesce(sum((e->>'p')::numeric), 0) into pot from jsonb_array_elements(t.seats) e;
  t.seats := jsonb_set(t.seats, array[w::text], (t.seats->w) || jsonb_build_object('st', (t.seats->w->>'st')::numeric + pot, 'w', pot, 'r', 'Win'));
  perform public._pk_log(t.seats);
  t.phase := 'done'; t.phase_at := now(); t.turn := -1; t.shown := false;
  return t;
end $$;
create or replace function public._pk_clean() returns void language plpgsql as $$
declare t record; e jsonb;
begin
  for t in select * from public.pk_tables where updated < now() - interval '2 hours' for update loop
    if t.phase in ('pre', 'flop', 'turn', 'river') then perform public._pk_log(t.seats); end if;
    for e in select * from jsonb_array_elements(t.seats) loop
      if e->>'u' is not null and not (e->>'bot')::boolean then update public.profiles set cash = cash + (e->>'st')::numeric where id = (e->>'u')::uuid; end if;
      if e ? 'join' then update public.profiles set cash = cash + (e->>'jbuy')::numeric where id = (e->>'join')::uuid; end if;
    end loop;
    delete from public.pk_tables where id = t.id;
  end loop;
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
  if t.phase in ('pre', 'flop', 'turn', 'river') then perform public._pk_log(t.seats); end if;   -- they folded and nobody plays it out: what they put in is lost
  for e in select * from jsonb_array_elements(t.seats) loop
    if coalesce((e->>'lv')::boolean, false) and (e->>'st')::numeric > 0 then update public.profiles set cash = cash + (e->>'st')::numeric where id = (e->>'u')::uuid; end if;
  end loop;
  delete from public.pk_tables where id = t.id;
end $$;
notify pgrst, 'reload schema';
