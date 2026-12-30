-- v8.8: while you wait for a seat at a friend's card table, the computer player still in it is not yours to play or pay for.
-- Its 'u' is null, and null <> you is null, not true, so the old checks let you through. 'is distinct from' stops it.
-- The five functions below are otherwise unchanged.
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
  if t.phase <> 'bet' or (s->>'bot')::boolean or s->>'u' is distinct from u::text then raise exception 'Wait for the next round'; end if;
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
  if t.phase <> 'play' or t.turn < 0 or i <> p.seat or t.seats->i->>'u' is distinct from u::text then raise exception 'It isn''t your turn'; end if;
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

create or replace function public.pk_rebuy() returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._play(); p record; t public.pk_tables; s jsonb; buy numeric; bb numeric;
begin
  update public.pk_players set active = now() where user_id = u returning * into p;
  if not found then raise exception 'Sit at a table first'; end if;
  select * into t from public.pk_tables where id = p.table_id for update;
  s := t.seats->p.seat; bb := t.sb * 2;
  if s->>'u' is distinct from u::text then raise exception 'Wait for your seat'; end if;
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
  if t.phase not in ('pre', 'flop', 'turn', 'river') or t.turn <> p.seat or t.seats->p.seat->>'u' is distinct from u::text then raise exception 'It isn''t your turn'; end if;
  if act not in ('fold', 'check', 'call', 'raise') then raise exception 'Unknown move'; end if;
  t := public._pk_apply(t, p.seat, case when act = 'raise' then 'raise:' || amount else act end);
  t := public._pk_next(t);
  update public.pk_tables set phase = t.phase, phase_at = t.phase_at, deck = t.deck, board = t.board, turn = t.turn, cur = t.cur, minr = t.minr,
    seats = t.seats, shown = t.shown, updated = now() where id = t.id;
  return public.pk_state();
end $$;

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
    'best', case when t.seats->me->>'u' = u::text and jsonb_array_length(t.seats->me->'c') = 2 and array_length(t.board, 1) >= 3
      then public._pk_name(public._pk_rank(public._pk_cards(t.seats->me) || t.board)) end);
end $$;

------------------------------------------------------------------
-- Error log (v8.8, JZ). Errors the game hits on players' devices, for the owner only.
-- No player, device id, email, IP or money is stored: just the error, where in the code it happened, the screen and the kind of device.
-- The same error adds to one row's count. A game sends each error once per time it's opened.
------------------------------------------------------------------
create table if not exists public.error_log (
  id bigint generated always as identity primary key, sig text not null unique,
  ver text not null, kind text not null, msg text not null, src text not null, scr text not null,
  devs jsonb not null default '{}', n int not null default 1,
  first_at timestamptz not null default now(), last_at timestamptz not null default now());
alter table public.error_log enable row level security;
revoke all on public.error_log from public, anon, authenticated;
-- Takes out anything that could be private. The game does this too, but anyone can call log_error, so the server doesn't trust it.
create or replace function public._err_clean(t text, lim int) returns text language sql immutable as $$
  select left(regexp_replace(regexp_replace(regexp_replace(regexp_replace(regexp_replace(regexp_replace(left(coalesce(t, ''), 2000),
    '[[:cntrl:]]+', ' ', 'g'),
    '(https?|wss?|blob|file)://[^[:space:]]+', '[link]', 'gi'),
    '[^[:space:]@"''<>(),:;]+@[^[:space:]@"''<>(),:;]+', '[email]', 'g'),
    '[A-Za-z0-9_-]{8}-[A-Za-z0-9_-]{4}-[A-Za-z0-9_-]{4}-[A-Za-z0-9_-]{4}-[A-Za-z0-9_-]{12}|[A-Za-z0-9_.-]{40,}', '[id]', 'g'),
    '(: *|, *)"[^"]*"', '\1"[value]"', 'g'),
    '(?<![[0-9])[0-9]{4,}([.][0-9]+)?', '#', 'g'), lim) $$;
-- Called by any open game, signed in or not. It never fails and never says anything back.
create or replace function public.log_error(ver text, kind text, msg text, src text default '', scr text default '', dev text default '') returns void
language plpgsql security definer set search_path = public, extensions as $$
declare v text; k text; m text; w text; c text; d text; g text;
begin
  v := case when ver ~ '^v[0-9]{1,3}([.][0-9]{1,3}){0,3}$' then ver else '?' end;
  k := case when kind in ('page', 'promise', 'server') then kind else 'page' end;
  m := btrim(public._err_clean(msg, 300)); if m = '' then return; end if;
  -- where: up to 4 steps of function:line:column, nothing else
  w := case when src ~ '^[A-Za-z0-9_$.]{0,40}:[0-9]{1,6}:[0-9]{1,6}( < [A-Za-z0-9_$.]{0,40}:[0-9]{1,6}:[0-9]{1,6}){0,3}$' then src else '' end;
  c := case when scr ~ '^[a-z]{1,12}$' then scr else '' end;
  d := case when dev ~ '^(Android|iPhone|Windows|Mac|Linux|Other) (Chrome|Safari|Firefox|Edge|Samsung|Other)$' then dev else 'Other Other' end;
  g := md5(concat_ws('|', v, k, m, w));
  update public.error_log e set n = e.n + 1, last_at = now(), scr = c, devs = e.devs || jsonb_build_object(d, coalesce((e.devs->>d)::int, 0) + 1)
    where e.sig = g and e.n < 1000000;
  if found then return; end if;
  -- anyone could send made-up errors, so new rows are limited: 60 an hour, 300 in all (the oldest go first)
  if (select count(*) from public.error_log e where e.first_at > now() - interval '1 hour') >= 60 then return; end if;
  delete from public.error_log e where e.last_at < now() - interval '60 days' or e.id in (select x.id from public.error_log x order by x.last_at desc offset 299);
  insert into public.error_log(sig, ver, kind, msg, src, scr, devs) values (g, v, k, m, w, c, jsonb_build_object(d, 1)) on conflict (sig) do nothing;
exception when others then return;
end $$;
-- Owner only, not administrators.
create or replace function public.admin_errors() returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
begin
  perform public._owner();
  return coalesce((select jsonb_agg(to_jsonb(e) - 'sig' order by e.last_at desc) from (select * from public.error_log order by last_at desc limit 50) e), '[]');
end $$;
-- Clear one error, or all of them (no id).
create or replace function public.admin_errors_clear(eid bigint default null) returns void
language plpgsql security definer set search_path = public, extensions as $$
begin
  perform public._owner();
  delete from public.error_log where eid is null or id = eid;
end $$;
revoke all on function public._err_clean(text, int), public.log_error(text, text, text, text, text, text), public.admin_errors(), public.admin_errors_clear(bigint) from public, anon, authenticated;
grant execute on function public.log_error(text, text, text, text, text, text) to anon, authenticated;
grant execute on function public.admin_errors(), public.admin_errors_clear(bigint) to authenticated;
notify pgrst, 'reload schema';
