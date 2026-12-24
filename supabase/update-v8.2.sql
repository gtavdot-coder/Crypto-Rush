-- Crypto Rush update v8.2: Texas Hold'em tables. Paste in a new query in the SQL Editor and press Run.
-- ===== Texas Hold'em (v8.2, JZ): 6-seat no-limit tables. Computer players fill empty seats; friends can take one. =====
-- You buy in with chips from your wallet (100 big blinds) and get your chips back when you leave.
-- Computer players play with the house's chips, never anyone's money. The table moves forward whenever someone
-- at it asks for the state (every second or so), so there is no background job.
create table if not exists public.pk_tables (
  id bigserial primary key, host uuid not null references public.profiles(id) on delete cascade,
  sb numeric not null, phase text not null default 'wait', phase_at timestamptz not null default now(),
  deck int[] not null default '{}', board int[] not null default '{}', btn int not null default 0, turn int not null default -1,
  cur numeric not null default 0, minr numeric not null default 0, seats jsonb not null, hand int not null default 0,
  shown boolean not null default false, updated timestamptz not null default now());
create table if not exists public.pk_players (user_id uuid primary key references public.profiles(id) on delete cascade,
  table_id bigint not null references public.pk_tables(id) on delete cascade, seat int not null);
alter table public.pk_tables enable row level security; alter table public.pk_players enable row level security;

-- card c is 0..51: rank c % 13 (0 = ace, 1 = two ... 12 = king), suit c / 13
create or replace function public._pk_r(c int) returns int language sql immutable as $$ select case when c % 13 = 0 then 14 else c % 13 + 1 end $$;
-- highest straight in a set of ranks (5..14), or 0
create or replace function public._pk_str(r int[]) returns int language plpgsql immutable as $$
declare t int; k int; ok boolean;
begin
  if 14 = any(r) then r := r || 1; end if;
  for t in reverse 14 .. 5 loop
    ok := true;
    for k in t - 4 .. t loop if not k = any(r) then ok := false; exit; end if; end loop;
    if ok then return t; end if;
  end loop;
  return 0;
end $$;
-- score of the best 5-card hand in 5 to 7 cards: category * 15^5 + kickers (higher is better)
create or replace function public._pk_rank(c int[]) returns int language plpgsql immutable as $$
declare fr int[]; ar int[]; gr int[]; gc int[]; cat int; k int[]; sf int; st int; sc int := 0; i int;
begin
  select array_agg(public._pk_r(x) order by public._pk_r(x) desc) into fr from unnest(c) x
    where x / 13 = (select x2 / 13 from unnest(c) x2 group by x2 / 13 having count(*) >= 5 limit 1);
  select array_agg(public._pk_r(x)) into ar from unnest(c) x;
  select array_agg(r order by n desc, r desc), array_agg(n order by n desc, r desc) into gr, gc
    from (select public._pk_r(x) r, count(*)::int n from unnest(c) x group by 1) g;
  sf := case when fr is not null then public._pk_str(fr) else 0 end;
  st := public._pk_str(ar);
  if sf > 0 then cat := 8; k := array[sf];
  elsif gc[1] = 4 then cat := 7; k := array[gr[1], (select max(x) from unnest(gr[2:]) x)];
  elsif gc[1] = 3 and coalesce(gc[2], 0) >= 2 then cat := 6; k := array[gr[1], gr[2]];
  elsif fr is not null then cat := 5; k := fr[1:5];
  elsif st > 0 then cat := 4; k := array[st];
  elsif gc[1] = 3 then cat := 3; k := array[gr[1]] || gr[2:3];
  elsif gc[1] = 2 and coalesce(gc[2], 0) = 2 then cat := 2; k := array[gr[1], gr[2], (select max(x) from unnest(gr[3:]) x)];
  elsif gc[1] = 2 then cat := 1; k := array[gr[1]] || gr[2:4];
  else cat := 0; k := gr[1:5]; end if;
  for i in 1 .. 5 loop sc := sc * 15 + coalesce(k[i], 0); end loop;
  return cat * 759375 + sc;
end $$;
create or replace function public._pk_name(sc int) returns text language sql immutable as $$
  select case when sc / 759375 = 8 and (sc % 759375) / 50625 = 14 then 'Royal flush'
    else (array['High card','Pair','Two pair','Three of a kind','Straight','Flush','Full house','Four of a kind','Straight flush'])[sc / 759375 + 1] end $$;

