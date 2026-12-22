-- Crypto Rush V3.0 database setup
-- Paste this whole file into Supabase > SQL Editor > New query, then press Run.
-- Safe to run again: it replaces functions and keeps player data.
-- Play money only. Nothing here touches real money.

create extension if not exists http with schema extensions;
create extension if not exists citext with schema extensions;

-- Markets the server knows how to price
create table if not exists public.markets (
  sym  text primary key,
  kind text not null check (kind in ('crypto','stock'))
);
insert into public.markets(sym, kind) values
 ('BTC','crypto'),('ETH','crypto'),('SOL','crypto'),('XRP','crypto'),('DOGE','crypto'),('ADA','crypto'),
 ('AVAX','crypto'),('LINK','crypto'),('LTC','crypto'),('DOT','crypto'),('SHIB','crypto'),('SUI','crypto'),
 ('XOM','stock'),('CVX','stock'),('GLD','stock'),('NVDA','stock'),('AMD','stock'),('MSFT','stock'),('GME','stock'),
 ('INTC','stock'),('AAPL','stock'),('TSLA','stock'),('AMZN','stock'),('GOOGL','stock'),('META','stock'),('NFLX','stock'),
 ('KO','stock'),('MCD','stock'),('PEP','stock'),('JPM','stock'),('ORCL','stock'),('LLY','stock'),('PLTR','stock'),
 ('COIN','stock'),('MSTR','stock'),('HOOD','stock'),('SPY','stock'),('QQQ','stock')
on conflict (sym) do nothing;

-- Players. Nicknames are unique, ignoring capital letters.
create table if not exists public.profiles (
  id         uuid primary key references auth.users on delete cascade,
  nickname   extensions.citext not null unique
             check (nickname::text ~ '^[A-Za-z0-9_]{3,16}$'),
  cash       numeric not null default 10000 check (cash >= 0),
  bonus_day  date,
  imported   boolean not null default false,
  created_at timestamptz not null default now()
);

create table if not exists public.holdings (
  user_id uuid not null references public.profiles on delete cascade,
  sym     text not null references public.markets,
  q       numeric not null check (q >= 0),
  cost    numeric not null default 0,
  primary key (user_id, sym)
);

create table if not exists public.trades (
  id      bigserial primary key,
  user_id uuid not null references public.profiles on delete cascade,
  sym     text not null references public.markets,
  side    text not null check (side in ('buy','sell')),
  q       numeric not null,
  price   numeric not null,
  usd     numeric not null,
  at      timestamptz not null default now()
);
create index if not exists trades_user on public.trades(user_id, at desc);

-- 15 minute Up/Down markets
create table if not exists public.bets (
  id          bigserial primary key,
  user_id     uuid not null references public.profiles on delete cascade,
  sym         text not null references public.markets,
  dir         text not null check (dir in ('hi','lo')),
  stake       numeric not null check (stake > 0),
  cents       int not null,
  shares      numeric not null,
  target      numeric not null,
  entry       numeric,
  round_end   timestamptz not null,
  status      text not null default 'open' check (status in ('open','win','lose','push','cashout')),
  pay         numeric,
  end_price   numeric,
  placed_at   timestamptz not null default now(),
  closed_at   timestamptz
);
alter table public.bets add column if not exists entry numeric;
alter table public.profiles add column if not exists hidden boolean not null default false;
alter table public.profiles add column if not exists is_admin boolean not null default false;
alter table public.profiles add column if not exists last_seen timestamptz;
create index if not exists bets_user on public.bets(user_id, status, round_end);

-- Price caches filled by the server (never by players)
-- Sports and weather positions (see the bottom of this file)
create table if not exists public.ebets (
  id         bigserial primary key,
  user_id    uuid not null references public.profiles on delete cascade,
  kind       text not null check (kind in ('nfl','nba','wx')),
  mkt        text not null,          -- ESPN game id, or CITY:YYYY-MM-DD for weather
  mdate      text not null,          -- YYYYMMDD of the game (ESPN), or the weather day
  side       text not null,          -- team abbreviation, or yes / no
  label      text not null,
  stake      numeric not null check (stake > 0),
  cents      int not null,
  shares     numeric not null,
  status     text not null default 'open' check (status in ('open','win','lose','push','cashout')),
  pay        numeric,
  placed_at  timestamptz not null default now(),
  closed_at  timestamptz
);
alter table public.ebets add column if not exists line numeric;
create index if not exists ebets_user on public.ebets(user_id, status);
alter table public.ebets enable row level security;
drop policy if exists "read own ebets" on public.ebets;
create policy "read own ebets" on public.ebets for select using (auth.uid() = user_id);

create table if not exists public.feed_cache (k text primary key, data jsonb not null, at timestamptz not null);
create table if not exists public.wx_lines (city text not null, day date not null, line int not null, primary key (city, day));
alter table public.feed_cache enable row level security;
alter table public.wx_lines enable row level security;

create table if not exists public.price_cache (sym text primary key, price numeric not null, at timestamptz not null);
create table if not exists public.bars_cache  (sym text primary key, data jsonb not null, at timestamptz not null);
create table if not exists public.bars15 (
  sym text not null, t timestamptz not null, o numeric not null, c numeric not null, final boolean not null,
  primary key (sym, t)
);
-- Opening and closing prices for 1 hour and daily rounds
create table if not exists public.barsn (
  sym text not null, t timestamptz not null, secs int not null, o numeric not null, c numeric not null, final boolean not null,
  primary key (sym, t, secs)
);
alter table public.bets add column if not exists secs int not null default 900;

-- Row level security: players can read their own rows. All writes go through the functions below.
alter table public.markets     enable row level security;
alter table public.profiles    enable row level security;
alter table public.holdings    enable row level security;
alter table public.trades      enable row level security;
alter table public.bets        enable row level security;
alter table public.price_cache enable row level security;
alter table public.bars_cache  enable row level security;
alter table public.bars15      enable row level security;
alter table public.barsn       enable row level security;

drop policy if exists "read markets" on public.markets;
create policy "read markets" on public.markets for select using (true);
drop policy if exists "read own profile" on public.profiles;
create policy "read own profile" on public.profiles for select using (auth.uid() = id);
drop policy if exists "read own holdings" on public.holdings;
create policy "read own holdings" on public.holdings for select using (auth.uid() = user_id);
drop policy if exists "read own trades" on public.trades;
create policy "read own trades" on public.trades for select using (auth.uid() = user_id);
drop policy if exists "read own bets" on public.bets;
create policy "read own bets" on public.bets for select using (auth.uid() = user_id);