create or replace function public._pk_bot(i int, bb numeric) returns jsonb language sql immutable as $$
  select jsonb_build_object('u', null, 'nick', (array['Ace Bot','Lucky Bot','Chip Bot','Ivy Bot','Max Bot','Rex Bot'])[i + 1], 'bot', true,
    'st', bb * 100, 'b', 0, 'p', 0, 'c', '[]'::jsonb, 'in', false, 'f', false, 'a', false, 'ac', false) $$;
create or replace function public._pk_cards(s jsonb) returns int[] language sql immutable as $$
  select coalesce(array(select jsonb_array_elements_text(s->'c')::int), '{}') $$;

-- apply one move for seat i: fold, check, call, or raise:<total bet this street>
create or replace function public._pk_apply(t public.pk_tables, i int, mv text) returns public.pk_tables language plpgsql as $$
declare s jsonb := t.seats->i; st numeric := (s->>'st')::numeric; b numeric := (s->>'b')::numeric; p numeric := (s->>'p')::numeric;
  tc numeric := t.cur - b; amt numeric; x numeric; j int;
begin
  if mv = 'fold' and tc <= 0 then mv := 'check'; end if;
  if mv = 'check' and tc > 0 then raise exception 'You can''t check, there''s a bet to call'; end if;
  if mv like 'raise:%' then
    amt := round(split_part(mv, ':', 2)::numeric, 2);
    if amt >= st + b then amt := st + b; end if;                                   -- all in
    if amt <= t.cur then mv := 'call';
    elsif amt < t.cur + t.minr and amt < st + b then raise exception 'The smallest raise is to %', to_char(t.cur + t.minr, 'FM$999,999,990.00');
    end if;
  end if;
  if mv = 'fold' then s := s || '{"f":true}';
  elsif mv = 'call' then x := least(tc, st); st := st - x; b := b + x; p := p + x;
  elsif mv like 'raise:%' then
    x := amt - b; st := st - x; p := p + x; b := amt;
    if amt - t.cur >= t.minr then t.minr := amt - t.cur; end if;
    t.cur := amt;
    for j in 0 .. 5 loop
      if j <> i and (t.seats->j->>'in')::boolean and not (t.seats->j->>'f')::boolean and not (t.seats->j->>'a')::boolean then
        t.seats := jsonb_set(t.seats, array[j::text, 'ac'], 'false'); end if;
    end loop;
  elsif mv <> 'check' then raise exception 'Unknown move';
  end if;
  s := s || jsonb_build_object('st', st, 'b', b, 'p', p, 'ac', true, 'a', st <= 0 and not (s->>'f')::boolean,
    'lm', case when mv like 'raise:%' then case when st <= 0 then 'All in' else 'Raise' end when mv = 'call' then case when x = 0 then 'Check' when st <= 0 then 'All in' else 'Call' end else initcap(mv) end);
  t.seats := jsonb_set(t.seats, array[i::text], s);
  return t;
end $$;

-- showdown: split the pot (with side pots) between the best hands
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
  t.phase := 'done'; t.phase_at := now(); t.turn := -1; t.shown := true;
  return t;
end $$;

-- everyone folded but one: they take the pot without showing
create or replace function public._pk_take(t public.pk_tables, w int) returns public.pk_tables language plpgsql as $$
declare pot numeric;
begin
  select coalesce(sum((e->>'p')::numeric), 0) into pot from jsonb_array_elements(t.seats) e;
  t.seats := jsonb_set(t.seats, array[w::text], (t.seats->w) || jsonb_build_object('st', (t.seats->w->>'st')::numeric + pot, 'w', pot, 'r', 'Win'));
  t.phase := 'done'; t.phase_at := now(); t.turn := -1; t.shown := false;
  return t;
end $$;

-- after a move: whose turn is next, or deal the next street, or the showdown
create or replace function public._pk_next(t public.pk_tables) returns public.pk_tables language plpgsql as $$
declare live int; acts int; j int; k int; w int; n int := 0;
begin
  loop
    n := n + 1; exit when n > 8;
    select count(*) filter (where (e->>'in')::boolean and not (e->>'f')::boolean) into live from jsonb_array_elements(t.seats) e;
    if live <= 1 then
      select o - 1 into w from jsonb_array_elements(t.seats) with ordinality a(e, o) where (e->>'in')::boolean and not (e->>'f')::boolean limit 1;
      return public._pk_take(t, w);
    end if;
    -- next seat that still has to act on this street
    for k in 1 .. 6 loop
      j := (greatest(t.turn, 0) + k) % 6;
      if (t.seats->j->>'in')::boolean and not (t.seats->j->>'f')::boolean and not (t.seats->j->>'a')::boolean
         and (not (t.seats->j->>'ac')::boolean or (t.seats->j->>'b')::numeric < t.cur) then
        t.turn := j; t.phase_at := now(); return t; end if;
    end loop;
    -- street is over
    for j in 0 .. 5 loop t.seats := jsonb_set(t.seats, array[j::text], (t.seats->j) || '{"b":0,"ac":false}'); end loop;
    t.cur := 0; t.minr := t.sb * 2;
    if t.phase = 'river' then return public._pk_show(t); end if;
    if t.phase = 'pre' then t.board := t.deck[1:3]; t.deck := t.deck[4:]; t.phase := 'flop';
    elsif t.phase = 'flop' then t.board := t.board || t.deck[1]; t.deck := t.deck[2:]; t.phase := 'turn';
    else t.board := t.board || t.deck[1]; t.deck := t.deck[2:]; t.phase := 'river'; end if;
    for j in 0 .. 5 loop t.seats := jsonb_set(t.seats, array[j::text, 'lm'], 'null'); end loop;
    select count(*) filter (where (e->>'in')::boolean and not (e->>'f')::boolean and not (e->>'a')::boolean) into acts from jsonb_array_elements(t.seats) e;
    if acts <= 1 then
      for j in 0 .. 5 loop t.seats := jsonb_set(t.seats, array[j::text, 'ac'], 'true'); end loop;   -- nobody left to bet: run out the board
    end if;
    t.turn := t.btn; t.phase_at := now();
  end loop;
  return t;
end $$;

-- a computer player's move
create or replace function public._pk_bmove(t public.pk_tables, i int) returns text language plpgsql volatile as $$
declare s jsonb := t.seats->i; c int[] := public._pk_cards(t.seats->i); bb numeric := t.sb * 2; st numeric := (s->>'st')::numeric;
  tc numeric := t.cur - (s->>'b')::numeric; pot numeric; hi int; lo int; str numeric; cat int; bcat int; x numeric; odds numeric; tgt numeric;
begin
  select coalesce(sum((e->>'p')::numeric), 0) into pot from jsonb_array_elements(t.seats) e;
  if array_length(t.board, 1) is null then
    hi := greatest(public._pk_r(c[1]), public._pk_r(c[2])); lo := least(public._pk_r(c[1]), public._pk_r(c[2]));
    str := (hi + lo) / 28.0 * 0.6 + case when hi = lo then 0.3 + lo / 70.0 else 0 end
         + case when c[1] / 13 = c[2] / 13 then 0.06 else 0 end + case when hi - lo <= 2 then 0.04 else 0 end;
  else
    cat := public._pk_rank(c || t.board) / 759375; bcat := public._pk_rank(t.board) / 759375;
    str := case when cat <= bcat then 0.22 when cat = 1 then case when (public._pk_rank(c || t.board) % 759375) / 50625 >= (select max(public._pk_r(bx)) from unnest(t.board) bx) then 0.62 else 0.45 end
                when cat = 2 then 0.72 when cat = 3 then 0.82 when cat = 4 then 0.87 when cat = 5 then 0.9 when cat = 6 then 0.95 else 0.99 end;
  end if;
  x := str + random() * 0.25 - 0.1;
  odds := case when tc > 0 then tc / (pot + tc) else 0 end;
  if x > 0.78 and random() < 0.7 then
    tgt := t.cur + greatest(t.minr, round(pot * 0.6 / bb) * bb);
    return 'raise:' || least(tgt, st + (s->>'b')::numeric);
  elsif tc <= 0 then
    return case when random() < 0.05 then 'raise:' || least(t.cur + t.minr, st + (s->>'b')::numeric) else 'check' end;
  elsif x > odds + 0.15 or (tc <= bb and x > 0.3) then return 'call';
  else return 'fold'; end if;