------------------------------------------------------------------
-- Price helpers (server side, so nobody can fake a price)
------------------------------------------------------------------
create or replace function public._get(url text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare r extensions.http_response;
begin
  perform extensions.http_set_curlopt('CURLOPT_TIMEOUT_MS', '6000');
  select * into r from extensions.http((
    'GET', url, array[extensions.http_header('User-Agent','CryptoRush/3.0')], null, null
  )::extensions.http_request);
  if r.status <> 200 then raise exception 'Price service is busy (%). Try again.', r.status; end if;
  return r.content::jsonb;
end $$;

create or replace function public._kind(s text) returns text
language sql stable security definer set search_path = public, extensions as $$
  select kind from public.markets where sym = s $$;

create or replace function public._kraken_rows(j jsonb) returns jsonb
language sql immutable as $$
  select value from jsonb_each(coalesce(j->'result','{}'::jsonb)) where key <> 'last' limit 1 $$;

-- Live price, cached 5 seconds
create or replace function public._price(s text) returns numeric
language plpgsql security definer set search_path = public, extensions as $$
declare p numeric; k text := public._kind(s); j jsonb;
begin
  if k is null then raise exception 'Unknown market %', s; end if;
  select price into p from public.price_cache where sym = s and at > now() - interval '5 seconds';
  if p is not null then return p; end if;
  if k = 'crypto' then
    j := public._get('https://api.exchange.coinbase.com/products/' || s || '-USD/ticker');
    p := (j->>'price')::numeric;
  else
    j := public._get('https://api.kraken.com/0/public/Ticker?asset_class=tokenized_asset&pair=' || s || 'xUSD');
    p := (public._kraken_rows(j)->'c'->>0)::numeric;
  end if;
  if p is null or p <= 0 then raise exception 'No live price for % right now', s; end if;
  insert into public.price_cache values (s, p, now())
    on conflict (sym) do update set price = excluded.price, at = excluded.at;
  return p;
end $$;

-- Last hour of 1 minute bars as [[epoch, open, close], ...] oldest first, cached 20 seconds
create or replace function public._bars(s text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare d jsonb; j jsonb; k text := public._kind(s);
begin
  select data into d from public.bars_cache where sym = s and at > now() - interval '20 seconds';
  if d is not null then return d; end if;
  if k = 'crypto' then
    j := public._get('https://api.exchange.coinbase.com/products/' || s || '-USD/candles?granularity=60');
    select coalesce(jsonb_agg(jsonb_build_array((e->>0)::bigint, (e->>3)::numeric, (e->>4)::numeric) order by (e->>0)::bigint), '[]')
      into d from jsonb_array_elements(j) e where (e->>0)::bigint > extract(epoch from now()) - 3600;
  else
    j := public._get('https://api.kraken.com/0/public/OHLC?asset_class=tokenized_asset&interval=1&pair=' || s || 'xUSD');
    select coalesce(jsonb_agg(jsonb_build_array((e->>0)::bigint, (e->>1)::numeric, (e->>4)::numeric) order by (e->>0)::bigint), '[]')
      into d from jsonb_array_elements(public._kraken_rows(j)) e where (e->>0)::bigint > extract(epoch from now()) - 3600;
  end if;
  insert into public.bars_cache values (s, d, now())
    on conflict (sym) do update set data = excluded.data, at = excluded.at;
  return d;
end $$;

-- One 15 minute bar starting at t (rounds line up with these bars)
create or replace function public._bar15(s text, t timestamptz, out o numeric, out c numeric, out fin boolean)
language plpgsql security definer set search_path = public, extensions as $$
declare j jsonb; e jsonb; k text := public._kind(s); ep bigint := extract(epoch from t)::bigint;
begin
  select b.o, b.c, b.final into o, c, fin from public.bars15 b where b.sym = s and b.t = _bar15.t;
  if fin then return; end if;
  if k = 'crypto' then
    j := public._get('https://api.exchange.coinbase.com/products/' || s || '-USD/candles?granularity=900&start='
         || to_char(t at time zone 'utc','YYYY-MM-DD"T"HH24:MI:SS"Z"') || '&end='
         || to_char((t + interval '15 minutes') at time zone 'utc','YYYY-MM-DD"T"HH24:MI:SS"Z"'));
    select x into e from jsonb_array_elements(j) x where (x->>0)::bigint = ep;
    if e is not null then o := (e->>3)::numeric; c := (e->>4)::numeric; end if;
  else
    j := public._get('https://api.kraken.com/0/public/OHLC?asset_class=tokenized_asset&interval=15&pair=' || s || 'xUSD&since=' || (ep - 1));
    select x into e from jsonb_array_elements(public._kraken_rows(j)) x where (x->>0)::bigint = ep;
    if e is not null then o := (e->>1)::numeric; c := (e->>4)::numeric; end if;
  end if;
  if o is null then fin := false; return; end if;
  fin := now() >= t + interval '16 minutes';
  insert into public.bars15 values (s, t, o, c, fin)
    on conflict on constraint bars15_pkey do update set o = excluded.o, c = excluded.c, final = excluded.final;
end $$;

-- Any round length: 900 = 15 min, 3600 = 1 hour, 86400 = 1 day (days start at midnight UTC)
create or replace function public._barn(s text, t timestamptz, secs int, out o numeric, out c numeric, out fin boolean)
language plpgsql security definer set search_path = public, extensions as $$
declare j jsonb; e jsonb; k text := public._kind(s); ep bigint := extract(epoch from t)::bigint;
begin
  if secs = 900 then select * into o, c, fin from public._bar15(s, t); return; end if;
  if secs not in (3600, 86400) then raise exception 'Unknown round length'; end if;
  select b.o, b.c, b.final into o, c, fin from public.barsn b where b.sym = s and b.t = _barn.t and b.secs = _barn.secs;
  if fin then return; end if;
  if k = 'crypto' then
    j := public._get('https://api.exchange.coinbase.com/products/' || s || '-USD/candles?granularity=' || secs || '&start='
         || to_char(t at time zone 'utc','YYYY-MM-DD"T"HH24:MI:SS"Z"') || '&end='
         || to_char((t + make_interval(secs => secs)) at time zone 'utc','YYYY-MM-DD"T"HH24:MI:SS"Z"'));
    select x into e from jsonb_array_elements(j) x where (x->>0)::bigint = ep;
    if e is not null then o := (e->>3)::numeric; c := (e->>4)::numeric; end if;
  else
    j := public._get('https://api.kraken.com/0/public/OHLC?asset_class=tokenized_asset&interval=' || (secs / 60) || '&pair=' || s || 'xUSD&since=' || (ep - 1));
    select x into e from jsonb_array_elements(public._kraken_rows(j)) x where (x->>0)::bigint = ep;
    if e is not null then o := (e->>1)::numeric; c := (e->>4)::numeric; end if;
  end if;
  if o is null then fin := false; return; end if;
  fin := now() >= t + make_interval(secs => secs + 60);
  insert into public.barsn values (s, t, secs, o, c, fin)
    on conflict on constraint barsn_pkey do update set o = excluded.o, c = excluded.c, final = excluded.final;
end $$;
create or replace function public._rstart(ts timestamptz, secs int) returns timestamptz
language sql immutable as $$ select to_timestamp(floor(extract(epoch from ts) / secs) * secs) $$;
create or replace function public._targetn(s text, rs timestamptz, secs int) returns numeric
language plpgsql security definer set search_path = public, extensions as $$
declare b record;
begin
  select * into b from public._barn(s, rs, secs);
  if b.o is not null then return b.o; end if;
  if now() - rs < interval '3 minutes' then return public._price(s); end if;
  raise exception 'No opening price for this % round yet', s;
end $$;

create or replace function public._round_start(ts timestamptz) returns timestamptz
language sql immutable as $$ select to_timestamp(floor(extract(epoch from ts) / 900) * 900) $$;

-- Price to beat: the price when the round opened
create or replace function public._target(s text, rs timestamptz) returns numeric
language plpgsql security definer set search_path = public, extensions as $$
declare b record;
begin
  select * into b from public._bar15(s, rs);
  if b.o is not null then return b.o; end if;
  if now() - rs < interval '3 minutes' then return public._price(s); end if;
  raise exception 'No opening price for this % round yet', s;
end $$;

-- Typical size of a 1 minute move over the last 30 minutes
create or replace function public._vol(s text) returns numeric
language plpgsql security definer set search_path = public, extensions as $$
declare d jsonb := public._bars(s); n int := 0; acc float8 := 0; prev float8; cur float8; e jsonb;
begin
  for e in select x from jsonb_array_elements(d) x where (x->>0)::bigint > extract(epoch from now()) - 1800 loop
    cur := (e->>2)::float8;
    if prev is not null and prev > 0 and cur > 0 then acc := acc + ln(cur / prev) ^ 2; n := n + 1; end if;
    prev := cur;
  end loop;
  if n > 4 then return greatest(1e-5, sqrt(acc / n)); end if;
  return 0.0008;
end $$;

create or replace function public._ncdf(z float8) returns float8
language plpgsql immutable as $$
declare t float8 := 1 / (1 + 0.2316419 * abs(z)); d float8 := 0.3989423 * exp(-z * z / 2); q float8;
begin
  q := d * t * (0.3193815 + t * (-0.3565638 + t * (1.781478 + t * (-1.821256 + t * 1.330274))));
  return case when z > 0 then 1 - q else q end;
end $$;

-- Chance the price finishes above the target
create or replace function public._chance_up(s text, tgt numeric, round_end timestamptz, cur numeric) returns float8
language plpgsql security definer set search_path = public, extensions as $$
declare mins float8 := extract(epoch from round_end - now()) / 60;
begin
  if mins <= 0 then return case when cur > tgt then 1 when cur < tgt then 0 else 0.5 end; end if;
  return public._ncdf(ln(cur::float8 / tgt::float8) / (public._vol(s) * sqrt(mins)));
end $$;

create or replace function public._me() returns uuid
language plpgsql stable security definer set search_path = public, extensions as $$
declare u uuid := auth.uid();
begin
  if u is null then raise exception 'Please sign in first'; end if;
  if not exists (select 1 from public.profiles where id = u) then raise exception 'Pick a nickname first'; end if;
  return u;
end $$;

------------------------------------------------------------------
-- Player actions
------------------------------------------------------------------
-- Owner emails: fill this privately in the SQL Editor, never in this file.
create table if not exists public.owner_emails (email text primary key);
alter table public.owner_emails enable row level security;

create or replace function public.nickname_free(nick text) returns boolean
language sql stable security definer set search_path = public, extensions as $$
  select nick ~ '^[A-Za-z0-9_]{3,16}$' and not exists (select 1 from public.profiles where nickname = nick::extensions.citext) $$;

create or replace function public.claim_nickname(nick text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := auth.uid();
begin
  if u is null then raise exception 'Please sign in first'; end if;
  if exists (select 1 from public.profiles where id = u) then raise exception 'You already have a nickname'; end if;
  if nick !~ '^[A-Za-z0-9_]{3,16}$' then raise exception 'Use 3 to 16 letters, numbers or _'; end if;
  begin
    insert into public.profiles(id, nickname) values (u, nick);
    -- the owner's email (kept privately in owner_emails) gets the admin panel and stays off leaderboards
    update public.profiles set is_admin = true, hidden = true where id = u and exists (
      select 1 from public.owner_emails o join auth.users a on lower(a.email) = lower(o.email) where a.id = u);
  exception when unique_violation then
    raise exception 'That nickname is taken';
  end;
  return public.my_state();
end $$;

-- Bring a guest wallet over once. Capped at $100,000 so edited wallets can't top the board.
create or replace function public.import_wallet(cash numeric, hold jsonb) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._me(); total numeric := greatest(coalesce(cash,0),0); h record; p numeric;
begin
  if (select imported from public.profiles where id = u) then raise exception 'Wallet already brought over'; end if;
  if exists (select 1 from public.trades where user_id = u) or exists (select 1 from public.bets where user_id = u) then
    raise exception 'This account already has trades';
  end if;
  for h in select key as s, (value->>'q')::numeric as q, coalesce((value->>'cost')::numeric,0) as cost
           from jsonb_each(coalesce(hold,'{}'::jsonb)) loop
    if public._kind(h.s) is null or h.q is null or h.q <= 0 then continue; end if;
    p := public._price(h.s);
    total := total + h.q * p;
  end loop;
  if total > 100000 then raise exception 'That wallet is over $100,000, so you start fresh with $10,000'; end if;
  update public.profiles set cash = greatest(coalesce(import_wallet.cash,0),0), imported = true where id = u;
  insert into public.holdings(user_id, sym, q, cost)
    select u, key, (value->>'q')::numeric, coalesce((value->>'cost')::numeric,0)
    from jsonb_each(coalesce(hold,'{}'::jsonb))
    where public._kind(key) is not null and (value->>'q')::numeric > 0;
  return public.my_state();
end $$;

create or replace function public.buy(s text, usd numeric) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._me(); p numeric; q numeric;
begin
  if usd is null or usd <= 0 then raise exception 'Enter an amount'; end if;
  perform 1 from public.profiles where id = u and cash >= usd - 0.000001 for update;
  if not found then raise exception 'Not enough cash'; end if;
  p := public._price(s); q := usd / p;
  update public.profiles set cash = greatest(cash - usd, 0) where id = u;
  insert into public.holdings(user_id, sym, q, cost) values (u, s, q, usd)
    on conflict (user_id, sym) do update set q = holdings.q + excluded.q, cost = holdings.cost + excluded.cost;
  insert into public.trades(user_id, sym, side, q, price, usd) values (u, s, 'buy', q, p, usd);
  return jsonb_build_object('q', q, 'price', p, 'usd', usd);
end $$;

-- Sell by dollar amount; selling (nearly) everything sells it all
create or replace function public.sell(s text, usd numeric) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._me(); h record; p numeric; q numeric; got numeric;
begin
  select * into h from public.holdings where user_id = u and sym = s for update;
  if not found or h.q <= 0 then raise exception 'You don''t own any %', s; end if;
  p := public._price(s);
  q := usd / p;
  if usd is null or usd <= 0 then raise exception 'Enter an amount'; end if;
  if usd >= h.q * p - 0.005 then q := h.q; end if;
  got := q * p;
  if q >= h.q then
    delete from public.holdings where user_id = u and sym = s;
  else
    update public.holdings set q = h.q - q, cost = h.cost - h.cost * (q / h.q) where user_id = u and sym = s;
  end if;
  update public.profiles set cash = cash + got where id = u;
  insert into public.trades(user_id, sym, side, q, price, usd) values (u, s, 'sell', q, p, got);
  return jsonb_build_object('q', q, 'price', p, 'usd', got);
end $$;

drop function if exists public.place_bet(text, text, numeric);
create or replace function public.place_bet(s text, dir text, stake numeric, secs int default 900) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._me(); rs timestamptz; re timestamptz;
        tgt numeric; cur numeric; p float8; up int; cc int; n numeric; new_id bigint;
begin
  if secs not in (900, 3600, 86400) then raise exception 'Pick 15 min, 1 hour or daily'; end if;
  rs := public._rstart(now(), secs);
  re := rs + make_interval(secs => secs);
  if dir not in ('hi','lo') then raise exception 'Pick Up or Down'; end if;
  if stake is null or stake <= 0 then raise exception 'Enter an amount'; end if;
  if re - now() < interval '10 seconds' then raise exception 'This round is closing. Try again in a few seconds.'; end if;
  perform 1 from public.profiles where id = u and cash >= stake - 0.000001 for update;
  if not found then raise exception 'Not enough cash'; end if;
  tgt := public._targetn(s, rs, secs); cur := public._price(s);
  p := public._chance_up(s, tgt, re, cur);
  up := greatest(1, least(99, round(p * 100)::int));
  cc := case when dir = 'hi' then up else greatest(1, least(99, 100 - up + 1)) end;
  n := stake / (cc / 100.0);
  update public.profiles set cash = greatest(cash - stake, 0) where id = u;
  insert into public.bets(user_id, sym, dir, stake, cents, shares, target, entry, round_end, secs)
    values (u, s, dir, stake, cc, n, tgt, cur, re, secs) returning bets.id into new_id;
  return jsonb_build_object('id', new_id, 'cents', cc, 'shares', n, 'target', tgt);
end $$;

-- Sell a 15 minute position before the round ends, at the bid (1 cent under the chance)
create or replace function public.cash_out(bet_id bigint) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._me(); b record; cur numeric; p float8; bid int; v numeric;
begin
  select * into b from public.bets where id = bet_id and user_id = u and status = 'open' for update;
  if not found then raise exception 'That position is already closed'; end if;
  if b.round_end <= now() then raise exception 'This round has ended'; end if;
  cur := public._price(b.sym);
  p := public._chance_up(b.sym, b.target, b.round_end, cur);
  if b.dir = 'lo' then p := 1 - p; end if;
  bid := greatest(0, least(99, round(p * 100)::int - 1));
  v := floor(b.shares * bid) / 100;
  update public.bets set status = 'cashout', pay = v, end_price = cur, closed_at = now() where id = b.id;
  update public.profiles set cash = cash + v where id = u;
  return jsonb_build_object('pay', v, 'price', cur);
end $$;

-- Pay out every finished round of mine. Winning shares pay $1 each.
create or replace function public.settle_my_bets() returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._me(); b record; bar record; res text; amt numeric; acc jsonb := '[]';
begin
  for b in select * from public.bets where user_id = u and status = 'open'
           and round_end <= now() - interval '20 seconds' order by round_end for update loop
    begin
      select * into bar from public._barn(b.sym, b.round_end - make_interval(secs => b.secs), b.secs);
      if bar.c is null then continue; end if;
      if not bar.fin and now() < b.round_end + interval '2 minutes' then continue; end if;
      res := case when bar.c = b.target then 'push'
                  when (b.dir = 'hi') = (bar.c > b.target) then 'win' else 'lose' end;
      amt := case res when 'win' then b.shares when 'push' then b.stake else 0 end;
      update public.bets set status = res, pay = amt, end_price = bar.c, closed_at = now() where id = b.id;
      update public.profiles set cash = cash + amt where id = u;
      acc := acc || jsonb_build_object('id', b.id, 'sym', b.sym, 'dir', b.dir, 'res', res, 'pay', amt, 'stake', b.stake);
    exception when others then
      continue; -- price service hiccup: try again next time
    end;
  end loop;
  return acc;
end $$;

create or replace function public.claim_bonus() returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._me(); d date := (now() at time zone 'utc')::date;
begin
  update public.profiles set cash = cash + 500, bonus_day = d where id = u and (bonus_day is null or bonus_day < d);
  if not found then raise exception 'Bonus already claimed today'; end if;
  return jsonb_build_object('cash', (select cash from public.profiles where id = u));
end $$;

create or replace function public.start_over() returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._me();
begin
  delete from public.holdings where user_id = u;
  delete from public.bets where user_id = u and status = 'open';
  delete from public.ebets where user_id = u and status = 'open';
  update public.profiles set cash = 10000 where id = u;
  return public.my_state();
end $$;

-- Everything the game needs for the signed in player
create or replace function public.my_state() returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := auth.uid(); pr record;
begin
  if u is null then return null; end if;
  update public.profiles set last_seen = now() where id = u returning * into pr;
  if not found then return jsonb_build_object('nickname', null); end if;
  return jsonb_build_object(
    'nickname', pr.nickname::text, 'cash', pr.cash, 'imported', pr.imported, 'is_admin', pr.is_admin, 'hidden', pr.hidden,
    'requests', (select count(*) from public.friendships f where f.b = u and f.status = 'pending'), 'created_at', pr.created_at,
    'bonus_ready', pr.bonus_day is null or pr.bonus_day < (now() at time zone 'utc')::date,
    'hold', coalesce((select jsonb_object_agg(sym, jsonb_build_object('q', q, 'cost', cost)) from public.holdings where user_id = u and q > 0), '{}'),
    'bets', coalesce((select jsonb_agg(to_jsonb(b) order by b.placed_at) from public.bets b where b.user_id = u and b.status = 'open'), '[]'),
    'log',  coalesce((select jsonb_agg(x order by x->>'closed_at' desc) from (select to_jsonb(b) x from public.bets b where b.user_id = u and b.status <> 'open' order by b.closed_at desc limit 100) t), '[]'),
    'hist', coalesce((select jsonb_agg(x order by x->>'at' desc) from (select to_jsonb(t) x from public.trades t where t.user_id = u order by t.at desc limit 200) z), '[]')
  );
end $$;

------------------------------------------------------------------
-- Leaderboards and profiles (anyone can view)
------------------------------------------------------------------
create or replace function public._refresh_held_prices() returns void
language plpgsql security definer set search_path = public, extensions as $$
declare s text;
begin
  for s in select distinct h.sym from public.holdings h
           left join public.price_cache c on c.sym = h.sym
           where c.at is null or c.at < now() - interval '2 minutes' limit 40 loop
    begin perform public._price(s); exception when others then null; end;
  end loop;
end $$;

drop function if exists public._values();
create or replace function public._values() returns table(id uuid, nickname text, value numeric, created_at timestamptz, hidden boolean)
language sql stable security definer set search_path = public, extensions as $$
  select p.id, p.nickname::text,
         p.cash
         + coalesce((select sum(h.q * c.price) from public.holdings h join public.price_cache c on c.sym = h.sym where h.user_id = p.id), 0)
         + coalesce((select sum(b.stake) from public.bets b where b.user_id = p.id and b.status = 'open'), 0)
         + coalesce((select sum(e.stake) from public.ebets e where e.user_id = p.id and e.status = 'open'), 0),
         p.created_at, p.hidden
  from public.profiles p $$;

-- board: 'value' (total value), 'week' (profit on trades and markets closed in the last 7 days), 'wins' (15 min win rate, 5+ markets)
create or replace function public.leaderboard(board text default 'value', lim int default 50) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare r jsonb;
begin
  perform public._refresh_held_prices();
  if board = 'wins' then
    select coalesce(jsonb_agg(x order by rk), '[]') into r from (
      select row_number() over (order by rate desc, n desc) rk, jsonb_build_object('rank', row_number() over (order by rate desc, n desc), 'nickname', nickname, 'score', rate, 'n', n) x
      from (select p.nickname::text nickname, count(*) n,
                   round(100.0 * count(*) filter (where b.status = 'win') / nullif(count(*) filter (where b.status in ('win','lose')),0), 1) rate
            from public.bets b join public.profiles p on p.id = b.user_id
            where b.status in ('win','lose') and not p.hidden group by p.nickname having count(*) >= 5) s
      order by rate desc, n desc limit lim) t;
  elsif board = 'week' then
    select coalesce(jsonb_agg(x order by rk), '[]') into r from (
      select row_number() over (order by g desc) rk, jsonb_build_object('rank', row_number() over (order by g desc), 'nickname', nickname, 'score', round(g, 2)) x
      from (select p.nickname::text nickname, sum(b.pay - b.stake) g
            from public.bets b join public.profiles p on p.id = b.user_id
            where b.status <> 'open' and b.closed_at > now() - interval '7 days' and not p.hidden group by p.nickname) s
      order by g desc limit lim) t;
  else
    select coalesce(jsonb_agg(x order by rk), '[]') into r from (
      select row_number() over (order by value desc) rk, jsonb_build_object('rank', row_number() over (order by value desc), 'nickname', nickname, 'score', round(value, 2)) x
      from public._values() where not hidden order by value desc limit lim) t;
  end if;
  return r;
end $$;

create or replace function public.profile(nick text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare v record; rk bigint; pid uuid;
begin
  select * into v from public._values() where nickname::extensions.citext = nick::extensions.citext;
  if not found then raise exception 'No player called %', nick; end if;
  pid := v.id;
  select case when v.hidden then null else count(*) + 1 end into rk from public._values() x where x.value > v.value and not x.hidden;
  return jsonb_build_object(
    'nickname', v.nickname, 'value', round(v.value, 2), 'friend', public._fstatus(pid), 'gain', round(v.value - 10000, 2), 'rank', rk,
    'players', (select count(*) from public.profiles where not hidden), 'hidden', v.hidden, 'since', v.created_at,
    'trades', (select count(*) from public.trades where user_id = pid),
    'won',  (select count(*) from public.bets where user_id = pid and status = 'win'),
    'lost', (select count(*) from public.bets where user_id = pid and status = 'lose'),
    'sold', (select count(*) from public.bets where user_id = pid and status = 'cashout'),
    'best', coalesce((select max(pay - stake) from public.bets where user_id = pid and status <> 'open'), 0),
    'slot_best', coalesce((select max(pay - bet) from public.spins where user_id = pid), 0),
    'spins', (select count(*) from public.spins where user_id = pid),
    'fav',  (select sym from (select sym from public.trades where user_id = pid union all select sym from public.bets where user_id = pid) s group by sym order by count(*) desc limit 1)
  );
end $$;

-- Who may call what
revoke all on function public._get(text), public._kind(text), public._price(text), public._bars(text),
  public._bar15(text, timestamptz), public._target(text, timestamptz), public._vol(text),
  public._chance_up(text, numeric, timestamptz, numeric), public._me(), public._refresh_held_prices(), public._values(),
  public._barn(text, timestamptz, int), public._targetn(text, timestamptz, int)
  from public, anon, authenticated;
grant execute on function public.nickname_free(text), public.leaderboard(text, int), public.profile(text) to anon, authenticated;
grant execute on function public.claim_nickname(text), public.import_wallet(numeric, jsonb), public.buy(text, numeric),
  public.sell(text, numeric), public.place_bet(text, text, numeric, int), public.cash_out(bigint), public.settle_my_bets(),
  public.claim_bonus(), public.start_over(), public.my_state() to authenticated;
revoke execute on function public.claim_nickname(text), public.import_wallet(numeric, jsonb), public.buy(text, numeric),
  public.sell(text, numeric), public.place_bet(text, text, numeric, int), public.cash_out(bigint), public.settle_my_bets(),
  public.claim_bonus(), public.start_over(), public.my_state() from anon, public;

------------------------------------------------------------------
-- Rush Slots: play money slot machine. The server spins, so nobody can pick results.
-- Symbols: 0=7  1=diamond  2=BTC  3=ETH  4=SOL  5=DOGE  6=$   (about 95% paid back over time)
------------------------------------------------------------------
create table if not exists public.spins (
  id      bigserial primary key,
  user_id uuid not null references public.profiles on delete cascade,
  bet     numeric not null,
  reels   int[] not null,
  pay     numeric not null,
  at      timestamptz not null default now()
);
create index if not exists spins_user on public.spins(user_id, at desc);
alter table public.spins enable row level security;
drop policy if exists "read own spins" on public.spins;
create policy "read own spins" on public.spins for select using (auth.uid() = user_id);

create or replace function public._reel() returns int
language plpgsql volatile as $$
declare r int := floor(random() * 32)::int;  -- weights 1,2,3,4,5,7,10
begin
  return case when r < 1 then 0 when r < 3 then 1 when r < 6 then 2 when r < 10 then 3
              when r < 15 then 4 when r < 22 then 5 else 6 end;
end $$;

create or replace function public.spin(bet numeric) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._me(); a int := public._reel(); b int := public._reel(); c int := public._reel();
        d int; mult numeric := 0; won numeric; left_cash numeric;
begin
  if bet is null or bet < 1 then raise exception 'Minimum bet is $1'; end if;
  if bet > 10000 then raise exception 'Maximum bet is $10,000'; end if;
  bet := round(bet, 2);
  perform 1 from public.profiles where id = u and cash >= bet for update;
  if not found then raise exception 'Not enough cash'; end if;
  if a = b and b = c then
    mult := (array[777, 250, 100, 50, 25, 10, 5])[a + 1];
  else
    d := (a = 1)::int + (b = 1)::int + (c = 1)::int;
    mult := case d when 2 then 8 when 1 then 1.5 else 0 end;
  end if;
  won := round(bet * mult, 2);
  update public.profiles set cash = cash - bet + won where id = u returning cash into left_cash;
  insert into public.spins(user_id, bet, reels, pay) values (u, bet, array[a, b, c], won);
  return jsonb_build_object('reels', jsonb_build_array(a, b, c), 'pay', won, 'mult', mult, 'cash', left_cash);
end $$;

revoke all on function public._reel() from public, anon, authenticated;
grant execute on function public.spin(numeric) to authenticated;
revoke execute on function public.spin(numeric) from anon, public;

------------------------------------------------------------------
-- Owner tools. Only players with is_admin = true can use these.
-- Admins and hidden players never appear on leaderboards.
------------------------------------------------------------------
create or replace function public.admin_cash(amount numeric, set_to numeric default null) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._me(); c numeric;
begin
  if not (select is_admin from public.profiles where id = u) then raise exception 'Owner only'; end if;
  if set_to is not null then
    if set_to < 0 or set_to > 1000000000 then raise exception 'Pick an amount from $0 to $1,000,000,000'; end if;
    update public.profiles set cash = round(set_to, 2) where id = u returning cash into c;
  else
    if amount is null or abs(amount) > 1000000000 then raise exception 'Amount too big'; end if;
    update public.profiles set cash = greatest(0, round(cash + amount, 2)) where id = u returning cash into c;
  end if;
  return jsonb_build_object('cash', c);
end $$;
grant execute on function public.admin_cash(numeric, numeric) to authenticated;
revoke execute on function public.admin_cash(numeric, numeric) from anon, public;

------------------------------------------------------------------
-- Friends: requests (send / accept / deny), friends list, friends leaderboard
------------------------------------------------------------------
create table if not exists public.friendships (
  a          uuid not null references public.profiles on delete cascade,  -- who asked
  b          uuid not null references public.profiles on delete cascade,  -- who was asked
  status     text not null default 'pending' check (status in ('pending','accepted')),
  created_at timestamptz not null default now(),
  primary key (a, b),
  check (a <> b)
);
create unique index if not exists friendships_pair on public.friendships (least(a, b), greatest(a, b));
create index if not exists friendships_b on public.friendships (b, status);
alter table public.friendships enable row level security;
drop policy if exists "read own friendships" on public.friendships;
create policy "read own friendships" on public.friendships for select using (auth.uid() in (a, b));

-- How the signed in player relates to another player: none, friends, sent, received
create or replace function public._fstatus(other uuid) returns text
language sql stable security definer set search_path = public, extensions as $$
  select coalesce((select case when f.status = 'accepted' then 'friends' when f.a = auth.uid() then 'sent' else 'received' end
                   from public.friendships f where (f.a = auth.uid() and f.b = other) or (f.b = auth.uid() and f.a = other)),
                  case when other = auth.uid() then 'me' else 'none' end) $$;

create or replace function public._pid(nick text) returns uuid
language sql stable security definer set search_path = public, extensions as $$
  select id from public.profiles where nickname = nick::extensions.citext $$;

create or replace function public.search_players(q text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._me();
begin
  q := regexp_replace(coalesce(q, ''), '[^A-Za-z0-9_]', '', 'g');
  if length(q) < 1 then return '[]'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('nickname', nickname::text, 'friend', public._fstatus(id)) order by length(nickname::text), nickname)
    from (select id, nickname from public.profiles where id <> u and nickname::text ilike q || '%' order by length(nickname::text), nickname limit 20) t), '[]');
end $$;

create or replace function public.friend_request(nick text) returns text
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._me(); o uuid := public._pid(nick); st text;
begin
  if o is null then raise exception 'No player called %', nick; end if;
  if o = u then raise exception 'That''s you!'; end if;
  st := public._fstatus(o);
  if st = 'friends' then return 'friends'; end if;
  if st = 'sent' then return 'sent'; end if;
  if st = 'received' then
    update public.friendships set status = 'accepted' where a = o and b = u;
    return 'friends';
  end if;
  if (select count(*) from public.friendships where a = u and status = 'pending') >= 50 then raise exception 'Too many requests waiting'; end if;
  insert into public.friendships(a, b) values (u, o);
  return 'sent';
end $$;

create or replace function public.friend_respond(nick text, accept boolean) returns text
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._me(); o uuid := public._pid(nick);
begin
  if accept then
    update public.friendships set status = 'accepted' where a = o and b = u and status = 'pending';
    if not found then raise exception 'That request is gone'; end if;
    return 'friends';
  end if;
  delete from public.friendships where a = o and b = u and status = 'pending';
  return 'none';
end $$;

-- Unfriend, or cancel a request you sent
create or replace function public.friend_remove(nick text) returns text
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._me(); o uuid := public._pid(nick);
begin
  delete from public.friendships where (a = u and b = o) or (a = o and b = u);
  return 'none';
end $$;

-- Friends (you included) ranked by total value, plus requests waiting both ways
create or replace function public.my_friends() returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._me();
begin
  perform public._refresh_held_prices();
  return jsonb_build_object(
    'board', coalesce((select jsonb_agg(jsonb_build_object('rank', rk, 'nickname', nickname, 'score', round(value, 2), 'me', id = u,
                'seen', last_seen, 'in', (select jsonb_agg(distinct sym) from public.bets where user_id = t.id and status = 'open')) order by rk)
       from (select v.id, v.nickname, v.value, p.last_seen, row_number() over (order by v.value desc) rk
             from public._values() v join public.profiles p on p.id = v.id
             where v.id = u or exists (select 1 from public.friendships f where f.status = 'accepted' and ((f.a = u and f.b = v.id) or (f.b = u and f.a = v.id)))) t), '[]'),
    'incoming', coalesce((select jsonb_agg(p.nickname::text order by f.created_at desc) from public.friendships f join public.profiles p on p.id = f.a where f.b = u and f.status = 'pending'), '[]'),
    'outgoing', coalesce((select jsonb_agg(p.nickname::text order by f.created_at desc) from public.friendships f join public.profiles p on p.id = f.b where f.a = u and f.status = 'pending'), '[]'));
end $$;

revoke all on function public._fstatus(uuid), public._pid(text) from public, anon, authenticated;
grant execute on function public.search_players(text), public.friend_request(text), public.friend_respond(text, boolean),
  public.friend_remove(text), public.my_friends() to authenticated;
revoke execute on function public.search_players(text), public.friend_request(text), public.friend_respond(text, boolean),
  public.friend_remove(text), public.my_friends() from anon, public;

------------------------------------------------------------------
-- Sports (NFL, NBA) and weather markets. Prices and results come from the server.
-- Scores: ESPN public scoreboard. Weather: Open-Meteo. Neither needs a key.
------------------------------------------------------------------
create or replace function public._cities() returns table(code text, name text, lat numeric, lon numeric, tz text)
language sql immutable as $$ values
  ('CHI','Chicago',41.88,-87.63,'America/Chicago'), ('NYC','New York',40.71,-74.01,'America/New_York'),
  ('LAX','Los Angeles',34.05,-118.24,'America/Los_Angeles'), ('MIA','Miami',25.76,-80.19,'America/New_York'),
  ('DAL','Dallas',32.78,-96.80,'America/Chicago'), ('DEN','Denver',39.74,-104.99,'America/Denver') $$;

drop function if exists public._cached(text, text, int);
create or replace function public._cached(ck text, url text, secs int) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare d jsonb;
begin
  select f.data into d from public.feed_cache f where f.k = ck and f.at > now() - make_interval(secs => secs);
  if d is not null then return d; end if;
  d := public._get(url);
  insert into public.feed_cache as f (k, data, at) values (ck, d, now())
    on conflict on constraint feed_cache_pkey do update set data = excluded.data, at = excluded.at;
  return d;
end $$;

-- One game, simplified: state pre/in/post, period, clock seconds, home/away abbr, score, record
create or replace function public._game(kind text, mdate text, gid text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare d jsonb; e jsonb; c jsonb; h jsonb; a jsonb; o jsonb;
begin
  if kind not in ('nfl','nba') or mdate !~ '^[0-9]{8}$' then return null; end if;
  d := public._cached(kind || ':' || mdate, 'https://site.api.espn.com/apis/site/v2/sports/' ||
        case kind when 'nfl' then 'football/nfl' else 'basketball/nba' end || '/scoreboard?dates=' || mdate, 15);
  select x into e from jsonb_array_elements(d->'events') x where x->>'id' = gid;
  if e is null then return null; end if;
  c := e->'competitions'->0;
  o := c->'odds'->0;
  select x into h from jsonb_array_elements(c->'competitors') x where x->>'homeAway' = 'home';
  select x into a from jsonb_array_elements(c->'competitors') x where x->>'homeAway' = 'away';
  return jsonb_build_object('state', e->'status'->'type'->>'state', 'name', e->'status'->'type'->>'name',
    'period', coalesce((e->'status'->>'period')::int, 0), 'clock', coalesce((e->'status'->>'clock')::numeric, 0),
    'wp', c->'situation'->'lastPlay'->'probability'->'homeWinPercentage',
    'mlh', nullif(replace(o->'moneyline'->'home'->'close'->>'odds', '+', ''), ''), 'mla', nullif(replace(o->'moneyline'->'away'->'close'->>'odds', '+', ''), ''),
    'spread', o->'spread', 'ou', o->'overUnder',
    'home', jsonb_build_object('abbr', h->'team'->>'abbreviation', 'score', coalesce((h->>'score')::numeric, 0), 'rec', h->'records'->0->>'summary', 'win', (h->>'winner')::boolean),
    'away', jsonb_build_object('abbr', a->'team'->>'abbreviation', 'score', coalesce((a->>'score')::numeric, 0), 'rec', a->'records'->0->>'summary', 'win', (a->>'winner')::boolean));
end $$;

-- Pre-game spread and total lines. From the scoreboard before kickoff, from the game summary after.
create or replace function public._lines(kind text, gid text, g jsonb) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare d jsonb; pc jsonb;
begin
  if g->'spread' is not null and jsonb_typeof(g->'spread') = 'number' and g->'ou' is not null then
    return jsonb_build_object('spread', g->'spread', 'ou', g->'ou');
  end if;
  d := public._cached('sum:' || gid, 'https://site.api.espn.com/apis/site/v2/sports/' ||
        case kind when 'nfl' then 'football/nfl' else 'basketball/nba' end || '/summary?event=' || gid, 300);
  pc := d->'pickcenter'->0;
  if pc is null or pc->'spread' is null then return null; end if;
  return jsonb_build_object('spread', pc->'spread', 'ou', pc->'overUnder');
end $$;

create or replace function public._recp(rec text) returns float8
language plpgsql immutable as $$
declare p text[] := string_to_array(coalesce(rec, '0-0'), '-'); w float8 := coalesce(p[1], '0')::float8; l float8 := coalesce(p[2], '0')::float8; t float8 := coalesce(p[3], '0')::float8;
begin
  return (w + t / 2 + 2) / (w + l + t + 4);
exception when others then return 0.5;
end $$;

-- Chance the home team wins: records + home edge before the game, then score and clock during it
-- Implied chance from American odds
create or replace function public._ml(o text) returns float8
language plpgsql immutable as $$
declare v float8;
begin
  v := o::float8;
  return case when v < 0 then -v / (-v + 100) else 100 / (v + 100) end;
exception when others then return null;
end $$;

-- Share of the game still to play (1 before it starts)
create or replace function public._rem(kind text, g jsonb) returns float8
language plpgsql immutable as $$
declare q float8 := case kind when 'nfl' then 900 else 720 end; per int := (g->>'period')::int; clk float8 := (g->>'clock')::float8; r float8;
begin
  if g->>'state' <> 'in' then return 1; end if;
  r := case when per <= 4 then ((4 - per) * q + clk) / (4 * q) else clk / (4 * q) end;
  return greatest(0.008, least(1, r));
end $$;

-- Chance the home team wins: ESPN's live win probability during the game,
-- the sportsbook moneyline (with the house edge taken out) before it, team records if neither is there
create or replace function public._home_p(kind text, g jsonb) returns float8
language plpgsql immutable as $$
declare a float8 := public._recp(g->'home'->>'rec'); b float8 := public._recp(g->'away'->>'rec');
        sig float8 := case kind when 'nfl' then 13.5 else 12 end; qh float8 := public._ml(g->>'mlh'); qa float8 := public._ml(g->>'mla');
        p0 float8; m0 float8; r float8 := public._rem(kind, g);
        mar float8 := (g->'home'->>'score')::float8 - (g->'away'->>'score')::float8;
begin
  if g->>'state' = 'post' then
    return case when (g->'home'->>'win')::boolean then 1 when (g->'away'->>'win')::boolean then 0 else 0.5 end;
  end if;
  if g->>'state' = 'in' and jsonb_typeof(g->'wp') = 'number' then return least(0.999, greatest(0.001, (g->>'wp')::float8)); end if;
  if qh is not null and qa is not null then p0 := qh / (qh + qa);
  else p0 := (a - a * b) / nullif(a + b - 2 * a * b, 0); p0 := coalesce(p0, 0.5) + 0.03; end if;
  p0 := least(0.97, greatest(0.03, p0));
  if g->>'state' <> 'in' then return p0; end if;
  m0 := sig * ln(p0 / (1 - p0)) / 1.702;
  return public._ncdf((mar + m0 * r) / (sig * sqrt(r)));
end $$;

-- Inverse of the normal curve (Acklam's method)
create or replace function public._probit(p float8) returns float8
language plpgsql immutable as $$
declare q float8; r float8;
begin
  p := least(0.9999, greatest(0.0001, p));
  if p < 0.02425 then q := sqrt(-2 * ln(p));
    return (((((-7.784894002430293e-03*q-3.223964580411365e-01)*q-2.400758277161838)*q-2.549732539343734)*q+4.374664141464968)*q+2.938163982698783)/((((7.784695709041462e-03*q+3.224671290700398e-01)*q+2.445134137142996)*q+3.754408661907416)*q+1);
  elsif p > 1 - 0.02425 then q := sqrt(-2 * ln(1 - p));
    return -(((((-7.784894002430293e-03*q-3.223964580411365e-01)*q-2.400758277161838)*q-2.549732539343734)*q+4.374664141464968)*q+2.938163982698783)/((((7.784695709041462e-03*q+3.224671290700398e-01)*q+2.445134137142996)*q+3.754408661907416)*q+1);
  end if;
  q := p - 0.5; r := q * q;
  return (((((-3.969683028665376e+01*r+2.209460984245205e+02)*r-2.759285104469687e+02)*r+1.383577518672690e+02)*r-3.066479806614716e+01)*r+2.506628277459239)*q/(((((-5.447609879822406e+01*r+1.615858368580409e+02)*r-1.556989798598866e+02)*r+6.680131188771972e+01)*r-1.328068155288572e+01)*r+1);
end $$;

-- Spread: chance the favorite wins by more than the line. Total: chance the points go over the line.
create or replace function public._line_p(kind text, g jsonb, typ text, fav_home boolean, line float8) returns float8
language plpgsql immutable as $$
declare r float8 := public._rem(kind, g); hs float8 := (g->'home'->>'score')::float8; aw float8 := (g->'away'->>'score')::float8; mu float8; sd float8;
begin
  if typ = 'SP' then
    mu := case when fav_home then hs - aw else aw - hs end;
    if g->>'state' = 'post' then return case when mu > line then 1 when mu < line then 0 else 0.5 end; end if;
    sd := case kind when 'nfl' then 13.5 else 12 end * sqrt(r);
    -- during the game, the final margin the win chance points to (so spreads agree with the win price)
    if g->>'state' = 'in' and jsonb_typeof(g->'wp') = 'number' then
      mu := mu + case when fav_home then 1 else -1 end * (public._probit((g->>'wp')::float8) * sd - (hs - aw));
      return public._ncdf((mu - line) / sd);
    end if;
    return public._ncdf((mu + line * r - line) / sd);
  end if;
  mu := hs + aw;
  if g->>'state' = 'post' then return case when mu > line then 1 when mu < line then 0 else 0.5 end; end if;
  sd := case kind when 'nfl' then 13 else 18 end * sqrt(r);
  return public._ncdf((mu + line * r - line) / sd);
end $$;

-- Weather for one city on one local day: high so far, forecast high for the rest of it, hours left in it
drop function if exists public._wx(text);
create or replace function public._wx(city text, wday date) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare c record; d jsonb; loc timestamp; obs numeric; fc numeric; cur numeric; i int; t timestamp; v numeric;
begin
  select * into c from public._cities() x where x.code = city;
  if not found then return null; end if;
  d := public._cached('wx:' || city, 'https://api.open-meteo.com/v1/forecast?latitude=' || c.lat || '&longitude=' || c.lon ||
        '&hourly=temperature_2m&temperature_unit=fahrenheit&timezone=' || replace(c.tz, '/', '%2F') || '&forecast_days=2', 600);
  loc := now() at time zone c.tz;
  for i in 0 .. jsonb_array_length(d->'hourly'->'time') - 1 loop
    t := (d->'hourly'->'time'->>i)::timestamp; v := (d->'hourly'->'temperature_2m'->>i)::numeric;
    if v is null then continue; end if;
    if t <= loc then cur := v; end if;
    if t::date <> wday then continue; end if;
    if t <= loc then obs := greatest(coalesce(obs, v), v); else fc := greatest(coalesce(fc, v), v); end if;
  end loop;
  return jsonb_build_object('city', c.code, 'name', c.name, 'day', wday, 'obs', obs, 'fc', fc, 'now', cur, 'today', loc::date = wday,
    'local_hour', extract(hour from loc), 'hours_left', greatest(0, extract(epoch from (wday + 1) - loc) / 3600));
end $$;

create or replace function public._wx_p(w jsonb, line int) returns float8
language plpgsql immutable as $$
declare obs float8 := (w->>'obs')::float8; fc float8 := (w->>'fc')::float8; hl float8 := (w->>'hours_left')::float8;
begin
  if obs is not null and obs > line then return 1; end if;
  if hl <= 0 or (fc is null and obs is null) then return 0; end if;
  return public._ncdf((greatest(coalesce(fc, obs), coalesce(obs, fc)) - line - 0.5) / (1 + 2.5 * sqrt(least(hl, 48) / 24)));
end $$;

-- A weather market takes bets until 3 PM local time on its day
create or replace function public._wx_open(w jsonb) returns boolean
language sql immutable as $$ select not (w->>'today')::boolean or (w->>'local_hour')::int < 15 $$;

-- Weather markets for today and tomorrow. The line is the forecast high, fixed the first time the day is shown.
-- Today's market is only offered if its line was set before 10 AM local (so the answer is not already known).
create or replace function public.weather_markets() returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare c record; w jsonb; lnv int; dd date; acc jsonb := '[]';
begin
  for c in select * from public._cities() loop
    for dd in select (now() at time zone c.tz)::date + g from generate_series(0, 1) g loop
      begin
        w := public._wx(c.code, dd);
        if not (w->>'today')::boolean or (w->>'local_hour')::int < 10 then
          insert into public.wx_lines values (c.code, dd, round(coalesce(greatest((w->>'fc')::numeric, (w->>'obs')::numeric), (w->>'fc')::numeric)))
            on conflict do nothing;
        end if;
        lnv := null;
        select line into lnv from public.wx_lines where city = c.code and day = dd;
        if lnv is null then continue; end if;
        acc := acc || jsonb_build_object('mkt', c.code || ':' || dd, 'city', c.code, 'name', c.name, 'day', dd, 'today', w->'today', 'line', lnv,
          'obs', w->'obs', 'fc', w->'fc', 'now', w->'now', 'hours_left', w->'hours_left', 'p', public._wx_p(w, lnv), 'open', public._wx_open(w));
      exception when others then null;
      end;
    end loop;
  end loop;
  return acc;
end $$;

-- Price of one side right now: chance (0..1) that the side wins, plus a label
drop function if exists public._eprice(text, text, text, text);
create or replace function public._eprice(kind text, mkt text, mdate text, side text, inout line numeric, out p float8, out label text, out live boolean)
language plpgsql security definer set search_path = public, extensions as $$
declare g jsonb; w jsonb; ln int; hp float8; other text; wd date; parts text[] := string_to_array(side, ':'); ls jsonb; fh boolean; v float8;
begin
  if kind = 'wx' then
    begin wd := split_part(mkt, ':', 2)::date; exception when others then raise exception 'Market not found'; end;
    w := public._wx(split_part(mkt, ':', 1), wd);
    if w is null then raise exception 'Market not found'; end if;
    select wl.line into ln from public.wx_lines wl where wl.city = split_part(mkt, ':', 1) and wl.day = wd;
    if ln is null then raise exception 'Market not found'; end if;
    hp := public._wx_p(w, ln);
    if side not in ('yes','no') then raise exception 'Pick Yes or No'; end if;
    p := case when side = 'yes' then hp else 1 - hp end;
    label := (w->>'name') || ' ' || to_char(wd, 'Mon FMDD') || ' high ' || case when side = 'yes' then 'above ' else 'not above ' end || ln || '°F';
    live := public._wx_open(w) and (w->>'hours_left')::float8 > 0 and hp > 0 and hp < 1;
    line := ln;
    return;
  end if;
  g := public._game(kind, mdate, mkt);
  if g is null then raise exception 'Game not found'; end if;
  live := g->>'state' in ('pre','in') and coalesce(g->>'name','') not in ('STATUS_POSTPONED','STATUS_CANCELED');
  if array_length(parts, 1) = 1 then
    hp := public._home_p(kind, g);
    if side = g->'home'->>'abbr' then p := hp; other := g->'away'->>'abbr';
    elsif side = g->'away'->>'abbr' then p := 1 - hp; other := g->'home'->>'abbr';
    else raise exception 'Pick a team'; end if;
    label := side || ' beats ' || other;
    line := null;
    return;
  end if;
  if parts[1] not in ('SP','TO') or parts[array_length(parts, 1)] not in ('Y','N') then raise exception 'Market not found'; end if;
  if line is null then
    ls := public._lines(kind, mkt, g);
    if ls is null then raise exception 'No line for this game yet'; end if;
    if parts[1] = 'SP' then
      line := abs((ls->>'spread')::numeric);
      if line = 0 then raise exception 'No spread for this game'; end if;
      -- home spread below zero means home is the favorite
      other := g->'away'->>'abbr';
      if (ls->>'spread')::numeric < 0 then other := g->'home'->>'abbr'; end if;
      if parts[2] <> other then raise exception 'The line changed. Refresh and try again.'; end if;
    else line := (ls->>'ou')::numeric; end if;
  end if;
  if parts[1] = 'SP' then
    if parts[2] not in (g->'home'->>'abbr', g->'away'->>'abbr') then raise exception 'Pick a team'; end if;
    fh := parts[2] = g->'home'->>'abbr';
    v := public._line_p(kind, g, 'SP', fh, line);
    label := parts[2] || case when parts[3] = 'Y' then ' wins by over ' else ' doesn''t win by over ' end || line;
  else
    v := public._line_p(kind, g, 'TO', null, line);
    label := case when parts[2] = 'Y' then 'Over ' else 'Under ' end || line || ' total points (' || (g->'away'->>'abbr') || '–' || (g->'home'->>'abbr') || ')';
  end if;
  p := case when parts[array_length(parts, 1)] = 'Y' then v else 1 - v end;
end $$;

create or replace function public.place_ebet(kind text, mkt text, mdate text, side text, stake numeric) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._me(); pr record; cc int; n numeric; new_id bigint;
begin
  if stake is null or stake <= 0 then raise exception 'Enter an amount'; end if;
  if stake > 100000 then raise exception 'Max $100,000 per bet'; end if;
  perform 1 from public.profiles where id = u and cash >= stake - 0.000001 for update;
  if not found then raise exception 'Not enough cash'; end if;
  select * into pr from public._eprice(kind, mkt, mdate, side, null);
  if not pr.live then raise exception 'This market is closed'; end if;
  if pr.p < 0.01 or pr.p > 0.985 then raise exception 'This one is basically decided. Pick another market.'; end if;
  cc := greatest(1, least(99, round(pr.p * 100)::int + 1));
  n := stake / (cc / 100.0);
  update public.profiles set cash = greatest(cash - stake, 0) where id = u;
  insert into public.ebets(user_id, kind, mkt, mdate, side, label, stake, cents, shares, line)
    values (u, kind, mkt, mdate, side, pr.label, stake, cc, n, case when kind = 'wx' then null else pr.line end) returning ebets.id into new_id;
  return jsonb_build_object('id', new_id, 'cents', cc, 'shares', n, 'label', pr.label, 'line', pr.line);
end $$;

create or replace function public.cash_ebet(bet_id bigint) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._me(); b record; pr record; bid int; v numeric;
begin
  select * into b from public.ebets where id = bet_id and user_id = u and status = 'open' for update;
  if not found then raise exception 'That position is already closed'; end if;
  select * into pr from public._eprice(b.kind, b.mkt, b.mdate, b.side, b.line);
  if not pr.live then raise exception 'This market is closed. It pays out soon.'; end if;
  bid := greatest(0, least(99, round(pr.p * 100)::int - 1));
  v := floor(b.shares * bid) / 100;
  update public.ebets set status = 'cashout', pay = v, closed_at = now() where id = b.id;
  update public.profiles set cash = cash + v where id = u;
  return jsonb_build_object('pay', v);
end $$;

create or replace function public.settle_my_ebets() returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._me(); b record; g jsonb; res text; amt numeric; acc jsonb := '[]'; d jsonb; c record; mx numeric; ln int; wday date; pv float8;
begin
  for b in select * from public.ebets where user_id = u and status = 'open' order by placed_at for update loop
    begin
      res := null;
      if b.kind = 'wx' then
        select * into c from public._cities() x where x.code = split_part(b.mkt, ':', 1);
        wday := split_part(b.mkt, ':', 2)::date;
        if (now() at time zone c.tz)::date <= wday then
          -- still today: settle early only if the high already passed the line
          select line into ln from public.wx_lines where city = c.code and day = wday;
          if (public._wx(c.code, wday)->>'obs')::numeric > ln then res := case when b.side = 'yes' then 'win' else 'lose' end; end if;
        elsif now() at time zone c.tz > wday + interval '1 day 2 hours' then
          d := public._cached('wxd:' || b.mkt, 'https://api.open-meteo.com/v1/forecast?latitude=' || c.lat || '&longitude=' || c.lon ||
               '&daily=temperature_2m_max&temperature_unit=fahrenheit&timezone=' || replace(c.tz, '/', '%2F') || '&start_date=' || wday || '&end_date=' || wday, 3600);
          mx := (d->'daily'->'temperature_2m_max'->>0)::numeric;
          select line into ln from public.wx_lines where city = c.code and day = wday;
          if mx is not null then res := case when (mx > ln) = (b.side = 'yes') then 'win' else 'lose' end; end if;
        end if;
      else
        g := public._game(b.kind, b.mdate, b.mkt);
        if g is not null and g->>'name' in ('STATUS_POSTPONED','STATUS_CANCELED') then res := 'push';
        elsif g is not null and g->>'state' = 'post' then
          if b.side like '%:%' then
            pv := public._line_p(b.kind, g, split_part(b.side, ':', 1), split_part(b.side, ':', 2) = g->'home'->>'abbr', b.line);
            if right(b.side, 1) = 'N' then pv := 1 - pv; end if;
            res := case when pv = 1 then 'win' when pv = 0 then 'lose' else 'push' end;
          elsif coalesce((g->'home'->>'win')::boolean, false) or coalesce((g->'away'->>'win')::boolean, false) then
            res := case when (b.side = g->'home'->>'abbr') = coalesce((g->'home'->>'win')::boolean, false) then 'win' else 'lose' end;
          else res := 'push'; end if;
        end if;
      end if;
      if res is null then continue; end if;
      amt := case res when 'win' then b.shares when 'push' then b.stake else 0 end;
      update public.ebets set status = res, pay = amt, closed_at = now() where id = b.id;
      update public.profiles set cash = cash + amt where id = u;
      acc := acc || jsonb_build_object('id', b.id, 'label', b.label, 'res', res, 'pay', amt, 'stake', b.stake);
    exception when others then continue;
    end;
  end loop;
  return acc;
end $$;

create or replace function public.my_ebets() returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  select jsonb_build_object(
    'open', coalesce((select jsonb_agg(to_jsonb(b) order by b.placed_at) from public.ebets b where b.user_id = auth.uid() and b.status = 'open'), '[]'),
    'log',  coalesce((select jsonb_agg(x order by x->>'closed_at' desc) from (select to_jsonb(b) x from public.ebets b where b.user_id = auth.uid() and b.status <> 'open' order by b.closed_at desc limit 50) t), '[]')) $$;

revoke all on function public._cities(), public._cached(text, text, int), public._game(text, text, text), public._wx(text, date),
  public._eprice(text, text, text, text, numeric), public._lines(text, text, jsonb) from public, anon, authenticated;
grant execute on function public.weather_markets() to anon, authenticated;
grant execute on function public.place_ebet(text, text, text, text, numeric), public.cash_ebet(bigint), public.settle_my_ebets(), public.my_ebets() to authenticated;
revoke execute on function public.place_ebet(text, text, text, text, numeric), public.cash_ebet(bigint), public.settle_my_ebets(), public.my_ebets() from anon, public;