end $$;

-- start a hand: move the button, post blinds, deal two cards each
create or replace function public._pk_deal(t public.pk_tables) returns public.pk_tables language plpgsql as $$
declare bb numeric := t.sb * 2; j int; k int; s jsonb; part int[] := '{}'; sbs int; bbs int; d int[];
begin
  for j in 0 .. 5 loop
    s := t.seats->j;
    if (s->>'bot')::boolean or (s->>'u' is not null and (s->>'st')::numeric >= bb and not coalesce((s->>'lv')::boolean, false)) then part := part || j; end if;
  end loop;
  if coalesce(array_length(part, 1), 0) < 2 then t.phase := 'wait'; return t; end if;
  select array_agg(c order by random()) into d from generate_series(0, 51) c;
  for j in 0 .. 5 loop
    s := (t.seats->j) - 'w' - 'r' - 'hn' - 'lm';
    if j = any(part) then s := s || jsonb_build_object('in', true, 'f', false, 'a', false, 'ac', false, 'b', 0, 'p', 0, 'c', jsonb_build_array(d[1], d[2])); d := d[3:];
    else s := s || jsonb_build_object('in', false, 'f', false, 'a', false, 'ac', false, 'b', 0, 'p', 0, 'c', '[]'::jsonb); end if;
    t.seats := jsonb_set(t.seats, array[j::text], s);
  end loop;
  t.deck := d; t.board := '{}'; t.hand := t.hand + 1; t.shown := false;
  -- button, small blind, big blind: the next seats in the hand
  t.btn := (select x from unnest(part) x where x > t.btn order by x limit 1); if t.btn is null then t.btn := part[1]; end if;
  sbs := coalesce((select x from unnest(part) x where x > t.btn order by x limit 1), part[1]);
  if array_length(part, 1) = 2 then sbs := t.btn; end if;                            -- heads up: the button posts the small blind
  bbs := coalesce((select x from unnest(part) x where x > sbs order by x limit 1), part[1]);
  t.cur := 0; t.minr := 0; t.phase := 'pre';
  t := public._pk_apply(t, sbs, 'raise:' || least(t.sb, (t.seats->sbs->>'st')::numeric));
  t := public._pk_apply(t, bbs, 'raise:' || least(bb, (t.seats->bbs->>'st')::numeric));
  t.cur := bb; t.minr := bb;
  for j in 0 .. 5 loop t.seats := jsonb_set(t.seats, array[j::text], (t.seats->j) || '{"ac":false,"lm":null}'); end loop;
  t.seats := jsonb_set(t.seats, array[sbs::text, 'lm'], '"SB"'); t.seats := jsonb_set(t.seats, array[bbs::text, 'lm'], '"BB"');
  t.turn := bbs;
  return public._pk_next(t);
end $$;

-- move the table forward by however much time has passed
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
        elsif coalesce((s->>'lv')::boolean, false) then s := public._pk_bot(j, bb);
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

-- what a player sees: other players' cards stay hidden unless they're shown at the end
create or replace function public._pk_view(tid bigint, u uuid) returns jsonb language plpgsql as $$
declare t public.pk_tables; me int; secs numeric;
begin
  select * into t from public.pk_tables where id = tid;
  if not found then return jsonb_build_object('table', null, 'cash', (select cash from public.profiles where id = u)); end if;
  select seat into me from public.pk_players where user_id = u;
  secs := case when t.phase in ('pre', 'flop', 'turn', 'river') then 25 - extract(epoch from now() - t.phase_at)
               when t.phase = 'done' then (case when t.shown then 8 else 5 end) - extract(epoch from now() - t.phase_at) end;
  return jsonb_build_object('table', t.id, 'host', (select nickname from public.profiles where id = t.host), 'sb', t.sb, 'bb', t.sb * 2,
    'phase', t.phase, 'hand', t.hand, 'turn', t.turn, 'btn', t.btn, 'cur', t.cur, 'minr', t.minr, 'board', to_jsonb(t.board), 'shown', t.shown,
    'secs', greatest(0, round(coalesce(secs, 0))), 'pot', (select coalesce(sum((e->>'p')::numeric), 0) from jsonb_array_elements(t.seats) e),
    'seats', (select jsonb_agg(jsonb_build_object('nick', x->'nick', 'bot', x->'bot', 'st', x->'st', 'b', x->'b', 'p', x->'p', 'in', x->'in', 'f', x->'f', 'a', x->'a',
        'lm', x->'lm', 'w', x->'w', 'r', x->'r', 'hn', case when t.shown and not (x->>'f')::boolean then x->'hn' end,
        'me', (x->>'u') = u::text or (x->>'join') = u::text, 'join', x ? 'join', 'lv', coalesce((x->>'lv')::boolean, false),
        'c', case when (x->>'u') = u::text or (t.shown and (x->>'in')::boolean and not (x->>'f')::boolean) then x->'c'
                  when (x->>'in')::boolean and not (x->>'f')::boolean then '[-1,-1]'::jsonb else '[]'::jsonb end) order by o)
      from jsonb_array_elements(t.seats) with ordinality a(x, o)),
    'me', me, 'cash', (select cash from public.profiles where id = u),
    'best', case when me is not null and jsonb_array_length(t.seats->me->'c') = 2 and array_length(t.board, 1) >= 3
      then public._pk_name(public._pk_rank(public._pk_cards(t.seats->me) || t.board)) end);
end $$;

create or replace function public.pk_state() returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._me(); tid bigint;
begin
  select table_id into tid from public.pk_players where user_id = u;
  if tid is null then return jsonb_build_object('table', null, 'cash', (select cash from public.profiles where id = u)); end if;
  perform public._pk_tick(tid);
  return public._pk_view(tid, u);
end $$;

-- give chips back to the humans at old, forgotten tables, then remove them
create or replace function public._pk_clean() returns void language plpgsql as $$
declare t record; e jsonb;
begin
  for t in select * from public.pk_tables where updated < now() - interval '2 hours' for update loop
    for e in select * from jsonb_array_elements(t.seats) loop
      if e->>'u' is not null and not (e->>'bot')::boolean then update public.profiles set cash = cash + (e->>'st')::numeric where id = (e->>'u')::uuid; end if;
      if e ? 'join' then update public.profiles set cash = cash + (e->>'jbuy')::numeric where id = (e->>'join')::uuid; end if;
    end loop;
    delete from public.pk_tables where id = t.id;
  end loop;
end $$;

-- sit at your own table: blinds are sb / 2×sb, buy-in is 100 big blinds (or all your cash if that's less, at least 20 big blinds)
create or replace function public.pk_open(sb numeric default 5) returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._play(); tid bigint; buy numeric; bb numeric;
begin
  perform public._pk_clean();
  select table_id into tid from public.pk_players where user_id = u;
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

-- out of chips at the table: buy in again from your wallet
create or replace function public.pk_rebuy() returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._play(); p record; t public.pk_tables; s jsonb; buy numeric; bb numeric;
begin
  select * into p from public.pk_players where user_id = u;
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

-- leave: your chips go back to your wallet (a hand you're in is folded)
create or replace function public.pk_leave() returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._me(); p record; t public.pk_tables; s jsonb;
begin
  select * into p from public.pk_players where user_id = u;
  if not found then return jsonb_build_object('table', null, 'cash', (select cash from public.profiles where id = u)); end if;
  select * into t from public.pk_tables where id = p.table_id for update;
  delete from public.pk_players where user_id = u;
  s := t.seats->p.seat;
  if s ? 'join' and s->>'join' = u::text then
    update public.profiles set cash = cash + (s->>'jbuy')::numeric where id = u;
    s := s - 'join' - 'jnick' - 'jbuy';
  else
    update public.profiles set cash = cash + (s->>'st')::numeric where id = u;
    if t.phase in ('pre', 'flop', 'turn', 'river') and (s->>'in')::boolean then s := s || '{"st":0,"lv":true,"f":true,"lm":"Fold"}';
    else s := public._pk_bot(p.seat, t.sb * 2); end if;
  end if;
  update public.pk_tables set seats = jsonb_set(seats, array[p.seat::text], s), updated = now() where id = t.id;
  if not exists (select 1 from public.pk_tables x, jsonb_array_elements(x.seats) e where x.id = t.id and ((not (e->>'bot')::boolean and not coalesce((e->>'lv')::boolean, false)) or e ? 'join')) then
    delete from public.pk_tables where id = t.id;
  elsif t.phase in ('pre', 'flop', 'turn', 'river') and t.turn = p.seat then perform public._pk_tick(t.id);
  end if;
  return jsonb_build_object('table', null, 'cash', (select cash from public.profiles where id = u));
end $$;

-- join a friend's table: take a computer player's seat when the next hand starts
create or replace function public.pk_join(nick text) returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._play(); f uuid; tid bigint; t public.pk_tables; i int; k int := null; buy numeric; bb numeric;
begin
  select id into f from public.profiles where lower(nickname) = lower(nick);
  if f is null or not exists (select 1 from public.friendships where status = 'accepted' and ((a = u and b = f) or (a = f and b = u))) then raise exception 'You can only join a friend''s table'; end if;
  select table_id into tid from public.pk_players where user_id = f;
  if tid is null then raise exception '% isn''t at a poker table right now', nick; end if;
  if exists (select 1 from public.pk_players where user_id = u and table_id = tid) then return public.pk_state(); end if;
  perform public.pk_leave();
  select * into t from public.pk_tables where id = tid for update;
  bb := t.sb * 2;
  select least(cash, bb * 100) into buy from public.profiles where id = u;
  if buy < bb * 20 then raise exception 'You need at least % to sit at this table', to_char(bb * 20, 'FM$999,999,990'); end if;
  for i in 0 .. 5 loop if (t.seats->i->>'bot')::boolean and not (t.seats->i ? 'join') then k := i; exit; end if; end loop;
  if k is null then raise exception 'That table is full'; end if;
  update public.profiles set cash = cash - buy where id = u;
  if t.phase in ('wait', 'done') and not (t.seats->k->>'in')::boolean then
    t.seats := jsonb_set(t.seats, array[k::text], jsonb_build_object('u', u, 'nick', (select nickname from public.profiles where id = u), 'bot', false, 'st', buy, 'b', 0, 'p', 0, 'c', '[]'::jsonb, 'in', false, 'f', false, 'a', false, 'ac', false));
  else t.seats := jsonb_set(t.seats, array[k::text], (t.seats->k) || jsonb_build_object('join', u, 'jnick', (select nickname from public.profiles where id = u), 'jbuy', buy)); end if;
  update public.pk_tables set seats = t.seats, updated = now() where id = tid;
  insert into public.pk_players values (u, tid, k);
  return public.pk_state();
end $$;

-- your move: fold, check, call, or raise (amount = your total bet this street)
create or replace function public.pk_act(act text, amount numeric default 0) returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._play(); p record; t public.pk_tables;
begin
  select * into p from public.pk_players where user_id = u;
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

create or replace function public.pk_friends() returns jsonb language sql security definer set search_path = public, extensions as $$
  select coalesce(jsonb_agg(jsonb_build_object('nick', pr.nickname, 'sb', t.sb, 'open', (select count(*) from jsonb_array_elements(t.seats) e where (e->>'bot')::boolean and not e ? 'join'))), '[]')
  from public.friendships f join public.profiles pr on pr.id = case when f.a = public._me() then f.b else f.a end
  join public.pk_players pp on pp.user_id = pr.id join public.pk_tables t on t.id = pp.table_id
  where f.status = 'accepted' and public._me() in (f.a, f.b)
    and not exists (select 1 from public.pk_players m where m.user_id = public._me() and m.table_id = t.id) $$;

revoke all on function public._pk_r(int), public._pk_str(int[]), public._pk_rank(int[]), public._pk_name(int), public._pk_bot(int, numeric), public._pk_cards(jsonb),
  public._pk_apply(public.pk_tables, int, text), public._pk_show(public.pk_tables), public._pk_take(public.pk_tables, int), public._pk_next(public.pk_tables),
  public._pk_bmove(public.pk_tables, int), public._pk_deal(public.pk_tables), public._pk_tick(bigint), public._pk_view(bigint, uuid), public._pk_clean() from public, anon, authenticated;
grant execute on function public.pk_state(), public.pk_open(numeric), public.pk_rebuy(), public.pk_leave(), public.pk_join(text), public.pk_act(text, numeric), public.pk_friends() to authenticated;
notify pgrst, 'reload schema';
