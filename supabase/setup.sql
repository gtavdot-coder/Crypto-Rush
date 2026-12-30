-- Crypto Rush: full copy of the database code, for reading and testing.
-- Live changes go in supabase/migrations (see README.md). Make the same change here.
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
 ('COIN','stock'),('MSTR','stock'),('HOOD','stock'),('SPY','stock'),('QQQ','stock'),
 ('V','stock'),('BAC','stock'),('GS','stock'),('UBER','stock'),('PG','stock'),('IBM','stock'),('CSCO','stock'),('CRM','stock'),('DELL','stock'),('HON','stock'),('ACN','stock'),('CMCSA','stock'),('PM','stock'),('WEN','stock'),('JNJ','stock'),('PFE','stock'),('MRK','stock'),('ABBV','stock'),('UNH','stock'),('TMO','stock'),('ABT','stock'),('MRNA','stock'),('NVO','stock'),('MDT','stock'),('AVGO','stock'),('TSM','stock'),('MU','stock'),('ASML','stock'),('ARM','stock'),('AMAT','stock'),('LRCX','stock'),('MRVL','stock'),('SMCI','stock'),('SNDK','stock'),('TER','stock'),('APP','stock'),('CRWD','stock'),('CRWV','stock'),('NBIS','stock'),('ASTS','stock'),('IREN','stock'),('OPEN','stock'),('VRT','stock'),('CEG','stock'),('SMR','stock'),('BE','stock'),('LITE','stock'),('CRCL','stock'),('MARA','stock'),('BMNR','stock'),('SLV','stock'),('GDX','stock'),('XLE','stock'),('URA','stock'),('IWM','stock'),('VOO','stock'),('VTI','stock'),('PPLT','stock'),('PALL','stock'),('COPX','stock'),('USAR','stock'),('PAXG','crypto')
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
create index if not exists trades_sym_at on public.trades(sym, at desc);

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
alter table public.profiles add column if not exists banned boolean not null default false;      -- until the owner lifts it
alter table public.profiles add column if not exists suspended_until timestamptz;                 -- lifts by itself
alter table public.profiles add column if not exists last_seen timestamptz;
create index if not exists bets_user on public.bets(user_id, status, round_end);
create index if not exists bets_sym_at on public.bets(sym, placed_at desc);
create index if not exists bets_sym_closed on public.bets(sym, closed_at desc);

-- Price caches filled by the server (never by players)
-- Sports and weather positions (see the bottom of this file)
create table if not exists public.ebets (
  id         bigserial primary key,
  user_id    uuid not null references public.profiles on delete cascade,
  kind       text not null,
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
-- Blended crypto price (v5.2): average of Coinbase and Kraken. Rounds that start before blend_from keep Coinbase-only prices,
-- so bets placed before the switch settle on the same source they were placed on.
create table if not exists public.app_settings (k text primary key, v text not null);
alter table public.app_settings enable row level security;
insert into public.app_settings values ('blend_from', to_char(now() at time zone 'utc', 'YYYY-MM-DD"T"HH24:MI:SS"Z"')) on conflict (k) do nothing;
create or replace function public._blend_from() returns timestamptz
language sql stable security definer set search_path = public as $$ select v::timestamptz from public.app_settings where k = 'blend_from' $$;
create or replace function public._kp(s text) returns text
language sql immutable as $$ select case s when 'BTC' then 'XBTUSD' when 'DOGE' then 'XDGUSD' else s || 'USD' end $$;
-- v5.5: coin rounds use the average price of the minute before the start (price to beat) and before the end (result), like Kalshi.
-- Rounds that start before avg_from keep the old opening/closing price rule.
insert into public.app_settings values ('avg_from', to_char(now() at time zone 'utc', 'YYYY-MM-DD"T"HH24:MI:SS"Z"')) on conflict (k) do nothing;
create or replace function public._avg_from() returns timestamptz
language sql stable security definer set search_path = public as $$ select v::timestamptz from public.app_settings where k = 'avg_from' $$;
-- Robust average: drop any value more than 0.3% from the median, then average the rest.
create or replace function public._robust(vals numeric[]) returns numeric
language sql immutable as $$
  with v as (select x from unnest(vals) x where x is not null and x > 0),
       m as (select percentile_cont(0.5) within group (order by x) med from v)
  select coalesce((select avg(x) from v, m where abs(x - m.med) <= m.med * 0.003), (select med::numeric from m)) $$;   -- nothing close: use the median
create table if not exists public.avg60 (sym text not null, t timestamptz not null, v numeric, n int, final boolean not null default false, primary key (sym, t));
alter table public.avg60 enable row level security;
-- Average price over the minute [t - 60 s, t), from the 1-minute candles of Coinbase, Kraken and Bitstamp.
create or replace function public._avg60(s text, t timestamptz) returns numeric
language plpgsql security definer set search_path = public, extensions as $$
declare r record; ep bigint := extract(epoch from t)::bigint - 60; j jsonb; e jsonb; a numeric; b numeric; c numeric; v numeric; n int;
begin
  select * into r from public.avg60 where sym = s and avg60.t = _avg60.t;
  if r.final then return r.v; end if;
  if now() < t then return null; end if;
  begin
    j := public._get('https://api.exchange.coinbase.com/products/' || s || '-USD/candles?granularity=60&start='
         || to_char(to_timestamp(ep) at time zone 'utc','YYYY-MM-DD"T"HH24:MI:SS"Z"') || '&end=' || to_char(t at time zone 'utc','YYYY-MM-DD"T"HH24:MI:SS"Z"'));
    select x into e from jsonb_array_elements(j) x where (x->>0)::bigint = ep;
    if e is not null then a := ((e->>1)::numeric + (e->>2)::numeric + (e->>3)::numeric + (e->>4)::numeric) / 4; end if;
  exception when others then a := null; end;
  begin
    j := public._get('https://api.kraken.com/0/public/OHLC?pair=' || public._kp(s) || '&interval=1&since=' || (ep - 1));
    select x into e from jsonb_array_elements(public._kraken_rows(j)) x where (x->>0)::bigint = ep;
    if e is not null then b := ((e->>1)::numeric + (e->>2)::numeric + (e->>3)::numeric + (e->>4)::numeric) / 4; end if;
  exception when others then b := null; end;
  begin
    j := public._get('https://www.bitstamp.net/api/v2/ohlc/' || lower(s) || 'usd/?step=60&limit=1&start=' || ep);
    select x into e from jsonb_array_elements(j->'data'->'ohlc') x where (x->>'timestamp')::bigint = ep;
    if e is not null then c := ((e->>'open')::numeric + (e->>'high')::numeric + (e->>'low')::numeric + (e->>'close')::numeric) / 4; end if;
  exception when others then c := null; end;
  v := public._robust(array[a, b, c]); n := (a is not null)::int + (b is not null)::int + (c is not null)::int;
  if v is null then return null; end if;
  insert into public.avg60 values (s, t, v, n, now() >= t + interval '20 seconds' and (n >= 2 or now() >= t + interval '10 minutes'))
    on conflict on constraint avg60_pkey do update set v = excluded.v, n = excluded.n, final = excluded.final;
  return v;
end $$;
-- Price to beat (o) and result (c) for a coin round under the minute-average rule.
create or replace function public._avgbar(s text, t timestamptz, secs int, out o numeric, out c numeric, out fin boolean)
language plpgsql security definer set search_path = public, extensions as $$
declare e timestamptz := t + make_interval(secs => secs);
begin
  o := public._avg60(s, t);
  if now() >= e then c := public._avg60(s, e); end if;
  fin := c is not null and coalesce((select final from public.avg60 where sym = s and avg60.t = e), false);
end $$;
-- Anyone can ask for a round's price to beat, so every screen shows the same number the server settles on.
create or replace function public.round_open(s text, secs int default 900) returns numeric
language plpgsql security definer set search_path = public, extensions as $$
begin
  if secs not in (900, 3600, 86400) then raise exception 'Unknown round length'; end if;
  return public._targetn(s, public._rstart(now(), secs), secs);
end $$;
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
  select price into p from public.price_cache where sym = s and at > now() - interval '2 seconds';
  if p is not null then return p; end if;
  if k = 'crypto' then
    -- Midpoint of the best bid and ask on Coinbase, Kraken and Bitstamp, with outliers dropped (v5.5)
    declare cb numeric; kr numeric; bs numeric;
    begin
      begin j := public._get('https://api.exchange.coinbase.com/products/' || s || '-USD/ticker');
        cb := coalesce(((j->>'bid')::numeric + (j->>'ask')::numeric) / 2, (j->>'price')::numeric); exception when others then cb := null; end;
      begin j := public._kraken_rows(public._get('https://api.kraken.com/0/public/Ticker?pair=' || public._kp(s)));
        kr := coalesce(((j->'a'->>0)::numeric + (j->'b'->>0)::numeric) / 2, (j->'c'->>0)::numeric); exception when others then kr := null; end;
      begin j := public._get('https://www.bitstamp.net/api/v2/ticker/' || lower(s) || 'usd/');
        bs := coalesce(((j->>'bid')::numeric + (j->>'ask')::numeric) / 2, (j->>'last')::numeric); exception when others then bs := null; end;
      p := public._robust(array[cb, kr, bs]);
    end;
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
create or replace function public._kbar(s text, t timestamptz, secs int, out o numeric, out c numeric)
language plpgsql security definer set search_path = public, extensions as $$
declare j jsonb; e jsonb; ep bigint := extract(epoch from t)::bigint;
begin
  j := public._get('https://api.kraken.com/0/public/OHLC?pair=' || public._kp(s) || '&interval=' || (secs / 60) || '&since=' || (ep - 1));
  select x into e from jsonb_array_elements(public._kraken_rows(j)) x where (x->>0)::bigint = ep;
  if e is not null then o := (e->>1)::numeric; c := (e->>4)::numeric; end if;
exception when others then o := null; c := null;
end $$;

create or replace function public._bar15(s text, t timestamptz, out o numeric, out c numeric, out fin boolean)
language plpgsql security definer set search_path = public, extensions as $$
declare j jsonb; e jsonb; k text := public._kind(s); ep bigint := extract(epoch from t)::bigint;
begin
  if k = 'crypto' and t >= public._avg_from() then select * into o, c, fin from public._avgbar(s, t, 900); return; end if;
  select b.o, b.c, b.final into o, c, fin from public.bars15 b where b.sym = s and b.t = _bar15.t;
  if fin then return; end if;
  if k = 'crypto' then
    j := public._get('https://api.exchange.coinbase.com/products/' || s || '-USD/candles?granularity=900&start='
         || to_char(t at time zone 'utc','YYYY-MM-DD"T"HH24:MI:SS"Z"') || '&end='
         || to_char((t + interval '15 minutes') at time zone 'utc','YYYY-MM-DD"T"HH24:MI:SS"Z"'));
    select x into e from jsonb_array_elements(j) x where (x->>0)::bigint = ep;
    if e is not null then o := (e->>3)::numeric; c := (e->>4)::numeric; end if;
    if t >= public._blend_from() then
      declare kb record;
      begin
        select * into kb from public._kbar(s, t, 900);
        if kb.o is not null and o is not null then o := (o + kb.o) / 2; c := (c + kb.c) / 2;
        elsif o is not null and now() < t + interval '25 minutes' then
          fin := false; return;   -- Kraken not answering yet: don't lock in a one-sided price, try again
        else o := coalesce(o, kb.o); c := coalesce(c, kb.c); end if;
      end;
    end if;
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
  if k = 'crypto' and t >= public._avg_from() then select * into o, c, fin from public._avgbar(s, t, secs); return; end if;
  select b.o, b.c, b.final into o, c, fin from public.barsn b where b.sym = s and b.t = _barn.t and b.secs = _barn.secs;
  if fin then return; end if;
  if k = 'crypto' then
    j := public._get('https://api.exchange.coinbase.com/products/' || s || '-USD/candles?granularity=' || secs || '&start='
         || to_char(t at time zone 'utc','YYYY-MM-DD"T"HH24:MI:SS"Z"') || '&end='
         || to_char((t + make_interval(secs => secs)) at time zone 'utc','YYYY-MM-DD"T"HH24:MI:SS"Z"'));
    select x into e from jsonb_array_elements(j) x where (x->>0)::bigint = ep;
    if e is not null then o := (e->>3)::numeric; c := (e->>4)::numeric; end if;
    if t >= public._blend_from() then
      declare kb record;
      begin
        select * into kb from public._kbar(s, t, secs);
        if kb.o is not null and o is not null then o := (o + kb.o) / 2; c := (c + kb.c) / 2;
        elsif o is not null and now() < t + make_interval(secs => secs + 600) then
          fin := false; return;
        else o := coalesce(o, kb.o); c := coalesce(c, kb.c); end if;
      end;
    end if;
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
declare t float8; d float8; q float8;
begin
  if z > 8 then return 1; elsif z < -8 then return 0; end if;   -- far tails (exp would underflow)
  t := 1 / (1 + 0.2316419 * abs(z)); d := 0.3989423 * exp(-z * z / 2);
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
-- Like _me(), but also refuses banned or suspended players. Used by everything that plays or moves money.
create or replace function public._play() returns uuid
language plpgsql stable security definer set search_path = public, extensions as $$
declare u uuid := public._me(); pr record;
begin
  select banned, suspended_until into pr from public.profiles where id = u;
  if pr.banned then raise exception 'Your account is banned. Contact the owner.'; end if;
  if pr.suspended_until > now() then
    raise exception 'Your account is suspended until % (Central time).', to_char(pr.suspended_until at time zone 'America/Chicago', 'Mon DD, HH12:MI AM'); end if;
  return u;
end $$;
revoke execute on function public._play() from public, anon, authenticated;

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
declare u uuid := public._play(); total numeric := greatest(coalesce(cash,0),0); h record; p numeric;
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
declare u uuid := public._play(); p numeric; q numeric;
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
declare u uuid := public._play(); h record; p numeric; q numeric; got numeric;
begin
  select * into h from public.holdings where user_id = u and sym = s for update;
  if not found or h.q <= 0 then raise exception 'You don''t own any %', s; end if;
  p := public._price(s);
  q := usd / p;
  if usd is null or usd <= 0 then raise exception 'Enter an amount'; end if;
  if usd >= h.q * p - 0.005 then q := h.q; end if;
  got := q * p;
  got := (public._close(u, 'sell', null, 'Sold ' || s, h.cost * least(1, q / h.q), got, 'sold', 'sym', s, h.opened_at, false)->>'pay')::numeric;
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
declare u uuid := public._play(); rs timestamptz; re timestamptz;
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
  -- Once anyone bets on a round, its price to beat is locked, so every bet and every screen uses the same number.
  update public.avg60 set final = true where sym = s and avg60.t = rs and not final;
  p := public._chance_up(s, tgt, re, cur);
  up := greatest(1, least(99, round(p * 100)::int));
  cc := case when dir = 'hi' then up else greatest(1, least(99, 100 - up + 1)) end;
  n := stake / (cc / 100.0);
  update public.profiles set cash = greatest(cash - stake, 0) where id = u;
  insert into public.bets(user_id, sym, dir, stake, cents, shares, target, entry, round_end, secs, rush)
    values (u, s, dir, stake, cc, n, tgt, cur, re, secs, coalesce(public._rush_at(now()) = s, false)) returning bets.id into new_id;
  return jsonb_build_object('id', new_id, 'cents', cc, 'shares', n, 'target', tgt);
end $$;

-- Sell a 15 minute position before the round ends, at the bid (1 cent under the chance)
create or replace function public.cash_out(bet_id bigint) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._play(); b record; cur numeric; p float8; bid int; v numeric; r jsonb;
begin
  select * into b from public.bets where id = bet_id and user_id = u and status = 'open' for update;
  if not found then raise exception 'That position is already closed'; end if;
  if b.round_end <= now() then raise exception 'This round has ended'; end if;
  if b.free then raise exception 'Free bets from the slots play to the end. They can''t be sold early.'; end if;
  cur := public._price(b.sym);
  p := public._chance_up(b.sym, b.target, b.round_end, cur);
  if b.dir = 'lo' then p := 1 - p; end if;
  bid := greatest(0, least(99, round(p * 100)::int - 1));
  v := floor(b.shares * bid) / 100;
  r := public._close(u, 'bet', b.id, b.sym || ' ' || case when b.dir = 'hi' then 'Up' else 'Down' end, b.stake, v, 'cashout', 'sym', b.sym, b.placed_at, false);
  v := (r->>'pay')::numeric;
  update public.bets set status = 'cashout', pay = v, end_price = cur, closed_at = now() where id = b.id;
  update public.profiles set cash = cash + v where id = u;
  return jsonb_build_object('pay', v, 'price', cur, 'boost', r->'boost', 'squad', r->'squad');
end $$;

-- Pay out every finished round of mine. Winning shares pay $1 each.
create or replace function public.settle_my_bets() returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._me(); b record; bar record; res text; amt numeric; acc jsonb := '[]'; r jsonb;
begin
  for b in select * from public.bets where user_id = u and status = 'open'
           and round_end <= now() - interval '20 seconds' order by round_end for update loop
    begin
      select * into bar from public._barn(b.sym, b.round_end - make_interval(secs => b.secs), b.secs);
      if bar.c is null then continue; end if;
      if not bar.fin and now() < b.round_end + interval '2 minutes' then continue; end if;
      res := case when bar.c = b.target then 'push'
                  when (b.dir = 'hi') = (bar.c > b.target) then 'win' else 'lose' end;
      amt := case res when 'win' then b.shares when 'push' then case when b.free then 0 else b.stake end else 0 end;
      if res = 'push' and b.free then insert into public.slot_tokens(user_id, kind, amount) values (u, 'bet', b.stake); end if;   -- a tie gives the free bet back
      r := public._close(u, 'bet', b.id, b.sym || ' ' || case when b.dir = 'hi' then 'Up' else 'Down' end, b.stake, amt, res, 'sym', b.sym, b.placed_at, b.rush);
      amt := (r->>'pay')::numeric;
      update public.bets set status = res, pay = amt, end_price = bar.c, closed_at = now() where id = b.id;
      update public.profiles set cash = cash + amt where id = u;
      acc := acc || jsonb_build_object('id', b.id, 'sym', b.sym, 'dir', b.dir, 'res', res, 'pay', amt, 'stake', b.stake, 'boost', r->'boost', 'squad', r->'squad', 'rush', r->'rush');
    exception when others then
      continue; -- price service hiccup: try again next time
    end;
  end loop;
  return acc;
end $$;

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

create or replace function public.start_over() returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._play();
begin
  if (select cash from public.profiles where id = u) >= 100
     or exists (select 1 from public.holdings where user_id = u and q > 0)
     or exists (select 1 from public.bets where user_id = u and status = 'open')
     or exists (select 1 from public.slot_tokens where user_id = u and status = 'ready')
     or exists (select 1 from public.ebets where user_id = u and status = 'open')
     or public._pk_held(u) + public._bj_held(u) > 0
     or exists (select 1 from public.side_bets where (a = u and status in ('pending','active')) or (b = u and status = 'active'))
     or exists (select 1 from public.parlays where user_id = u and status = 'open')
     or exists (select 1 from public.guess_entries where user_id = u and status = 'open')
     or exists (select 1 from public.duels where (a = u or b = u) and status in ('pending','active')) then
    raise exception 'Reset only works when you''re bankrupt: under $100 cash and nothing open';
  end if;
  delete from public.holdings where user_id = u;
  delete from public.bets where user_id = u and status = 'open';
  delete from public.ebets where user_id = u and status = 'open';
  update public.profiles set cash = 10000 where id = u;
  return public.my_state();
end $$;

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

create table if not exists public.duels (
  id       bigserial primary key,
  a        uuid not null references public.profiles on delete cascade,   -- challenger
  b        uuid not null references public.profiles on delete cascade,
  wager    numeric not null default 0 check (wager >= 0),
  mins     int not null default 15,
  status   text not null default 'pending' check (status in ('pending','active','done','declined','canceled')),
  created_at timestamptz not null default now(),
  start_at timestamptz, end_at timestamptz,
  a0 numeric, b0 numeric, a1 numeric, b1 numeric, winner uuid
);
-- Side bets between friends on any game (v7.4). a offers, b accepts or declines. Both put in the same amount; the winner takes both.
create table if not exists public.side_bets (
  id       bigserial primary key,
  a        uuid not null references public.profiles on delete cascade,   -- offered it, picked a_side
  b        uuid not null references public.profiles on delete cascade,   -- takes the other side
  kind     text not null, gid text not null, mdate text not null,
  a_side   text not null, label text, game text, starts timestamptz,
  amount   numeric not null check (amount > 0),
  status   text not null default 'pending' check (status in ('pending','active','done','declined','expired','canceled')),
  res      text, winner uuid,
  created_at timestamptz not null default now(), accepted_at timestamptz, closed_at timestamptz
);
alter table public.side_bets enable row level security;
create index if not exists side_bets_a on public.side_bets(a, status);
create index if not exists side_bets_b on public.side_bets(b, status);
-- Guess the close (JZ, v8.5): everyone guesses Bitcoin's exact 9 PM Central price; the closest guess wins the pot.
create table if not exists public.guess_days (   -- one row per finished night
  day date primary key, price numeric, n int not null default 0, pot numeric not null default 0,
  status text not null check (status in ('done','void')), closed_at timestamptz not null default now());
create table if not exists public.guess_entries (
  day date not null, user_id uuid not null references public.profiles(id) on delete cascade,
  guess numeric not null check (guess > 0), fee numeric not null check (fee >= 0),
  status text not null default 'open' check (status in ('open','win','lose','void')), pay numeric not null default 0,
  at timestamptz not null default now(), primary key (day, user_id));   -- the key allows one guess a night
create index if not exists guess_entries_user on public.guess_entries(user_id, status);
alter table public.guess_days enable row level security;
alter table public.guess_entries enable row level security;
create table if not exists public.parlays (
  id        bigserial primary key,
  user_id   uuid not null references public.profiles on delete cascade,
  stake     numeric not null check (stake > 0),
  mult      numeric not null,
  status    text not null default 'open' check (status in ('open','win','lose','push')),
  pay       numeric,
  legs      jsonb not null,
  placed_at timestamptz not null default now(),
  closed_at timestamptz
);

drop function if exists public._values();
-- Slot prizes kept until used (v7.5): a free 15 min bet or free stock. Counted in total value.
create table if not exists public.slot_tokens (     -- prizes kept until used: a free 15 min bet or free stock
  id bigserial primary key, user_id uuid not null references public.profiles on delete cascade,
  kind text not null check (kind in ('bet','stock')), amount numeric not null check (amount > 0),
  status text not null default 'ready' check (status in ('ready','used')),
  at timestamptz not null default now(), used_at timestamptz, used_on text
);
create index if not exists slot_tokens_user on public.slot_tokens(user_id, status);
alter table public.slot_tokens enable row level security;
-- Hold'em tables (v8.2). Created here because _values below counts the chips on them; the game itself is at the end of this file.
create table if not exists public.pk_tables (
  id bigserial primary key, host uuid not null references public.profiles(id) on delete cascade,
  sb numeric not null, phase text not null default 'wait', phase_at timestamptz not null default now(),
  deck int[] not null default '{}', board int[] not null default '{}', btn int not null default 0, turn int not null default -1,
  cur numeric not null default 0, minr numeric not null default 0, seats jsonb not null, hand int not null default 0,
  shown boolean not null default false, updated timestamptz not null default now());
create table if not exists public.pk_players (user_id uuid primary key references public.profiles(id) on delete cascade,
  table_id bigint not null references public.pk_tables(id) on delete cascade, seat int not null);
alter table public.pk_players add column if not exists active timestamptz not null default now();   -- last thing they did at the table (v8.4)
alter table public.profiles add column if not exists table_kick jsonb;   -- told once: removed from a table for no activity (v8.4)
alter table public.pk_tables enable row level security; alter table public.pk_players enable row level security;
-- Money on card tables that is still yours (v8.3.4). Read only: it never moves a table forward.
-- Hold'em: your stack, plus what you have in the pot of a live hand unless you folded; or a buy-in waiting for a seat.
create or replace function public._pk_held(uid uuid) returns numeric language plpgsql stable security definer set search_path = public, extensions as $$
declare s jsonb; ph text;
begin
  select k.seats->y.seat, k.phase into s, ph from public.pk_players y join public.pk_tables k on k.id = y.table_id where y.user_id = uid;
  if s->>'u' = uid::text then
    return coalesce((s->>'st')::numeric, 0)
         + case when ph in ('pre','flop','turn','river') and not coalesce((s->>'f')::boolean, false) then coalesce((s->>'p')::numeric, 0) else 0 end;
  elsif s->>'join' = uid::text then return coalesce((s->>'jbuy')::numeric, 0); end if;
  return 0;
end $$;
-- Blackjack: your bet until the round is settled (every hand after a split, doubles included), except hands that already went over 21.
create or replace function public._bj_held(uid uuid) returns numeric language plpgsql stable security definer set search_path = public, extensions as $$
declare s jsonb; ph text;
begin
  select k.seats->y.seat, k.phase into s, ph from public.bj_players y join public.bj_tables k on k.id = y.table_id where y.user_id = uid;
  if s->>'u' is distinct from uid::text then return 0; end if;
  if ph = 'bet' then return coalesce((s->>'bet')::numeric, 0); end if;
  if ph <> 'play' then return 0; end if;
  return coalesce((select sum((h->>'b')::numeric) from jsonb_array_elements(s->'hands') h
                   where public._bj_val(array(select jsonb_array_elements_text(h->'c')::int)) <= 21), 0);
end $$;
revoke all on function public._pk_held(uuid), public._bj_held(uuid) from public, anon, authenticated;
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
         + coalesce((select sum(g.fee) from public.guess_entries g where g.user_id = p.id and g.status = 'open'), 0)
         + coalesce((select sum(t.amount) from public.slot_tokens t where t.user_id = p.id and t.status = 'ready'), 0)
         + public._pk_held(p.id) + public._bj_held(p.id),
         p.created_at, p.hidden or p.banned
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
            where b.status in ('win','lose') and not p.hidden and not p.banned group by p.nickname having count(*) >= 5) s
      order by rate desc, n desc limit lim) t;
  elsif board = 'week' then
    select coalesce(jsonb_agg(x order by rk), '[]') into r from (
      select row_number() over (order by g desc) rk, jsonb_build_object('rank', row_number() over (order by g desc), 'nickname', nickname, 'score', round(g, 2)) x
      from (select p.nickname::text nickname, sum(r.pay - r.stake) g
            from public.results r join public.profiles p on p.id = r.user_id
            where r.at >= public._week_start() and r.kind in ('sell','bet','ebet','parlay','duel') and not p.hidden and not p.banned group by p.nickname) s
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
    'players', (select count(*) from public.profiles where not hidden and not banned), 'hidden', v.hidden, 'since', v.created_at,
    'trades', (select count(*) from public.trades where user_id = pid),
    'won',  (select count(*) from public.bets where user_id = pid and status = 'win'),
    'lost', (select count(*) from public.bets where user_id = pid and status = 'lose'),
    'sold', (select count(*) from public.bets where user_id = pid and status = 'cashout'),
    'best', coalesce((select max(pay - stake) from public.bets where user_id = pid and status <> 'open'), 0),
    'slot_best', coalesce((select max(pay - case when kind = 'cash' then bet else 0 end) from public.spins where user_id = pid), 0),
    'spins', (select count(*) from public.spins where user_id = pid),
    'fav',  (select sym from (select sym from public.trades where user_id = pid union all select sym from public.bets where user_id = pid) s group by sym order by count(*) desc limit 1),
    'level', public._plevel(pid), 'badges', public._badges(pid), 'streak', public._streak(pid),
    'trophies', coalesce((select jsonb_agg(jsonb_build_object('week', week, 'place', place) order by week desc) from public.trophies where user_id = pid), '[]')
  );
end $$;

-- Who may call what
revoke all on function public._get(text), public._kind(text), public._price(text), public._bars(text),
  public._bar15(text, timestamptz), public._target(text, timestamptz), public._vol(text),
  public._chance_up(text, numeric, timestamptz, numeric), public._me(), public._refresh_held_prices(), public._values(),
  public._barn(text, timestamptz, int), public._targetn(text, timestamptz, int),
  public._kbar(text, timestamptz, int), public._kp(text), public._blend_from(),
  public._avg_from(), public._avg60(text, timestamptz), public._avgbar(text, timestamptz, int)
  from public, anon, authenticated;
grant execute on function public.round_open(text, int) to anon, authenticated;
grant execute on function public.nickname_free(text), public.leaderboard(text, int), public.profile(text) to anon, authenticated;
grant execute on function public.claim_nickname(text), public.import_wallet(numeric, jsonb), public.buy(text, numeric),
  public.sell(text, numeric), public.place_bet(text, text, numeric, int), public.cash_out(bigint), public.settle_my_bets(),
  public.claim_bonus(), public.start_over(), public.my_state() to authenticated;
revoke execute on function public.claim_nickname(text), public.import_wallet(numeric, jsonb), public.buy(text, numeric),
  public.sell(text, numeric), public.place_bet(text, text, numeric, int), public.cash_out(bigint), public.settle_my_bets(),
  public.claim_bonus(), public.start_over(), public.my_state() from anon, public;

------------------------------------------------------------------
-- Rush Slots "Market Rush" (v7): play money, 5 reels x 3 rows, 243 ways. The server spins, so nobody can pick results.
-- Symbols: 0 wild (reels 2-4 only), 1 bonus coin (scatter), 2 Bitcoin (rare, top pay), 3 Ether, 4 gold bars, 5 green chart, 6 TSLA, 7 NVDA, 8 AAPL, 9 AMZN, 10 META.
-- Weights per cell: reels 1 and 5 = 0,3,2,3,6,6,8,8,13,13,13 (of 75); reels 2-4 = 4,3,2,3,6,6,8,8,13,13,13 (of 79).
-- Ways: a symbol on reels 1, 2, 3 (and 4, 5) side by side, any row, pays x total bet times the number of ways:
--   Bitcoin 1 / 5 / 25, Ether 0.8 / 3 / 10, gold 0.6 / 2 / 6, chart 0.5 / 1.5 / 5, TSLA and NVDA 0.25 / 0.6 / 2, AAPL AMZN META 0.2 / 0.5 / 1.5.
-- 3 or more gold coins anywhere give 8 free spins at the same bet (they can win more).
-- Jackpots, rolled on every paid or earned spin: MINI 5x bet (1 in 150), MINOR 20x (1 in 1,500), MAJOR 100x (1 in 20,000),
-- GRAND = bet/100 of the pool, all of it from a $100 bet (1 in 150,000). 1% of every paid spin goes into the pool (never under $5,000).
-- v7.5: free spins roll a multiplier (Market Rush 1x/2x/3x at 87/10/3, Vault Rush 1x-4x at 40/30/20/10), 3+ scatters in free spins add more.
-- Pick Bonus (1 in 275 paid or earned spins on Market Rush, 1 in 250 on Vault Rush): 12 safes, pick one, all are shown after.
--   Prizes (x bet): 2, 3, 4, 5, 6, 8, 10, 15 cash, MINI 5, MINOR 20, a free 15 min bet 10x and free stock 10x (each up to $5,000,
--   anything over $5,000 is paid as cash). The prizes are set on the server when the bonus starts, so the pick can't be gamed.
-- Second machine "Vault Rush": 5 reels x 4 rows, 40 fixed paylines (JZ asked for real lines: straight, diagonal, V, W and zigzag).
--   Rows are numbered 0 (top) to 3; each line lists the row on reels 1-5. Wins pay left to right from reel 1, the best one per line.
--   Symbols 0 wild (reels 2-4), 1 vault (scatter, 3+ anywhere = 8 free games, +5 in free games),
--   2 diamond, 3 gold bars, 4 cash stack, 5 coin stack, 6 A, 7 K, 8 Q, 9 J, 10 10. Weights reels 1/5 = 0,2,2,3,5,6,10,10,12,12,13; reels 2-4 wild 3.
--   Line pays x total bet (each is the same as 40x that many line bets): diamond 1.5/7.5/37.5, gold 1.25/5/20, cash 1/3/12.5, coins 0.75/2.5/10,
--   A and K 0.5/1.25/5, Q and J 0.3/1/3.75, 10 0.25/0.75/3. Every line pays the same on average, so the math is one line x 40 (worked out exactly).
-- Both machines pay back 95% of paid spins (JZ's pick): Market Rush 85.85% ways + free spins, Vault Rush 85.52% lines + free spins; 5.17% fixed jackpots;
--   about 1% GRAND; Pick Bonus 2.97% / 3.27%. Both machines share one GRAND per denomination; whoever hits it resets it for everyone.
-- The client (index.html, SLOT) uses the same table. Change both together.
------------------------------------------------------------------
create table if not exists public.spins (
  id      bigserial primary key,
  user_id uuid not null references public.profiles on delete cascade,
  bet     numeric not null,
  reels   int[] not null,
  pay     numeric not null,
  at      timestamptz not null default now()
);
alter table public.spins add column if not exists kind text not null default 'cash';   -- cash, free (moon) or earned
create index if not exists spins_user on public.spins(user_id, at desc);
alter table public.spins enable row level security;
drop policy if exists "read own spins" on public.spins;
create policy "read own spins" on public.spins for select using (auth.uid() = user_id);

create table if not exists public.slot_state (
  user_id      uuid primary key references public.profiles on delete cascade,
  free_left    int not null default 0,       -- moon free spins left
  free_bet     numeric not null default 0,   -- at the bet that won them
  earned       int not null default 0,       -- earned spins, each plays a $25 spin for free
  daily_day    date, daily_streak int not null default 0,
  earn_day     date, earn_today int not null default 0,
  lvl_paid int, badges_paid int, missions_paid int, duels_paid int, udwins_paid int
);
alter table public.slot_state enable row level security;
create table if not exists public.slot_jackpot (
  id int primary key default 1 check (id = 1),
  pool numeric not null default 5000,
  last_amount numeric, last_at timestamptz, last_nick text
);
alter table public.slot_jackpot enable row level security;
insert into public.slot_jackpot(id, pool) values (1, 5000) on conflict do nothing;   -- old single pool, no longer used (v7.3)
-- v7.3: works like a casino machine. Pick a denomination (1c, 5c, 25c, $1, $5, $25) and a bet of 20, 40, 80, 200 or 400 credits
-- (bet = credits x denomination, so $0.20 to $10,000). Each denomination has its own GRAND pool: it starts at 200,000 credits,
-- grows by 0.7% of the paid spins at that denomination, and pays pool x (credits / 400), so a max bet wins all of it.
create table if not exists public.slot_pools (
  denom numeric primary key,
  pool numeric not null,
  last_amount numeric, last_at timestamptz, last_nick text
);
alter table public.slot_pools enable row level security;
insert into public.slot_pools(denom, pool) select d, d * 200000 from unnest(array[0.01, 0.05, 0.25, 1, 5, 25]::numeric[]) v(d) on conflict do nothing;
create or replace function public._denom(b numeric) returns numeric language sql immutable as $$
  select case when b >= 1000 then 25 when b >= 200 then 5 when b >= 20 then 1 when b >= 5 then 0.25 when b >= 1 then 0.05 else 0.01 end::numeric $$;   -- only for a bet sent without a denomination
create or replace function public._pools() returns jsonb language sql stable security definer set search_path = public, extensions as $$
  select coalesce(jsonb_object_agg(trim_scale(denom)::text, pool), '{}') from public.slot_pools $$;
-- v7.5 machine, multiplier, Pick Bonus and prize tokens
alter table public.slot_state add column if not exists free_mach text not null default 'rush';
alter table public.spins add column if not exists mach text not null default 'rush';
alter table public.spins add column if not exists mult int not null default 1;
create table if not exists public.slot_bonus (      -- a Pick Bonus waiting for its pick; prizes stay on the server
  user_id uuid primary key references public.profiles on delete cascade,
  mach text not null, bet numeric not null, prizes jsonb not null, at timestamptz not null default now()
);
alter table public.slot_bonus enable row level security;
create table if not exists public.slot_picks (      -- finished picks, with every safe shown
  id bigserial primary key, user_id uuid not null references public.profiles on delete cascade,
  mach text not null, bet numeric not null, prizes jsonb not null, pick int not null, at timestamptz not null default now()
);
create index if not exists slot_picks_user on public.slot_picks(user_id, at desc);
alter table public.slot_picks enable row level security;
alter table public.bets add column if not exists free boolean not null default false;
-- Free guess: 3 a day. Guess if BTC's next full minute closes up or down. Nothing at stake; a right guess earns 1 spin.
create table if not exists public.free_guess (
  id      bigserial primary key,
  user_id uuid not null references public.profiles on delete cascade,
  day     date not null,
  minute  timestamptz not null,
  dir     text not null check (dir in ('hi','lo')),
  status  text not null default 'open' check (status in ('open','win','lose','push')),
  o numeric, c numeric,
  at      timestamptz not null default now()
);
create index if not exists free_guess_user on public.free_guess(user_id, at desc);
alter table public.free_guess enable row level security;

drop function if exists public._reel();
drop function if exists public._reel(int);
create or replace function public._reel(reel int, mach text default 'rush') returns int
language plpgsql volatile as $$
declare w int[] := case when mach = 'press' then case when reel in (0, 4) then '{0,11,2,3,5,6,10,10,12,12,13}'::int[] else '{3,11,2,3,5,6,10,10,12,12,13}'::int[] end
                        when mach = 'vault' then case when reel in (0, 4) then '{0,2,2,3,5,6,10,10,12,12,13}'::int[] else '{3,2,2,3,5,6,10,10,12,12,13}'::int[] end
                        when reel in (0, 4) then '{0,3,2,3,6,6,8,8,13,13,13}'::int[] else '{4,3,2,3,6,6,8,8,13,13,13}'::int[] end;
        tot int := (select sum(x) from unnest(w) x); r int; i int;
begin
  r := floor(random() * tot)::int;
  for i in 1 .. 11 loop
    if r < w[i] then return i - 1; end if;
    r := r - w[i];
  end loop;
  return 10;
end $$;

drop function if exists public._slot_line(int, int, int);

-- Hand out spins earned by playing: 3 per level, 2 per new badge, 1 per daily mission, 3 per duel won, 1 per 3 Up/Down wins. At most 20 a day.
create or replace function public._slot_earn(u uuid) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare s record; lv int; bd int; mi int; du int; uw int; ad int; d date := (now() at time zone 'America/Chicago')::date;
begin
  insert into public.slot_state(user_id) values (u) on conflict do nothing;
  select * into s from public.slot_state where user_id = u for update;
  lv := public._plevel(u); bd := jsonb_array_length(public._badges(u));
  mi := (select count(*) from public.mission_claims where user_id = u);
  du := (select count(*) from public.duels where status = 'done' and winner = u);
  uw := (select count(*) from public.bets where user_id = u and status = 'win');
  if s.lvl_paid is null then   -- first visit: start counting from now
    update public.slot_state set lvl_paid = lv, badges_paid = bd, missions_paid = mi, duels_paid = du, udwins_paid = uw where user_id = u; return;
  end if;
  if s.earn_day is distinct from d then s.earn_today := 0; end if;
  ad := greatest(0, lv - s.lvl_paid) * 3 + greatest(0, bd - s.badges_paid) * 2 + greatest(0, mi - s.missions_paid)
      + greatest(0, du - s.duels_paid) * 3 + greatest(0, uw - s.udwins_paid) / 3;
  ad := greatest(0, least(ad, 20 - s.earn_today));
  update public.slot_state set earned = earned + ad, earn_today = s.earn_today + ad, earn_day = d,
    lvl_paid = greatest(lv, s.lvl_paid), badges_paid = greatest(bd, s.badges_paid), missions_paid = greatest(mi, s.missions_paid),
    duels_paid = greatest(du, s.duels_paid), udwins_paid = s.udwins_paid + (greatest(0, uw - s.udwins_paid) / 3) * 3
  where user_id = u;
end $$;

create or replace function public._guess_settle(u uuid) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare g record; bars jsonb; e jsonb;
begin
  for g in select * from public.free_guess where user_id = u and status = 'open' and now() >= minute + interval '75 seconds' for update loop
    if bars is null then bars := public._bars('BTC'); end if;
    select x into e from jsonb_array_elements(bars) x where (x->>0)::bigint = extract(epoch from g.minute)::bigint;
    if e is null then
      if now() > g.minute + interval '10 minutes' then update public.free_guess set status = 'push' where id = g.id; end if;
      continue;
    end if;
    update public.free_guess set o = (e->>1)::numeric, c = (e->>2)::numeric,
      status = case when (e->>2)::numeric = (e->>1)::numeric then 'push'
                    when (g.dir = 'hi') = ((e->>2)::numeric > (e->>1)::numeric) then 'win' else 'lose' end
    where id = g.id;
    if exists (select 1 from public.free_guess where id = g.id and status = 'win') then
      update public.slot_state set earned = earned + 1 where user_id = u;
    end if;
  end loop;
end $$;

create or replace function public.free_guess(dir text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._play(); d date := (now() at time zone 'America/Chicago')::date;
begin
  if dir not in ('hi','lo') then raise exception 'Pick Up or Down'; end if;
  perform public._guess_settle(u);
  if exists (select 1 from public.free_guess where user_id = u and status = 'open') then raise exception 'Your last guess is still running'; end if;
  if (select count(*) from public.free_guess where user_id = u and day = d) >= 3 then raise exception 'No free guesses left today. Back after midnight Central.'; end if;
  insert into public.slot_state(user_id) values (u) on conflict do nothing;
  insert into public.free_guess(user_id, day, minute, dir) values (u, d, date_trunc('minute', now()) + interval '1 minute', dir);
  return public.my_slot();
end $$;

create or replace function public.jackpot_pool() returns jsonb language sql stable security definer set search_path = public, extensions as $$
  select jsonb_build_object('pools', public._pools(), 'pool', (select pool from public.slot_pools where denom = 1),
    'last_amount', l.last_amount, 'last_at', l.last_at, 'last_nick', l.last_nick, 'last_denom', l.denom)
  from (select 1) one left join lateral (select * from public.slot_pools where last_at is not null order by last_at desc limit 1) l on true $$;

create or replace function public.my_slot() returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._play(); s record; d date := (now() at time zone 'America/Chicago')::date; nx int;
begin
  perform public._slot_earn(u); perform public._guess_settle(u);
  select * into s from public.slot_state where user_id = u;
  nx := 3 + least(case when s.daily_day = d - 1 then s.daily_streak else 0 end, 5);
  return jsonb_build_object('free_left', s.free_left, 'free_bet', s.free_bet, 'free_mach', s.free_mach, 'earned', s.earned, 'earned_bet', 25,
    'bonus', (select jsonb_build_object('mach', mach, 'bet', bet) from public.slot_bonus where user_id = u), 'tokens', public._tokens(u),
    'daily_ready', s.daily_day is distinct from d, 'daily_next', nx, 'streak', case when s.daily_day >= d - 1 then s.daily_streak else 0 end,
    'earn_today', case when s.earn_day = d then s.earn_today else 0 end, 'earn_cap', 20,
    'guesses_left', greatest(0, 3 - (select count(*) from public.free_guess where user_id = u and day = d)),
    'guess', (select jsonb_build_object('dir', dir, 'minute', minute, 'status', status, 'o', o, 'c', c) from public.free_guess where user_id = u order by at desc limit 1),
    'pool', (select pool from public.slot_pools where denom = 1), 'pools', public._pools());
end $$;

-- Daily free spins: 3, plus 1 for each day in a row (up to 8). Resets at midnight Central.
create or replace function public.claim_spins() returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._play(); s record; d date := (now() at time zone 'America/Chicago')::date; st int; n int;
begin
  insert into public.slot_state(user_id) values (u) on conflict do nothing;
  select * into s from public.slot_state where user_id = u for update;
  if s.daily_day = d then raise exception 'Already claimed today. Come back after midnight Central.'; end if;
  st := case when s.daily_day = d - 1 then s.daily_streak + 1 else 1 end;
  n := 3 + least(st - 1, 5);
  update public.slot_state set earned = earned + n, daily_day = d, daily_streak = st where user_id = u;
  return jsonb_build_object('added', n, 'streak', st) || public.my_slot();
end $$;

drop function if exists public.spin(numeric);
drop function if exists public.spin(numeric, boolean);
drop function if exists public.spin(numeric, boolean, numeric);
create or replace function public.spin(bet numeric, use_earned boolean default false, den numeric default null, mach text default 'rush') returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._play(); s record; g int[] := '{}'; kind text := 'cash'; i int; r int; sy int; c int; ways int; len int; tm numeric := 0;
        w jsonb := '[]'; k int; fs int := 0; won numeric; left_cash numeric; jpool numeric; jamt numeric := 0; tier text; x float8; dn numeric;
        rows int; mult int := 1; bon boolean := false; pz jsonb; ln text; cv jsonb := null; hs jsonb := null;
        lines text[] := '{11111,22222,00000,33333,01210,21012,12321,32123,01010,10101,12121,21212,23232,32323,00100,11011,22122,33233,11211,22322,01233,32100,00123,33210,01221,32112,10012,23321,01110,32223,10001,23332,12221,21112,00110,33223,02020,31313,13131,20202}';
        pay numeric[];
begin
  insert into public.slot_state(user_id) values (u) on conflict do nothing;
  select * into s from public.slot_state where user_id = u for update;
  if exists (select 1 from public.slot_bonus where user_id = u) then raise exception 'Open your Pick Bonus first'; end if;
  if s.free_left > 0 then kind := 'free'; bet := s.free_bet; mach := s.free_mach;
  elsif use_earned then
    if s.earned < 1 then raise exception 'No earned spins left'; end if;
    kind := 'earned'; bet := 25; den := 1;
  else
    if den is not null and (den not in (0.01, 0.05, 0.25, 1, 5, 25) or round(bet / den, 6) not in (20, 40, 80, 200, 400)) then raise exception 'Pick a denomination and a bet of 20, 40, 80, 200 or 400 credits'; end if;
    if bet is null or bet < 0.2 then raise exception 'Minimum bet is $0.20'; end if;
    if bet > 10000 then raise exception 'Maximum bet is $10,000'; end if;
    bet := round(bet, 2);
    perform 1 from public.profiles where id = u and cash >= bet for update;
    if not found then raise exception 'Not enough cash'; end if;
  end if;
  if mach is null or mach not in ('rush', 'vault', 'press') then mach := 'rush'; end if;
  rows := case when mach = 'vault' then 4 else 3 end;
  pay := case when mach = 'press' then '{0,0,1.5,7.5,37.5,1.2,4.5,15,1,3,10,0.75,2.5,7.5,0.4,1,3.5,0.4,1,3.5,0.3,0.8,2.5,0.25,0.75,2.5,0.25,0.75,2.5}'::numeric[]
              when mach = 'vault' then '{0,0,1.5,7.5,37.5,1.25,5,20,1,3,12.5,0.75,2.5,10,0.5,1.25,5,0.5,1.25,5,0.3,1,3.75,0.3,1,3.75,0.25,0.75,3}'::numeric[]
              else '{0,0,1,5,25,0.8,3,10,0.6,2,6,0.5,1.5,5,0.25,0.6,2,0.25,0.6,2,0.2,0.5,1.5,0.2,0.5,1.5,0.2,0.5,1.5}'::numeric[] end;
  for r in 0 .. 4 loop for i in 1 .. rows loop g := g || public._reel(r, mach); end loop; end loop;   -- g[reel*rows + row + 1]
  if mach = 'vault' then   -- 40 paylines
    for i in 1 .. 40 loop
      ln := lines[i]; sy := g[substr(ln, 1, 1)::int + 1]; len := 1;
      continue when sy < 2;
      for r in 1 .. 4 loop
        c := g[r*rows + substr(ln, r + 1, 1)::int + 1];
        exit when c <> sy and c <> 0;
        len := len + 1;
      end loop;
      if len >= 3 then
        tm := tm + pay[(sy - 2) * 3 + len];
        w := w || jsonb_build_object('l', i - 1, 's', sy, 'n', len, 'm', pay[(sy - 2) * 3 + len]);
      end if;
    end loop;
  else
  for sy in 2 .. 10 loop
    ways := 1; len := 0;
    for r in 0 .. 4 loop
      c := (select count(*) from unnest(g[r*rows+1 : r*rows+rows]) v(z) where z = sy or (z = 0 and r > 0));
      exit when c = 0;
      ways := ways * c; len := len + 1;
    end loop;
    if len >= 3 then
      tm := tm + ways * pay[(sy - 2) * 3 + len];
      w := w || jsonb_build_object('s', sy, 'n', len, 'ways', ways, 'm', ways * pay[(sy - 2) * 3 + len]);
    end if;
  end loop;
  end if;
  if kind = 'free' then   -- every free spin rolls a multiplier
    x := random();
    mult := case when mach = 'vault' then case when x < 0.4 then 1 when x < 0.7 then 2 when x < 0.9 then 3 else 4 end
                 else case when x < 0.87 then 1 when x < 0.97 then 2 else 3 end end;
    tm := tm * mult;
  end if;
  k := (select count(*) from unnest(g) v(z) where z = 1);
  if k >= 3 and mach <> 'press' then fs := case when kind = 'free' and mach = 'vault' then 5 else 8 end; end if;
  dn := coalesce(den, public._denom(bet));
  select j.pool into jpool from public.slot_pools j where j.denom = dn for update;
  if kind = 'cash' then jpool := jpool + bet * 0.007; end if;
  if mach = 'press' then   -- every coin carries a value; 6 or more start Hold & Spin, played out here on the server
    select jsonb_agg(case when z = 1 then public._coinv() end order by n) into cv from unnest(g) with ordinality v(z, n);
    if k >= 6 then
      hs := public._press_feature(g, cv);
      tm := tm + (hs->>'x')::numeric;
      if (hs->>'full')::boolean then   -- filled the screen: the GRAND (shared with the other machines)
        jamt := jamt + round(jpool * least(1, bet / (dn * 400)), 2);
        update public.slot_pools set last_amount = round(jpool * least(1, bet / (dn * 400)), 2), last_at = now(), last_nick = (select nickname from public.profiles where id = u) where denom = dn;
        jpool := dn * 200000;
      end if;
    end if;
  end if;
  if kind <> 'free' then
    x := random();
    tier := case when x < 1 / 150000.0 then 'GRAND' when x < 1 / 150000.0 + 1 / 20000.0 then 'MAJOR'
                 when x < 1 / 150000.0 + 1 / 20000.0 + 1 / 1500.0 then 'MINOR' when x < 1 / 150000.0 + 1 / 20000.0 + 1 / 1500.0 + 1 / 150.0 then 'MINI' end;
    if tier = 'GRAND' and mach = 'press' then tier := null; end if;   -- Coin Press pays its GRAND only for a full screen
    if tier = 'GRAND' then   -- shared by both machines: whoever hits it resets it for everyone
      jamt := round(jpool * least(1, bet / (dn * 400)), 2); jpool := dn * 200000;
      update public.slot_pools set last_amount = jamt, last_at = now(), last_nick = (select nickname from public.profiles where id = u) where denom = dn;
    elsif tier is not null then jamt := jamt + bet * case tier when 'MAJOR' then 100 when 'MINOR' then 20 else 5 end;
    end if;
    -- Pick Bonus: the 12 prizes are shuffled here, before the player picks
    if random() < (case when mach = 'vault' then 1 / 250.0 else 1 / 275.0 end) then
      bon := true;
      select jsonb_agg(p order by random()) into pz from jsonb_array_elements(
        '[{"k":"cash","x":2},{"k":"cash","x":3},{"k":"cash","x":4},{"k":"cash","x":5},{"k":"cash","x":6},{"k":"cash","x":8},{"k":"cash","x":10},{"k":"cash","x":15},{"k":"mini","x":5},{"k":"minor","x":20},{"k":"bet","x":10},{"k":"stock","x":10}]'::jsonb) p;
      insert into public.slot_bonus(user_id, mach, bet, prizes) values (u, mach, bet, pz);
    end if;
  end if;
  update public.slot_pools set pool = greatest(dn * 200000, round(jpool, 2)) where denom = dn;   -- never under 200,000 credits
  won := round(bet * tm, 2) + jamt;
  update public.profiles set cash = cash - (case when kind = 'cash' then bet else 0 end) + won where id = u returning cash into left_cash;
  update public.slot_state set
    free_left = case when kind = 'free' then free_left - 1 else free_left end + fs,
    free_bet = case when fs > 0 and kind <> 'free' then bet else free_bet end,
    free_mach = case when fs > 0 and kind <> 'free' then mach else free_mach end,
    earned = earned - (kind = 'earned')::int
  where user_id = u returning * into s;
  insert into public.spins(user_id, bet, reels, pay, kind, mach, mult) values (u, bet, g, won, kind, mach, mult);
  return jsonb_build_object('grid', to_jsonb(g), 'wins', w, 'coins', k, 'free_add', fs, 'kind', kind, 'bet', bet, 'jackpot', jamt, 'tier', tier, 'mach', mach, 'mult', mult, 'bonus', bon, 'cv', cv, 'hs', hs,
    'pool', greatest(dn * 200000, round(jpool, 2)), 'denom', dn, 'pools', public._pools(), 'pay', won, 'cash', left_cash, 'free_left', s.free_left, 'free_bet', s.free_bet, 'free_mach', s.free_mach, 'earned', s.earned);
end $$;

-- Coin Press (v7.6, third machine, hold and spin). 5 reels x 3 rows, 243 ways. Symbol 1 is a cash coin that carries a value.
-- 6 or more coins start Hold & Spin: the coins lock, you get 3 respins, and every new coin (5% per empty spot) puts you back to 3.
-- A Press Up (0.8% per empty spot, up to 3 times) doubles every locked cash coin. Fill all 15 spots to win the GRAND.
-- Coin values x bet: 0.5 (20), 1 (30), 2 (22), 3 (12), 5 (8), 10 (4), 15 (1.5), MINI 5x (3), MINOR 20x (1), MAJOR 100x (0.25).
-- Weights reels 1/5 = 0,11,2,3,5,6,10,10,12,12,13; reels 2-4 wild 3. Pays x total bet: Bitcoin 1.5/7.5/37.5, Ether 1.2/4.5/15, gold 1/3/10,
-- cash 0.75/2.5/7.5, A and K 0.4/1/3.5, Q 0.3/0.8/2.5, J and 10 0.25/0.75/2.5. No free spins; random MINI/MINOR/MAJOR and the Pick Bonus as usual,
-- the GRAND only by filling the screen. Payback 94.9%: ways 60.2%, Hold & Spin 25.5% (1 in 127, simulated), GRAND fill ~1.1%, jackpots 5.17%, pick 2.97%.
create or replace function public._coinv() returns jsonb language plpgsql volatile as $$
declare x float8 := random() * 101.75;
begin
  if x < 20 then return '0.5'; end if; x := x - 20;
  if x < 30 then return '1'; end if; x := x - 30;
  if x < 22 then return '2'; end if; x := x - 22;
  if x < 12 then return '3'; end if; x := x - 12;
  if x < 8 then return '5'; end if; x := x - 8;
  if x < 4 then return '10'; end if; x := x - 4;
  if x < 1.5 then return '15'; end if; x := x - 1.5;
  if x < 3 then return '"MINI"'; end if; x := x - 3;
  if x < 1 then return '"MINOR"'; end if;
  return '"MAJOR"';
end $$;
create or replace function public._press_feature(g int[], cv jsonb) returns jsonb
language plpgsql volatile as $$
declare val jsonb[] := array_fill(null::jsonb, array[15]); lv int[] := array_fill(0, array[15]); i int; j int; left_n int := 3; ups int := 0;
        newc boolean; nl jsonb; up int; steps jsonb := '[]'; st jsonb := '[]'; r float8; tot numeric := 0; isfull boolean;
begin
  for i in 1 .. 15 loop if g[i] = 1 then val[i] := cv -> (i - 1); st := st || jsonb_build_object('i', i - 1, 'v', val[i]); end if; end loop;
  while left_n > 0 loop
    newc := false; nl := '[]'; up := 0;
    for i in 1 .. 15 loop
      if val[i] is null then
        r := random();
        if r < 0.05 then val[i] := public._coinv(); newc := true; nl := nl || jsonb_build_object('i', i - 1, 'v', val[i]);
        elsif r < 0.058 and ups < 3 then
          ups := ups + 1; up := up + 1; newc := true;
          for j in 1 .. 15 loop if val[j] is not null and jsonb_typeof(val[j]) = 'number' then lv[j] := least(3, lv[j] + 1); end if; end loop;
        end if;
      end if;
    end loop;
    left_n := case when newc then 3 else left_n - 1 end;
    isfull := (select count(*) from unnest(val) z where z is not null) = 15;
    steps := steps || jsonb_build_object('n', nl, 'up', up, 'left', case when isfull then 0 else left_n end);
    exit when isfull;
  end loop;
  for i in 1 .. 15 loop
    if val[i] is not null then
      tot := tot + case when jsonb_typeof(val[i]) = 'string' then case val[i] #>> '{}' when 'MAJOR' then 100 when 'MINOR' then 20 else 5 end
                        else (val[i] #>> '{}')::numeric * power(2, lv[i]) end;
    end if;
  end loop;
  return jsonb_build_object('start', st, 'steps', steps, 'x', tot, 'full', isfull);
end $$;

-- Pick Bonus: pick 1 of 12 safes (0-11). Every safe is shown after, so the pick is real.
create or replace function public.slot_pick(idx int) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._play(); b record; p jsonb; v numeric; tok numeric := 0; cashv numeric := 0; left_cash numeric;
begin
  select * into b from public.slot_bonus where user_id = u for update;
  if not found then raise exception 'No Pick Bonus waiting'; end if;
  if idx is null or idx < 0 or idx > 11 then raise exception 'Pick a safe'; end if;
  p := b.prizes -> idx; v := round(b.bet * (p->>'x')::numeric, 2);
  if p->>'k' in ('bet', 'stock') then
    tok := least(5000, v); cashv := v - tok;   -- up to $5,000 as the prize, the rest as cash
    insert into public.slot_tokens(user_id, kind, amount) values (u, p->>'k', tok);
  else cashv := v;
  end if;
  update public.profiles set cash = cash + cashv where id = u returning cash into left_cash;
  delete from public.slot_bonus where user_id = u;
  insert into public.slot_picks(user_id, mach, bet, prizes, pick) values (u, b.mach, b.bet, b.prizes, idx);
  insert into public.spins(user_id, bet, reels, pay, kind, mach) values (u, b.bet, '{}', v, 'pick', b.mach);
  return jsonb_build_object('pick', idx, 'prizes', b.prizes, 'bet', b.bet, 'value', v, 'token', tok, 'cash_won', cashv, 'kind', p->>'k', 'cash', left_cash,
    'tokens', public._tokens(u));
end $$;

create or replace function public._tokens(u uuid) returns jsonb language sql stable security definer set search_path = public, extensions as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'kind', kind, 'amount', amount, 'at', at) order by at), '[]')
  from public.slot_tokens where user_id = u and status = 'ready' $$;

-- Use a prize. A free bet goes on the current 15 min round of any coin or stock: it can't be sold early or refunded.
-- Free stock buys that much of any coin or stock, and it's yours to sell any time.
create or replace function public.use_token(tok_id bigint, s text, dir text default null) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._play(); t record; r jsonb;
begin
  select * into t from public.slot_tokens where id = tok_id and user_id = u and status = 'ready' for update;
  if not found then raise exception 'That prize was already used'; end if;
  if not exists (select 1 from public.markets where sym = s) then raise exception 'Pick a coin or stock'; end if;
  update public.profiles set cash = cash + t.amount where id = u;
  if t.kind = 'bet' then
    if dir not in ('hi', 'lo') then raise exception 'Pick Up or Down'; end if;
    r := public.place_bet(s, dir, t.amount, 900);
    update public.bets set free = true where id = (r->>'id')::bigint;
  else
    r := public.buy(s, t.amount);
  end if;
  update public.slot_tokens set status = 'used', used_at = now(), used_on = s || coalesce(' ' || dir, '') where id = t.id;
  return r || jsonb_build_object('kind', t.kind, 'amount', t.amount, 'cash', (select cash from public.profiles where id = u), 'tokens', public._tokens(u));
end $$;

-- Buy Bonus (JZ, v7.8): pay a price, picked at the player's own denomination and bet, to start a bonus right away.
-- Market Rush / Vault Rush: 8 free spins at that bet. Coin Press: Hold & Spin with 6 coins. what = 'pick' buys the shared Pick Bonus on any machine.
-- Prices keep about 95% payback.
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
-- price as a multiple of the bet: (expected bonus value) / 0.95
create or replace function public._buyx(mach text) returns numeric language sql immutable as $$
  select case mach when 'rush' then 8.2 when 'vault' then 12.4 when 'pick' then 8.6 else 36 end::numeric $$;

revoke all on function public._coinv(), public._press_feature(int[], jsonb), public._reel(int, text), public._slot_earn(uuid), public._guess_settle(uuid), public._tokens(uuid) from public, anon, authenticated;
grant execute on function public.buy_bonus(numeric, numeric, text, text), public.spin(numeric, boolean, numeric, text), public.my_slot(), public.claim_spins(), public.free_guess(text), public.slot_pick(int), public.use_token(bigint, text, text) to authenticated;
revoke execute on function public.spin(numeric, boolean, numeric, text), public.my_slot(), public.claim_spins(), public.free_guess(text), public.slot_pick(int), public.use_token(bigint, text, text) from anon, public;
grant execute on function public.jackpot_pool() to anon, authenticated;
revoke execute on function public._pools() from public, anon, authenticated;

------------------------------------------------------------------
-- Owner tools. Only players with is_admin = true can use these.
-- Admins and hidden players never appear on leaderboards.
------------------------------------------------------------------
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
grant execute on function public.admin_cash(numeric, numeric) to authenticated;
revoke execute on function public.admin_cash(numeric, numeric) from anon, public;

-- Owner tools for other players: find, give or remove money, suspend for a while, ban. All undoable; nothing is deleted.
create or replace function public._owner() returns uuid
language plpgsql stable security definer set search_path = public, extensions as $$
declare u uuid := public._me();
begin
  if not coalesce((select is_admin from public.profiles where id = u), false) then raise exception 'Owner only'; end if;
  return u;
end $$;
-- Administrators (v7.5.2): players the owner trusts with the player tools in the admin panel.
-- Nothing shows on their name. They can change their own money (JZ), but not the owner or other administrators,
-- and only the owner can make someone an administrator, give the Tester badge or see player counts.
alter table public.profiles add column if not exists admin_role boolean not null default false;
create or replace function public._staff() returns uuid
language plpgsql stable security definer set search_path = public, extensions as $$
declare u uuid := public._me();
begin
  if not coalesce((select is_admin or admin_role from public.profiles where id = u), false) then raise exception 'Admins only'; end if;
  return u;
end $$;
create or replace function public._target_player(nick text) returns uuid
language plpgsql stable security definer set search_path = public, extensions as $$
declare t uuid; me_owner boolean := coalesce((select is_admin from public.profiles where id = public._me()), false);
begin
  select id into t from public.profiles where lower(nickname::text) = lower(trim(nick));
  if t is null then raise exception 'No player called %', nick; end if;
  if (select is_admin from public.profiles where id = t) then raise exception 'That is an owner account'; end if;
  if not me_owner and (select admin_role from public.profiles where id = t) then raise exception 'Only the owner can change an administrator'; end if;
  return t;
end $$;
create or replace function public.admin_role(nick text, give boolean) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare t uuid;
begin
  perform public._owner(); t := public._target_player(nick);
  update public.profiles set admin_role = coalesce(give, false) where id = t;
  return jsonb_build_object('nickname', nick, 'admin', coalesce(give, false));
end $$;
grant execute on function public.admin_role(text, boolean) to authenticated;
revoke execute on function public.admin_role(text, boolean) from anon, public;
create or replace function public.admin_players(q text default '') returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
begin
  perform public._staff();
  return coalesce((select jsonb_agg(x order by x->>'nickname') from (
    select jsonb_build_object('nickname', p.nickname::text, 'cash', p.cash, 'value', round(v.value, 2), 'banned', p.banned, 'tester', p.tester, 'admin', p.admin_role,
             'suspended_until', case when p.suspended_until > now() then p.suspended_until end, 'last_seen', p.last_seen, 'since', p.created_at) x
    from public.profiles p join public._values() v on v.id = p.id
    where not p.is_admin and (coalesce(q, '') = '' or p.nickname::text ilike '%' || q || '%')
    order by p.last_seen desc nulls last limit 30) z), '[]');
end $$;
create or replace function public.admin_player_cash(nick text, amount numeric) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare t uuid; c numeric;
begin
  perform public._staff(); t := public._target_player(nick);
  if amount is null or amount = 0 or abs(amount) > 1000000000 then raise exception 'Pick an amount up to $1,000,000,000'; end if;
  update public.profiles set cash = greatest(0, round(cash + amount, 2)) where id = t returning cash into c;
  return jsonb_build_object('nickname', nick, 'cash', c);
end $$;
create or replace function public.admin_suspend(nick text, hours numeric) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare t uuid; un timestamptz;
begin
  perform public._staff(); t := public._target_player(nick);
  if hours is null or hours < 0 or hours > 24 * 365 then raise exception 'Pick 0 to 8760 hours'; end if;
  un := case when hours = 0 then null else now() + make_interval(secs => (hours * 3600)::double precision) end;
  update public.profiles set suspended_until = un where id = t;
  return jsonb_build_object('nickname', nick, 'suspended_until', un);
end $$;
-- Tester badge (v7.3.5): only the owner can give or take it, from the admin menu.
alter table public.profiles add column if not exists tester boolean not null default false;
create or replace function public.admin_tester(nick text, give boolean) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare t uuid;
begin
  perform public._owner(); t := public._target_player(nick);   -- owner only, also for administrators (JZ)
  update public.profiles set tester = coalesce(give, false) where id = t;
  return jsonb_build_object('nickname', nick, 'tester', coalesce(give, false));
end $$;
grant execute on function public.admin_tester(text, boolean) to authenticated;
revoke execute on function public.admin_tester(text, boolean) from anon, public;
create or replace function public.admin_ban(nick text, ban boolean) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare t uuid;
begin
  perform public._staff(); t := public._target_player(nick);
  update public.profiles set banned = coalesce(ban, false) where id = t;
  return jsonb_build_object('nickname', nick, 'banned', coalesce(ban, false));
end $$;
revoke execute on function public._owner(), public._staff(), public._target_player(text) from public, anon, authenticated;

-- v7.5 owner stats: players online now (guests too, by a random id per device), peak players, registered players.
-- Every open game pings presence() once a minute while it's on screen. Online = pinged in the last 2 minutes.
create table if not exists public.presence (
  dev text primary key, user_id uuid, at timestamptz not null default now()
);
alter table public.presence enable row level security;
create table if not exists public.peak_players (
  day date primary key, peak int not null default 0, at timestamptz
);
alter table public.peak_players enable row level security;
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
create or replace function public.admin_stats() returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._owner(); d date := (now() at time zone 'America/Chicago')::date; lv int; lm int;
begin
  lv := (select count(*) from public.presence where at > now() - interval '2 minutes');
  lm := (select count(distinct user_id) from public.presence where at > now() - interval '2 minutes' and user_id is not null);
  return jsonb_build_object('live', lv, 'live_members', lm, 'live_guests', lv - lm,
    'peak_today', coalesce((select peak from public.peak_players where day = d), 0),
    'peak_all', coalesce((select max(peak) from public.peak_players), 0),
    'peak_all_at', (select at from public.peak_players order by peak desc, at limit 1),
    'registered', (select count(*) from public.profiles where nickname is not null),
    'new_today', (select count(*) from public.profiles where nickname is not null and (created_at at time zone 'America/Chicago')::date = d),
    'active_today', (select count(*) from public.profiles where (last_seen at time zone 'America/Chicago')::date = d),
    'banned', (select count(*) from public.profiles where banned));
end $$;
grant execute on function public.presence(text) to anon, authenticated;
grant execute on function public.admin_stats() to authenticated;
revoke execute on function public.admin_stats() from anon, public;
grant execute on function public.admin_players(text), public.admin_player_cash(text, numeric), public.admin_suspend(text, numeric), public.admin_ban(text, boolean) to authenticated;
revoke execute on function public.admin_players(text), public.admin_player_cash(text, numeric), public.admin_suspend(text, numeric), public.admin_ban(text, boolean) from anon, public;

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
declare u uuid := public._play(); o uuid := public._pid(nick); st text;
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
  ('DAL','Dallas',32.78,-96.80,'America/Chicago'), ('DEN','Denver',39.74,-104.99,'America/Denver'),
  ('ATL','Atlanta',33.75,-84.39,'America/New_York'), ('BOS','Boston',42.36,-71.06,'America/New_York'),
  ('SEA','Seattle',47.61,-122.33,'America/Los_Angeles'), ('PHX','Phoenix',33.45,-112.07,'America/Phoenix'),
  ('HOU','Houston',29.76,-95.37,'America/Chicago'), ('PHL','Philadelphia',39.95,-75.17,'America/New_York'),
  ('SFO','San Francisco',37.77,-122.42,'America/Los_Angeles'), ('MSP','Minneapolis',44.98,-93.27,'America/Chicago'),
  ('DET','Detroit',42.33,-83.05,'America/Detroit'), ('STL','St. Louis',38.63,-90.20,'America/Chicago'),
  ('MCI','Kansas City',39.10,-94.58,'America/Chicago'), ('MSY','New Orleans',29.95,-90.07,'America/Chicago'),
  ('LAS','Las Vegas',36.17,-115.14,'America/Los_Angeles'), ('SLC','Salt Lake City',40.76,-111.89,'America/Denver'),
  ('PDX','Portland',45.52,-122.68,'America/Los_Angeles'), ('DCA','Washington DC',38.91,-77.04,'America/New_York'),
  ('BNA','Nashville',36.16,-86.78,'America/Chicago'), ('BUF','Buffalo',42.89,-78.88,'America/New_York'),
  ('ANC','Anchorage',61.22,-149.90,'America/Anchorage'), ('HNL','Honolulu',21.31,-157.86,'Pacific/Honolulu'),
  ('MSN','Madison',43.07,-89.40,'America/Chicago') $$;

-- One Open-Meteo call covers every city (cached 15 minutes; an older copy is used if the service is busy)
create or replace function public._wxall() returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare d jsonb; old jsonb; url text;
begin
  select f.data into d from public.feed_cache f where f.k = 'wxall' and f.at > now() - interval '15 minutes';
  if d is not null then return d; end if;
  select f.data into old from public.feed_cache f where f.k = 'wxall' and f.at > now() - interval '6 hours';
  select 'https://api.open-meteo.com/v1/forecast?latitude=' || string_agg(lat::text, ',' order by n) || '&longitude=' || string_agg(lon::text, ',' order by n) ||
         '&hourly=temperature_2m&daily=temperature_2m_min,precipitation_probability_max,rain_sum,snowfall_sum,wind_gusts_10m_max' ||
         '&temperature_unit=fahrenheit&wind_speed_unit=mph&precipitation_unit=inch&timezone=auto&forecast_days=3'
    into url from public._cities() with ordinality as x(code, name, lat, lon, tz, n);
  begin
    d := public._get(url);
  exception when others then return old;
  end;
  if jsonb_typeof(d) = 'object' then d := jsonb_build_array(d); end if;
  if jsonb_typeof(d) <> 'array' then return old; end if;
  insert into public.feed_cache as f (k, data, at) values ('wxall', d, now()) on conflict (k) do update set data = excluded.data, at = excluded.at;
  return d;
end $$;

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
-- v7.1 leagues. per = periods, len = seconds per period (clock counts down; soccer's counts up), sig = spread of the final margin,
-- tsd = spread of the final total, lines = spread and total markets offered. Soccer ids are LEAGUE~ID and have a draw.
create or replace function public._sp(kind text) returns jsonb language sql immutable as $$ select (case kind
  when 'nfl' then '{"path":"football/nfl","q":"","per":4,"len":900,"sig":13.5,"tsd":13,"lines":true}'
  when 'nba' then '{"path":"basketball/nba","q":"","per":4,"len":720,"sig":12,"tsd":18,"lines":true}'
  when 'cfb' then '{"path":"football/college-football","q":"&groups=80","per":4,"len":900,"sig":15,"tsd":14,"lines":true}'
  when 'cbb' then '{"path":"basketball/mens-college-basketball","q":"&groups=50","per":2,"len":1200,"sig":11,"tsd":15,"lines":true}'
  when 'nhl' then '{"path":"hockey/nhl","q":"","per":3,"len":1200,"sig":2.3,"lines":false}'
  when 'mlb' then '{"path":"baseball/mlb","q":"","per":9,"inn":true,"sig":4.2,"lines":false}'
  when 'soc' then '{"path":"soccer","q":"","per":2,"up":true,"len":2700,"sig":1.6,"lines":false}'
  end)::jsonb $$;

create or replace function public._game(kind text, mdate text, gid text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare d jsonb; e jsonb; c jsonb; h jsonb; a jsonb; o jsonb; sp jsonb := public._sp(kind); path text; id text := gid;
begin
  if sp is null or mdate !~ '^[0-9]{8}$' then return null; end if;
  path := sp->>'path';
  if kind = 'soc' then
    if split_part(gid, '~', 1) not in ('eng.1','esp.1','ita.1','ger.1','fra.1','usa.1','mex.1') then return null; end if;
    path := 'soccer/' || split_part(gid, '~', 1); id := split_part(gid, '~', 2);
  end if;
  d := public._cached(kind || ':' || path || ':' || mdate, 'https://site.api.espn.com/apis/site/v2/sports/' || path || '/scoreboard?dates=' || mdate || (sp->>'q'), 15);
  select x into e from jsonb_array_elements(d->'events') x where x->>'id' = id;
  if e is null then return null; end if;
  c := e->'competitions'->0;
  o := c->'odds'->0;
  select x into h from jsonb_array_elements(c->'competitors') x where x->>'homeAway' = 'home';
  select x into a from jsonb_array_elements(c->'competitors') x where x->>'homeAway' = 'away';
  return jsonb_build_object('state', e->'status'->'type'->>'state', 'name', e->'status'->'type'->>'name',
    'period', coalesce((e->'status'->>'period')::int, 0), 'clock', coalesce((e->'status'->>'clock')::numeric, 0),
    'wp', c->'situation'->'lastPlay'->'probability'->'homeWinPercentage',
    'mlh', nullif(replace(o->'moneyline'->'home'->'close'->>'odds', '+', ''), ''), 'mla', nullif(replace(o->'moneyline'->'away'->'close'->>'odds', '+', ''), ''),
    'mld', nullif(replace(o->'drawOdds'->>'moneyLine', '+', ''), ''),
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
  if not coalesce((public._sp(kind)->>'lines')::boolean, false) then return null; end if;
  d := public._cached('sum:' || gid, 'https://site.api.espn.com/apis/site/v2/sports/' || (public._sp(kind)->>'path') || '/summary?event=' || gid, 300);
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
declare sp jsonb := public._sp(kind); q float8 := coalesce((sp->>'len')::float8, 900); np int := coalesce((sp->>'per')::int, 4);
        per int := (g->>'period')::int; clk float8 := (g->>'clock')::float8; r float8;
begin
  if g->>'state' <> 'in' then return 1; end if;
  if (sp->>'inn')::boolean then r := (np - per + 0.5) / np;
  elsif (sp->>'up')::boolean then r := (np * q - clk) / (np * q);
  else r := case when per <= np then ((np - per) * q + clk) / (np * q) else clk / (np * q) end; end if;
  return greatest(0.008, least(1, r));
end $$;

-- Chance the home team wins: ESPN's live win probability during the game,
-- the sportsbook moneyline (with the house edge taken out) before it, team records if neither is there
create or replace function public._home_p(kind text, g jsonb) returns float8
language plpgsql immutable as $$
declare a float8 := public._recp(g->'home'->>'rec'); b float8 := public._recp(g->'away'->>'rec');
        sig float8 := coalesce((public._sp(kind)->>'sig')::float8, 12); qh float8 := public._ml(g->>'mlh'); qa float8 := public._ml(g->>'mla');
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

-- Soccer: chance of home win, draw, away win. Sportsbook odds (house edge removed) before the game;
-- during it, goals still to come are counted as Poisson from the pre-game strengths and the time left.
create or replace function public._soc_p(g jsonb) returns float8[]
language plpgsql immutable as $$
declare qh float8 := public._ml(g->>'mlh'); qd float8 := public._ml(g->>'mld'); qa float8 := public._ml(g->>'mla');
        ph float8 := 0.44; pd float8 := 0.27; pa float8 := 0.29; n float8; tot float8; lh float8; la float8; r float8; m int; i int; j int; pi float8; pj float8;
        h float8 := 0; d float8 := 0; a float8 := 0;
begin
  m := (g->'home'->>'score')::int - (g->'away'->>'score')::int;
  if g->>'state' = 'post' then return case when m > 0 then array[1,0,0]::float8[] when m < 0 then array[0,0,1]::float8[] else array[0,1,0]::float8[] end; end if;
  if qh is not null and qd is not null and qa is not null then n := qh + qd + qa; ph := qh / n; pd := qd / n; pa := qa / n; end if;
  if g->>'state' <> 'in' then return array[ph, pd, pa]; end if;
  tot := coalesce((g->>'ou')::float8, 2.6); r := public._rem('soc', g);
  lh := greatest(0.15, tot / 2 + 0.8 * (ph - pa)) * r; la := greatest(0.15, tot / 2 - 0.8 * (ph - pa)) * r;
  for i in 0 .. 10 loop
    pi := exp(-lh) * power(lh, i) / factorial(i)::float8;
    for j in 0 .. 10 loop
      pj := exp(-la) * power(la, j) / factorial(j)::float8;
      if m + i - j > 0 then h := h + pi * pj; elsif m + i - j = 0 then d := d + pi * pj; else a := a + pi * pj; end if;
    end loop;
  end loop;
  n := h + d + a;
  return array[h / n, d / n, a / n];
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
    sd := coalesce((public._sp(kind)->>'sig')::float8, 12) * sqrt(r);
    -- during the game, the final margin the win chance points to (so spreads agree with the win price)
    if g->>'state' = 'in' and jsonb_typeof(g->'wp') = 'number' then
      mu := mu + case when fav_home then 1 else -1 end * (public._probit((g->>'wp')::float8) * sd - (hs - aw));
      return public._ncdf((mu - line) / sd);
    end if;
    return public._ncdf((mu + line * r - line) / sd);
  end if;
  mu := hs + aw;
  if g->>'state' = 'post' then return case when mu > line then 1 when mu < line then 0 else 0.5 end; end if;
  sd := coalesce((public._sp(kind)->>'tsd')::float8, 15) * sqrt(r);
  return public._ncdf((mu + line * r - line) / sd);
end $$;

-- Weather for one city on one local day: high so far, forecast high for the rest of it, hours left in it
drop function if exists public._wx(text);
create or replace function public._wx(city text, wday date) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare c record; d jsonb; loc timestamp; obs numeric; fc numeric; cur numeric; i int; t timestamp; v numeric; di int;
begin
  select x.*, n into c from public._cities() with ordinality as x(code, name, lat, lon, tz, n) where x.code = city;
  if not found then return null; end if;
  d := public._wxall() -> (c.n::int - 1);
  if d is null then return null; end if;
  loc := now() at time zone c.tz;
  for i in 0 .. coalesce(jsonb_array_length(d->'daily'->'time'), 0) - 1 loop
    if (d->'daily'->'time'->>i)::date = wday then di := i; end if;
  end loop;
  for i in 0 .. jsonb_array_length(d->'hourly'->'time') - 1 loop
    t := (d->'hourly'->'time'->>i)::timestamp; v := (d->'hourly'->'temperature_2m'->>i)::numeric;
    if v is null then continue; end if;
    if t <= loc then cur := v; end if;
    if t::date <> wday then continue; end if;
    if t <= loc then obs := greatest(coalesce(obs, v), v); else fc := greatest(coalesce(fc, v), v); end if;
  end loop;
  return jsonb_build_object('city', c.code, 'name', c.name, 'day', wday, 'obs', obs, 'fc', fc, 'now', cur, 'today', loc::date = wday, 'ahead', wday > loc::date,
    'local_hour', extract(hour from loc), 'hours_left', greatest(0, extract(epoch from (wday + 1) - loc) / 3600),
    'lo', d->'daily'->'temperature_2m_min'->di, 'rp', d->'daily'->'precipitation_probability_max'->di, 'rain', d->'daily'->'rain_sum'->di,
    'snow', d->'daily'->'snowfall_sum'->di, 'gust', d->'daily'->'wind_gusts_10m_max'->di);
end $$;

create or replace function public._wx_p(w jsonb, line int) returns float8
language plpgsql immutable as $$
declare obs float8 := (w->>'obs')::float8; fc float8 := (w->>'fc')::float8; hl float8 := (w->>'hours_left')::float8;
begin
  if obs is not null and obs > line then return 1; end if;
  if hl <= 0 or (fc is null and obs is null) then return 0; end if;
  return public._ncdf((greatest(coalesce(fc, obs), coalesce(obs, fc)) - line - 0.5) / (1 + 2.5 * sqrt(least(hl, 48) / 24)));
end $$;

-- Low, rain, snow and wind markets: chance that Yes wins. They are offered 1 and 2 days ahead and close when the day starts there,
-- so nothing about the day is known yet when bets close. Rain and snow prices lean on the forecast's chance of rain, which is rougher.
create or replace function public._wx_p2(w jsonb, typ text, line int) returns float8
language plpgsql immutable as $$
declare hl float8 := greatest(1, least((w->>'hours_left')::float8, 72)); lo float8 := (w->>'lo')::float8; rp float8 := coalesce((w->>'rp')::float8, 0) / 100;
        sn float8 := coalesce((w->>'snow')::float8, 0); gu float8 := (w->>'gust')::float8; p float8;
begin
  if typ = 'LO' then if lo is null then return null; end if; p := public._ncdf((line - 0.5 - lo) / (1 + 2.5 * sqrt(hl / 24)));
  elsif typ = 'WIND' then if gu is null then return null; end if; p := public._ncdf((gu - line) / (4 + 3 * sqrt(hl / 24)));
  elsif typ = 'RAIN' then p := rp * case when sn >= 0.1 then 0.6 else 1 end;
  elsif typ = 'SNOW' then p := rp * case when sn >= 0.5 then 0.9 when sn >= 0.1 then 0.75 when sn > 0 then 0.4 else 0.1 end;
  else return null; end if;
  return least(0.97, greatest(0.03, p));
end $$;

-- A weather market takes bets until 3 PM local time on its day
create or replace function public._wx_open(w jsonb) returns boolean
language sql immutable as $$ select not (w->>'today')::boolean or (w->>'local_hour')::int < 15 $$;

-- Weather markets for today and tomorrow. The line is the forecast high, fixed the first time the day is shown.
-- Today's market is only offered if its line was set before 10 AM local (so the answer is not already known).
create or replace function public.weather_markets() returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare c record; w jsonb; lnv int; dd date; acc jsonb := '[]'; ty text;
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
    for dd in select (now() at time zone c.tz)::date + g from generate_series(1, 2) g loop
      begin
        w := public._wx(c.code, dd);
        if w is null or w->>'lo' is null then continue; end if;
        foreach ty in array array['LO','RAIN','SNOW','WIND'] loop
          if ty <> 'SNOW' or (w->>'snow')::numeric > 0 or ((w->>'lo')::numeric <= 34 and (w->>'rp')::numeric >= 20) then
            insert into public.wx_lines values (c.code || ':' || ty, dd,
              case ty when 'LO' then round((w->>'lo')::numeric) when 'WIND' then greatest(10, round((w->>'gust')::numeric / 5) * 5) else 0 end)
              on conflict do nothing;
          end if;
          lnv := null;
          select line into lnv from public.wx_lines where city = c.code || ':' || ty and day = dd;
          if lnv is null then continue; end if;
          acc := acc || jsonb_build_object('mkt', c.code || ':' || dd || ':' || ty, 'typ', ty, 'city', c.code, 'name', c.name, 'day', dd, 'today', false, 'line', lnv,
            'lo', w->'lo', 'rp', w->'rp', 'rain', w->'rain', 'snow', w->'snow', 'gust', w->'gust', 'hours_left', w->'hours_left',
            'p', public._wx_p2(w, ty, lnv), 'open', (w->>'ahead')::boolean);
        end loop;
      exception when others then null;
      end;
    end loop;
  end loop;
  return acc;
end $$;

-- Which kinds of picks ebets can hold (v6.4 adds 'race')
alter table public.ebets drop constraint if exists ebets_kind_check;
alter table public.ebets add constraint ebets_kind_check check (kind in ('nfl','nba','wx','race','nhl','mlb','cfb','cbb','soc'));

------------------------------------------------------------------
-- V6.4 Races: biggest mover today, head to head today, price targets by Friday.
-- Days run midnight to midnight UTC (6 PM Central), like daily Up/Down rounds. A coin's day result is
-- its open the next day versus its open that day (1 hour candles: Coinbase for coins, Kraken for stocks).
------------------------------------------------------------------
create table if not exists public.race_open (sym text not null, day date not null, o numeric not null, primary key (sym, day));
create table if not exists public.race_lines (k text primary key, data jsonb not null, at timestamptz not null default now());
alter table public.race_open enable row level security;
alter table public.race_lines enable row level security;

-- Price at 00:00 UTC on a day (null until known)
create or replace function public._ropen(s text, d date) returns numeric
language plpgsql security definer set search_path = public, extensions as $$
declare o numeric; ts timestamptz := d::timestamp at time zone 'utc'; ep bigint := extract(epoch from d::timestamp at time zone 'utc')::bigint; j jsonb; e jsonb;
begin
  select r.o into o from public.race_open r where r.sym = s and r.day = d;
  if o is not null then return o; end if;
  if now() < ts + interval '1 minute' then return null; end if;
  if public._kind(s) = 'crypto' then
    j := public._cached('ro:' || s || ':' || d, 'https://api.exchange.coinbase.com/products/' || s || '-USD/candles?granularity=3600&start='
         || to_char(ts at time zone 'utc','YYYY-MM-DD"T"HH24:MI:SS"Z"') || '&end=' || to_char((ts + interval '1 hour') at time zone 'utc','YYYY-MM-DD"T"HH24:MI:SS"Z"'), 60);
    select x into e from jsonb_array_elements(j) x where (x->>0)::bigint = ep;
    o := (e->>3)::numeric;
  else
    j := public._kraken_rows(public._cached('ro:' || s || ':' || d, 'https://api.kraken.com/0/public/OHLC?asset_class=tokenized_asset&interval=60&pair=' || s || 'xUSD&since=' || (ep - 1), 60));
    select x into e from jsonb_array_elements(j) x where (x->>0)::bigint between ep and ep + 10800 order by (x->>0)::bigint limit 1;
    o := (e->>1)::numeric;
  end if;
  if o is null or o <= 0 then return null; end if;
  insert into public.race_open values (s, d, o) on conflict do nothing;
  return o;
end $$;

-- Latest 1 minute close
create or replace function public._rlast(s text) returns numeric
language sql security definer set search_path = public, extensions as $$ select (public._bars(s)->-1->>2)::numeric $$;

-- Highest high and lowest low from 1 hour candles between two times
create or replace function public._rhl(s text, t0 timestamptz, t1 timestamptz, out hi numeric, out lo numeric)
language plpgsql security definer set search_path = public, extensions as $$
declare a bigint := floor(extract(epoch from t0) / 3600) * 3600; b bigint := extract(epoch from least(now(), t1))::bigint; j jsonb;
begin
  if public._kind(s) = 'crypto' then
    j := public._cached('hl:' || s || ':' || a, 'https://api.exchange.coinbase.com/products/' || s || '-USD/candles?granularity=3600&start='
         || to_char(to_timestamp(a) at time zone 'utc','YYYY-MM-DD"T"HH24:MI:SS"Z"') || '&end=' || to_char(now() at time zone 'utc','YYYY-MM-DD"T"HH24:MI:SS"Z"'), 300);
    select max((x->>2)::numeric), min((x->>1)::numeric) into hi, lo from jsonb_array_elements(j) x where (x->>0)::bigint >= a and (x->>0)::bigint < b;
  else
    j := public._kraken_rows(public._cached('hl:' || s || ':' || a, 'https://api.kraken.com/0/public/OHLC?asset_class=tokenized_asset&interval=60&pair=' || s || 'xUSD&since=' || (a - 1), 300));
    select max((x->>2)::numeric), min((x->>3)::numeric) into hi, lo from jsonb_array_elements(j) x where (x->>0)::bigint >= a and (x->>0)::bigint < b;
  end if;
end $$;

create or replace function public._gauss() returns float8 language sql volatile as $$
  select sqrt(-2 * ln(1 - random())) * cos(2 * pi() * random()) $$;

-- Today's and this week's race markets
create or replace function public._race_list() returns setof text
language plpgsql stable as $$
declare d date := (now() at time zone 'utc')::date; wk boolean := extract(isodow from (now() at time zone 'utc')) <= 5;
        we date := date_trunc('week', now() at time zone 'utc')::date + 5; s text;
begin
  if d >= we then we := we + 7; end if;
  return next 'MOV:C:' || d;
  if wk then return next 'MOV:S:' || d; end if;
  return next 'H2H:BTC:ETH:' || d; return next 'H2H:SOL:ETH:' || d; return next 'H2H:DOGE:XRP:' || d;
  if wk then return next 'H2H:TSLA:NVDA:' || d; return next 'H2H:AAPL:META:' || d; return next 'H2H:AMZN:AAPL:' || d; end if;
  foreach s in array array['BTC','ETH','SOL','TSLA','NVDA'] loop return next 'TGT:' || s || ':' || we; end loop;
end $$;

-- Full state of one race market: chance for each side, whether it takes bets, and the result once known. Cached 15 seconds.
create or replace function public._race_state(mkt text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare a text[] := string_to_array(mkt, ':'); d date; ends timestamptz; syms text[]; n int; i int; kk int; o numeric; c numeric;
        r float8[] := '{}'; v float8[] := '{}'; cnt int[]; m float8; best float8; bi int; zc float8; f float8; res text; out jsonb := '[]';
        lj jsonb; cur numeric; x numeric; hl record; hit boolean; p float8; sv float8; nm text; dd text; done boolean := false; missing boolean := false;
begin
  select f2.data into out from public.feed_cache f2 where f2.k = 'rs:' || mkt and f2.at > now() - interval '15 seconds';
  if out is not null then return out; end if;
  out := '[]';
  if a[1] in ('MOV','H2H') then
    d := a[array_length(a, 1)]::date;
    if d > (now() at time zone 'utc')::date then return null; end if;
    ends := (d + 1)::timestamp at time zone 'utc';
    if a[1] = 'MOV' then syms := case a[2] when 'C' then array['BTC','ETH','SOL','XRP','DOGE'] when 'S' then array['TSLA','NVDA','AAPL','AMZN','META'] end;
    else syms := array[a[2], a[3]]; end if;
    if syms is null or (a[1] = 'MOV' and array_length(a, 1) <> 3) then return null; end if;
    n := array_length(syms, 1); done := now() >= ends; m := greatest(0, extract(epoch from ends - now()) / 60);
    for i in 1 .. n loop
      if public._kind(syms[i]) is null then return null; end if;
      o := public._ropen(syms[i], d);
      c := case when done then public._ropen(syms[i], d + 1) else public._rlast(syms[i]) end;
      if o is null or c is null then missing := true; r := r || 0::float8; else r := r || ln(c::float8 / o::float8); end if;
      v := v || case when done then 0::float8 else public._vol(syms[i])::float8 end;
    end loop;
    dd := to_char(d, 'Mon FMDD');
    if done then
      if missing then res := case when now() > ends + interval '3 days' then 'push' end;
      else
        best := -1e9; bi := 0; kk := 0;
        for i in 1 .. n loop if r[i] > best + 1e-12 then best := r[i]; bi := i; kk := 1; elsif abs(r[i] - best) <= 1e-12 then kk := kk + 1; end if; end loop;
        res := case when kk > 1 then 'push' else syms[bi] end;
      end if;
    end if;
    if a[1] = 'MOV' then
      cnt := array_fill(0, array[n]);
      if not done and not missing then
        for kk in 1 .. 1200 loop
          zc := public._gauss(); best := -1e9; bi := 1;
          for i in 1 .. n loop
            f := r[i] + v[i] * sqrt(m) * (0.7071 * zc + 0.7071 * public._gauss());
            if f > best then best := f; bi := i; end if;
          end loop;
          cnt[bi] := cnt[bi] + 1;
        end loop;
      end if;
      for i in 1 .. n loop
        p := case when res is not null then case when res = syms[i] then 1 else 0 end when missing then null else (cnt[i] + 0.5) / (1200 + 0.5 * n) end;
        out := out || jsonb_build_object('side', syms[i], 'p', p, 'r', r[i], 'label', syms[i] || ' biggest gainer ' || dd);
      end loop;
      out := jsonb_build_object('mkt', mkt, 'typ', 'MOV', 'grp', a[2], 'ends', ends, 'live', not done and not missing and m >= 30, 'result', res, 'sides', out);
    else
      sv := sqrt(v[1] ^ 2 + v[2] ^ 2 - v[1] * v[2]);
      p := case when res is not null then case when res = syms[1] then 1 when res = 'push' then 0.5 else 0 end when missing then null
                when m <= 0 or sv <= 0 then case when r[1] > r[2] then 1 else 0 end else public._ncdf((r[1] - r[2]) / (sv * sqrt(m))) end;
      out := jsonb_build_array(
        jsonb_build_object('side', syms[1], 'p', p, 'r', r[1], 'label', syms[1] || ' beats ' || syms[2] || ' ' || dd),
        jsonb_build_object('side', syms[2], 'p', case when p is null then null when res = 'push' then 0.5 else 1 - p end, 'r', r[2], 'label', syms[2] || ' beats ' || syms[1] || ' ' || dd));
      out := jsonb_build_object('mkt', mkt, 'typ', 'H2H', 'ends', ends, 'live', not done and not missing and m >= 30, 'result', res, 'sides', out);
    end if;
  elsif a[1] = 'TGT' then
    -- TGT:SYM:WEEK_END            -> the list of targets (set the first time the week is shown)
    -- TGT:SYM:WEEK_END:U|D:PRICE  -> one target
    d := a[3]::date; ends := d::timestamp at time zone 'utc';
    if public._kind(a[2]) is null or extract(isodow from d) <> 6 then return null; end if;
    select data into lj from public.race_lines where race_lines.k = 'TGT:' || a[2] || ':' || d;
    if lj is null then
      if now() >= ends - interval '1 day' then return null; end if;
      cur := public._rlast(a[2]);
      if cur is null then return null; end if;
      x := power(10, floor(log(cur * 0.01)));
      lj := jsonb_build_object('set', now(), 'from', cur, 'up', jsonb_build_array(trim_scale(ceil(cur * 1.03 / x) * x), trim_scale(ceil(cur * 1.06 / x) * x)),
                               'dn', jsonb_build_array(trim_scale(floor(cur * 0.97 / x) * x), trim_scale(floor(cur * 0.94 / x) * x)));
      insert into public.race_lines values ('TGT:' || a[2] || ':' || d, lj, now()) on conflict do nothing;
      select data into lj from public.race_lines where race_lines.k = 'TGT:' || a[2] || ':' || d;
    end if;
    if array_length(a, 1) = 3 then
      return jsonb_build_object('mkt', mkt, 'typ', 'TGTS', 'sym', a[2], 'ends', ends,
        'targets', (select jsonb_agg(z) from (select 'TGT:' || a[2] || ':' || d || ':U:' || (e #>> '{}') z from jsonb_array_elements(lj->'up') e
                                               union all select 'TGT:' || a[2] || ':' || d || ':D:' || (e #>> '{}') from jsonb_array_elements(lj->'dn') e) q));
    end if;
    x := a[5]::numeric;
    if not ((a[4] = 'U' and lj->'up' @> to_jsonb(x)) or (a[4] = 'D' and lj->'dn' @> to_jsonb(x))) then return null; end if;
    cur := public._rlast(a[2]);
    select * into hl from public._rhl(a[2], (lj->>'set')::timestamptz, ends);
    hit := case when a[4] = 'U' then greatest(hl.hi, case when now() < ends then cur end) >= x else least(hl.lo, case when now() < ends then cur end) <= x end;
    hit := coalesce(hit, false);
    done := hit or now() >= ends + interval '70 minutes';
    res := case when hit then 'yes' when done then 'no' end;
    m := greatest(0, extract(epoch from ends - now()) / 60);
    p := case when res = 'yes' then 1 when res = 'no' then 0 when cur is null then null when m <= 0 then 0
              else least(1, 2 * (1 - public._ncdf(abs(ln(x::float8 / cur::float8)) / (public._vol(a[2]) * sqrt(m))))) end;
    nm := '$' || to_char(x, 'FM999,999,990.######') || ' by Fri ' || to_char(d - 1, 'Mon FMDD');
    out := jsonb_build_object('mkt', mkt, 'typ', 'TGT', 'sym', a[2], 'dir', a[4], 'strike', x, 'cur', cur, 'from', lj->'from', 'ends', ends,
      'live', res is null and m >= 60 and cur is not null, 'result', res,
      'sides', jsonb_build_array(jsonb_build_object('side', 'yes', 'p', p, 'label', a[2] || ' hits ' || nm), jsonb_build_object('side', 'no', 'p', case when p is null then null else 1 - p end, 'label', a[2] || ' doesn''t hit ' || nm)));
  else
    return null;
  end if;
  insert into public.feed_cache as f2 (k, data, at) values ('rs:' || mkt, out, now()) on conflict on constraint feed_cache_pkey do update set data = excluded.data, at = excluded.at;
  return out;
end $$;

-- Everything on the Races tab (cached 20 seconds for everyone)
create or replace function public.race_markets() returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare acc jsonb := '[]'; mk text; s jsonb; t text;
begin
  select f.data into acc from public.feed_cache f where f.k = 'races' and f.at > now() - interval '20 seconds';
  if acc is not null then return acc; end if;
  acc := '[]';
  for mk in select public._race_list() loop
    begin
      s := public._race_state(mk);
      if s is null then continue; end if;
      if s->>'typ' = 'TGTS' then
        for t in select jsonb_array_elements_text(s->'targets') loop
          begin s := public._race_state(t); if s is not null then acc := acc || s; end if; exception when others then null; end;
        end loop;
      else acc := acc || s; end if;
    exception when others then null;
    end;
  end loop;
  insert into public.feed_cache as f (k, data, at) values ('races', acc, now()) on conflict (k) do update set data = excluded.data, at = excluded.at;
  return acc;
end $$;
revoke all on function public._ropen(text, date), public._rlast(text), public._rhl(text, timestamptz, timestamptz), public._race_state(text) from public, anon, authenticated;
grant execute on function public.race_markets() to anon, authenticated;

-- Price of one side right now: chance (0..1) that the side wins, plus a label
drop function if exists public._eprice(text, text, text, text);
create or replace function public._eprice(kind text, mkt text, mdate text, side text, inout line numeric, out p float8, out label text, out live boolean)
language plpgsql security definer set search_path = public, extensions as $$
declare g jsonb; w jsonb; ln int; hp float8; other text; wd date; parts text[] := string_to_array(side, ':'); ls jsonb; fh boolean; v float8;
begin
  if kind = 'race' then
    declare rs jsonb := public._race_state(mkt); sd jsonb;
    begin
      if rs is null or rs->>'typ' not in ('MOV','H2H','TGT') then raise exception 'Market not found'; end if;
      select x into sd from jsonb_array_elements(rs->'sides') x where x->>'side' = side;
      if sd is null then raise exception 'Pick a side'; end if;
      p := (sd->>'p')::float8; label := sd->>'label'; live := (rs->>'live')::boolean and p is not null; line := null;
      if p is null then p := 0.5; end if;
      return;
    end;
  end if;
  if kind = 'wx' then
    begin wd := split_part(mkt, ':', 2)::date; exception when others then raise exception 'Market not found'; end;
    w := public._wx(split_part(mkt, ':', 1), wd);
    if w is null then raise exception 'Market not found'; end if;
    if split_part(mkt, ':', 3) <> '' then
      select wl.line into ln from public.wx_lines wl where wl.city = split_part(mkt, ':', 1) || ':' || split_part(mkt, ':', 3) and wl.day = wd;
      if ln is null then raise exception 'Market not found'; end if;
      if side not in ('yes','no') then raise exception 'Pick Yes or No'; end if;
      hp := public._wx_p2(w, split_part(mkt, ':', 3), ln);
      if hp is null then raise exception 'Market not found'; end if;
      p := case when side = 'yes' then hp else 1 - hp end;
      label := (w->>'name') || ' ' || to_char(wd, 'Mon FMDD') || ' ' || case split_part(mkt, ':', 3)
        when 'LO' then 'low ' || case when side = 'yes' then 'below ' else 'not below ' end || ln || '°F'
        when 'RAIN' then case when side = 'yes' then 'rain' else 'no rain' end
        when 'SNOW' then case when side = 'yes' then 'snow (0.1 in+)' else 'no snow' end
        else 'gusts ' || case when side = 'yes' then 'above ' else 'not above ' end || ln || ' mph' end;
      live := (w->>'ahead')::boolean;
      line := ln;
      return;
    end if;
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
  if array_length(parts, 1) = 1 and kind = 'soc' then
    declare sp3 float8[] := public._soc_p(g);
    begin
      if side = g->'home'->>'abbr' then p := sp3[1]; label := side || ' beats ' || (g->'away'->>'abbr');
      elsif side = 'DRAW' then p := sp3[2]; label := 'Draw: ' || (g->'away'->>'abbr') || ' at ' || (g->'home'->>'abbr');
      elsif side = g->'away'->>'abbr' then p := sp3[3]; label := side || ' beats ' || (g->'home'->>'abbr');
      else raise exception 'Pick a team or the draw'; end if;
      line := null;
      return;
    end;
  end if;
  if array_length(parts, 1) > 1 and not coalesce((public._sp(kind)->>'lines')::boolean, false) then raise exception 'Market not found'; end if;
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
declare u uuid := public._play(); pr record; cc int; n numeric; new_id bigint;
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
    values (u, kind, mkt, mdate, side, pr.label, stake, cc, n, case when kind in ('wx','race') then null else pr.line end) returning ebets.id into new_id;
  return jsonb_build_object('id', new_id, 'cents', cc, 'shares', n, 'label', pr.label, 'line', pr.line);
end $$;

create or replace function public.cash_ebet(bet_id bigint) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._play(); b record; pr record; bid int; v numeric; r jsonb;
begin
  select * into b from public.ebets where id = bet_id and user_id = u and status = 'open' for update;
  if not found then raise exception 'That position is already closed'; end if;
  select * into pr from public._eprice(b.kind, b.mkt, b.mdate, b.side, b.line);
  if not pr.live then raise exception 'This market is closed. It pays out soon.'; end if;
  bid := greatest(0, least(99, round(pr.p * 100)::int - 1));
  v := floor(b.shares * bid) / 100;
  r := public._close(u, 'ebet', b.id, b.label, b.stake, v, 'cashout', 'ev', b.mkt, b.placed_at, false);
  v := (r->>'pay')::numeric;
  update public.ebets set status = 'cashout', pay = v, closed_at = now() where id = b.id;
  update public.profiles set cash = cash + v where id = u;
  return jsonb_build_object('pay', v, 'boost', r->'boost', 'squad', r->'squad');
end $$;

-- settle_my_ebets() is defined in the V5 section below

create or replace function public.my_ebets() returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  select jsonb_build_object(
    'open', coalesce((select jsonb_agg(to_jsonb(b) order by b.placed_at) from public.ebets b where b.user_id = auth.uid() and b.status = 'open'), '[]'),
    'log',  coalesce((select jsonb_agg(x order by x->>'closed_at' desc) from (select to_jsonb(b) x from public.ebets b where b.user_id = auth.uid() and b.status <> 'open' order by b.closed_at desc limit 50) t), '[]')) $$;

revoke all on function public._wxall(), public._cities(), public._cached(text, text, int), public._game(text, text, text), public._wx(text, date),
  public._eprice(text, text, text, text, numeric), public._lines(text, text, jsonb) from public, anon, authenticated;
grant execute on function public.weather_markets() to anon, authenticated;
grant execute on function public.place_ebet(text, text, text, text, numeric), public.cash_ebet(bigint), public.my_ebets() to authenticated;
revoke execute on function public.place_ebet(text, text, text, text, numeric), public.cash_ebet(bigint), public.my_ebets() from anon, public;

------------------------------------------------------------------
-- V5: Squad Boost, Rush Hour, 1v1 duels, parlays, daily missions, win streaks, levels, badges, weekly seasons
------------------------------------------------------------------
create table if not exists public.results (
  id      bigserial primary key,
  user_id uuid not null references public.profiles on delete cascade,
  kind    text not null,           -- sell, bet, ebet, parlay, duel, mission
  ref     bigint,
  label   text,
  stake   numeric not null,
  pay     numeric not null,
  res     text not null,           -- win, lose, push, cashout, sold, bonus
  boost   numeric not null default 1,
  rush    boolean not null default false,
  at      timestamptz not null default now()
);
create index if not exists results_user on public.results(user_id, at desc);
create index if not exists results_at on public.results(at);
alter table public.results enable row level security;
drop policy if exists "read own results" on public.results;
create policy "read own results" on public.results for select using (auth.uid() = user_id);
alter table public.holdings add column if not exists opened_at timestamptz not null default now();
alter table public.bets add column if not exists rush boolean not null default false;

create index if not exists duels_a on public.duels(a, status);
create index if not exists duels_b on public.duels(b, status);
alter table public.duels enable row level security;

create index if not exists parlays_user on public.parlays(user_id, status);
alter table public.parlays enable row level security;
drop policy if exists "read own parlays" on public.parlays;
create policy "read own parlays" on public.parlays for select using (auth.uid() = user_id);

create table if not exists public.mission_claims (
  user_id uuid not null references public.profiles on delete cascade,
  day date not null, code text not null, amount numeric not null, at timestamptz not null default now(),
  primary key (user_id, day, code)
);
alter table public.mission_claims enable row level security;
create table if not exists public.trophies (
  user_id uuid not null references public.profiles on delete cascade,
  week date not null, place int not null, score numeric not null,
  primary key (user_id, week)
);
alter table public.trophies enable row level security;

-- Earlier results, so streaks and history start with what you already played
insert into public.results(user_id, kind, ref, label, stake, pay, res, at)
  select b.user_id, 'bet', b.id, b.sym || ' ' || case when b.dir = 'hi' then 'Up' else 'Down' end, b.stake, coalesce(b.pay, 0), b.status, coalesce(b.closed_at, b.round_end)
  from public.bets b where b.status <> 'open' and not exists (select 1 from public.results r where r.kind = 'bet' and r.ref = b.id);
insert into public.results(user_id, kind, ref, label, stake, pay, res, at)
  select e.user_id, 'ebet', e.id, e.label, e.stake, coalesce(e.pay, 0), e.status, coalesce(e.closed_at, e.placed_at)
  from public.ebets e where e.status <> 'open' and not exists (select 1 from public.results r where r.kind = 'ebet' and r.ref = e.id);

create or replace function public._friend_ids(u uuid) returns setof uuid
language sql stable security definer set search_path = public, extensions as $$
  select case when f.a = u then f.b else f.a end from public.friendships f where f.status = 'accepted' and (f.a = u or f.b = u) $$;

-- Squad Boost: friends who are (or were, while you were in) in the same market. 10% each, up to 5.
create or replace function public._squad(u uuid, typ text, k text, t0 timestamptz) returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  select jsonb_build_object('n', count(*), 'names', coalesce(jsonb_agg(p.nickname::text order by p.nickname::text), '[]'))
  from public.profiles p
  where p.id in (select public._friend_ids(u)) and (
    (typ = 'sym' and (exists (select 1 from public.holdings h where h.user_id = p.id and h.sym = k and h.q > 0)
                   or exists (select 1 from public.bets b where b.user_id = p.id and b.sym = k and (b.status = 'open' or b.closed_at >= t0))
                   or exists (select 1 from public.trades t where t.user_id = p.id and t.sym = k and t.at >= t0)))
    or (typ = 'ev' and exists (select 1 from public.ebets e where e.user_id = p.id and e.mkt = k and (e.status = 'open' or e.closed_at >= t0)))) $$;

-- Every closed position goes through here: applies Rush Hour and Squad Boost, records the result
create or replace function public._close(u uuid, p_kind text, p_ref bigint, p_label text, p_stake numeric, p_raw numeric, p_res text,
                                         p_typ text, p_key text, p_t0 timestamptz, p_rush boolean) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare sq jsonb := '{"n":0,"names":[]}'; m numeric := 1; fin numeric := p_raw;
begin
  if p_typ is not null then sq := public._squad(u, p_typ, p_key, p_t0); m := 1 + 0.1 * least((sq->>'n')::int, 5); end if;
  if p_res = 'win' and p_rush then fin := p_stake + (fin - p_stake) * 1.5; end if;
  if p_res <> 'push' then fin := greatest(0, p_stake + (fin - p_stake) * m); end if;
  fin := floor(fin * 100) / 100;
  insert into public.results(user_id, kind, ref, label, stake, pay, res, boost, rush)
    values (u, p_kind, p_ref, p_label, p_stake, fin, p_res, m, coalesce(p_rush, false) and p_res = 'win');
  return jsonb_build_object('pay', fin, 'boost', m, 'squad', sq->'names', 'rush', coalesce(p_rush, false) and p_res = 'win');
end $$;

-- Rush Hour: two surprise hours a day (between 8 AM and 11 PM Central), each with one coin whose Up/Down wins pay 1.5x profit
create or replace function public._rush_slots(d date) returns table(sym text, st timestamptz)
language plpgsql immutable as $$
declare m text := md5('rush:' || d); c text[] := array['BTC','ETH','SOL','XRP','DOGE','ADA','AVAX','LINK','LTC','DOT','SHIB','SUI'];
        h1 int; h2 int;
begin
  h1 := ('x' || substr(m, 1, 2))::bit(8)::int % 15;
  h2 := (h1 + 3 + ('x' || substr(m, 3, 2))::bit(8)::int % 10) % 15;
  sym := c[1 + ('x' || substr(m, 5, 2))::bit(8)::int % 12]; st := d::timestamp at time zone 'utc' + interval '14 hours' + make_interval(hours => h1); return next;
  sym := c[1 + ('x' || substr(m, 7, 2))::bit(8)::int % 12]; st := d::timestamp at time zone 'utc' + interval '14 hours' + make_interval(hours => h2); return next;
end $$;
create or replace function public._rush_at(t timestamptz) returns text
language sql immutable as $$
  select r.sym from generate_series(-1, 0) g, public._rush_slots((t at time zone 'utc')::date + g) r
  where t >= r.st and t < r.st + interval '1 hour' limit 1 $$;
create or replace function public.rush_now() returns jsonb
language sql stable as $$
  select jsonb_build_object('sym', r.sym, 'start', r.st, 'end', r.st + interval '1 hour', 'live', now() >= r.st)
  from generate_series(-1, 1) g, public._rush_slots((now() at time zone 'utc')::date + g) r
  where r.st + interval '1 hour' > now() order by r.st limit 1 $$;

-- The result of a sports or weather pick once it is known (null while still undecided)
create or replace function public._eres(p_kind text, p_mkt text, p_mdate text, p_side text, p_line numeric) returns text
language plpgsql security definer set search_path = public, extensions as $$
declare g jsonb; d jsonb; c record; mx numeric; lnv int; wday date; pv float8;
begin
  if p_kind = 'race' then
    declare rs jsonb := public._race_state(p_mkt);
    begin
      if rs is null or rs->>'result' is null then return null; end if;
      return case when rs->>'result' = 'push' then 'push' when rs->>'result' = p_side then 'win' else 'lose' end;
    end;
  end if;
  if p_kind = 'wx' then
    select * into c from public._cities() x where x.code = split_part(p_mkt, ':', 1);
    wday := split_part(p_mkt, ':', 2)::date;
    if split_part(p_mkt, ':', 3) <> '' then
      if now() at time zone c.tz <= wday + interval '1 day 2 hours' then return null; end if;
      select wl.line into lnv from public.wx_lines wl where wl.city = c.code || ':' || split_part(p_mkt, ':', 3) and wl.day = wday;
      d := public._cached('wxd:' || p_mkt, 'https://api.open-meteo.com/v1/forecast?latitude=' || c.lat || '&longitude=' || c.lon ||
           '&daily=temperature_2m_min,rain_sum,snowfall_sum,wind_gusts_10m_max&temperature_unit=fahrenheit&wind_speed_unit=mph&precipitation_unit=inch&timezone=' ||
           replace(c.tz, '/', '%2F') || '&start_date=' || wday || '&end_date=' || wday, 3600);
      mx := (d->'daily'->case split_part(p_mkt, ':', 3) when 'LO' then 'temperature_2m_min' when 'RAIN' then 'rain_sum' when 'SNOW' then 'snowfall_sum' else 'wind_gusts_10m_max' end->>0)::numeric;
      if mx is null then
        if now() > wday + interval '6 days' then return 'push'; end if;
        return null;
      end if;
      return case when (case split_part(p_mkt, ':', 3) when 'LO' then mx < lnv when 'RAIN' then mx >= 0.01 when 'SNOW' then mx >= 0.1 else mx > lnv end) = (p_side = 'yes')
             then 'win' else 'lose' end;
    end if;
    select wl.line into lnv from public.wx_lines wl where wl.city = c.code and wl.day = wday;
    if (now() at time zone c.tz)::date <= wday then
      if (public._wx(c.code, wday)->>'obs')::numeric > lnv then return case when p_side = 'yes' then 'win' else 'lose' end; end if;
    elsif now() at time zone c.tz > wday + interval '1 day 2 hours' then
      d := public._cached('wxd:' || p_mkt, 'https://api.open-meteo.com/v1/forecast?latitude=' || c.lat || '&longitude=' || c.lon ||
           '&daily=temperature_2m_max&temperature_unit=fahrenheit&timezone=' || replace(c.tz, '/', '%2F') || '&start_date=' || wday || '&end_date=' || wday, 3600);
      mx := (d->'daily'->'temperature_2m_max'->>0)::numeric;
      if mx is not null then return case when (mx > lnv) = (p_side = 'yes') then 'win' else 'lose' end; end if;
    end if;
    return null;
  end if;
  g := public._game(p_kind, p_mdate, p_mkt);
  if g is null then return null; end if;
  if g->>'name' in ('STATUS_POSTPONED','STATUS_CANCELED') then return 'push'; end if;
  if g->>'state' <> 'post' then return null; end if;
  if p_side like '%:%' then
    pv := public._line_p(p_kind, g, split_part(p_side, ':', 1), split_part(p_side, ':', 2) = g->'home'->>'abbr', p_line);
    if right(p_side, 1) = 'N' then pv := 1 - pv; end if;
    return case when pv = 1 then 'win' when pv = 0 then 'lose' else 'push' end;
  end if;
  if p_kind = 'soc' then
    pv := (g->'home'->>'score')::float8 - (g->'away'->>'score')::float8;
    return case when (pv > 0 and p_side = g->'home'->>'abbr') or (pv < 0 and p_side = g->'away'->>'abbr') or (pv = 0 and p_side = 'DRAW') then 'win' else 'lose' end;
  end if;
  if coalesce((g->'home'->>'win')::boolean, false) or coalesce((g->'away'->>'win')::boolean, false) then
    return case when (p_side = g->'home'->>'abbr') = coalesce((g->'home'->>'win')::boolean, false) then 'win' else 'lose' end;
  end if;
  return 'push';
end $$;

create or replace function public.settle_my_ebets() returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._me(); b record; res text; amt numeric; r jsonb; acc jsonb := '[]';
begin
  for b in select * from public.ebets where user_id = u and status = 'open' order by placed_at for update loop
    begin
      res := public._eres(b.kind, b.mkt, b.mdate, b.side, b.line);
      if res is null then continue; end if;
      amt := case res when 'win' then b.shares when 'push' then b.stake else 0 end;
      r := public._close(u, 'ebet', b.id, b.label, b.stake, amt, res, 'ev', b.mkt, b.placed_at, false);
      amt := (r->>'pay')::numeric;
      update public.ebets set status = res, pay = amt, closed_at = now() where id = b.id;
      update public.profiles set cash = cash + amt where id = u;
      acc := acc || jsonb_build_object('id', b.id, 'label', b.label, 'res', res, 'pay', amt, 'stake', b.stake, 'boost', r->'boost', 'squad', r->'squad');
    exception when others then continue;
    end;
  end loop;
  return acc;
end $$;
grant execute on function public.settle_my_ebets() to authenticated;
revoke execute on function public.settle_my_ebets() from anon, public;

-- ---------- 1v1 duels: best % gain in total wallet value over 15 minutes or 1 hour wins both wagers ----------
create or replace function public._val(uid uuid) returns numeric
language sql stable security definer set search_path = public, extensions as $$ select v.value from public._values() v where v.id = uid $$;
create or replace function public._duel_settle(d_id bigint) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare d record; ga numeric; gb numeric; w uuid; na text; nb text;
begin
  select * into d from public.duels where id = d_id for update;
  if d.status = 'pending' and d.created_at < now() - interval '10 minutes' then
    update public.duels set status = 'canceled' where id = d.id;
    update public.profiles set cash = cash + d.wager where id = d.a;
    return;
  end if;
  if d.status <> 'active' or now() < d.end_at then return; end if;
  perform public._refresh_held_prices();
  d.a1 := public._val(d.a); d.b1 := public._val(d.b);
  ga := d.a1 / nullif(d.a0, 0) - 1; gb := d.b1 / nullif(d.b0, 0) - 1;
  if abs(coalesce(ga, 0) - coalesce(gb, 0)) < 0.000001 then w := null; elsif coalesce(ga, 0) > coalesce(gb, 0) then w := d.a; else w := d.b; end if;
  update public.duels set status = 'done', a1 = d.a1, b1 = d.b1, winner = w where id = d.id;
  select nickname::text into na from public.profiles where id = d.a; select nickname::text into nb from public.profiles where id = d.b;
  if w is null then
    update public.profiles set cash = cash + d.wager where id in (d.a, d.b);
    perform public._close(d.a, 'duel', d.id, 'Duel vs ' || nb, d.wager, d.wager, 'push', null, null, null, false);
    perform public._close(d.b, 'duel', d.id, 'Duel vs ' || na, d.wager, d.wager, 'push', null, null, null, false);
  else
    update public.profiles set cash = cash + 2 * d.wager where id = w;
    perform public._close(d.a, 'duel', d.id, 'Duel vs ' || nb, d.wager, case when w = d.a then 2 * d.wager else 0 end, case when w = d.a then 'win' else 'lose' end, null, null, null, false);
    perform public._close(d.b, 'duel', d.id, 'Duel vs ' || na, d.wager, case when w = d.b then 2 * d.wager else 0 end, case when w = d.b then 'win' else 'lose' end, null, null, null, false);
  end if;
end $$;
create or replace function public.duel_challenge(nick text, wager numeric default 0, mins int default 15) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._play(); o uuid := public._pid(nick); new_id bigint;
begin
  if o is null or o = u then raise exception 'Pick a friend'; end if;
  if o not in (select public._friend_ids(u)) then raise exception 'You can only duel friends'; end if;
  if mins not in (15, 60) then raise exception 'Duels last 15 minutes or 1 hour'; end if;
  wager := round(coalesce(wager, 0), 2);
  if wager < 0 or wager > 10000 then raise exception 'Wager from $0 to $10,000'; end if;
  if exists (select 1 from public.duels where status in ('pending','active') and ((a = u and b = o) or (a = o and b = u))) then
    raise exception 'You already have a duel going with %', nick; end if;
  perform 1 from public.profiles where id = u and cash >= wager for update;
  if not found then raise exception 'Not enough cash for that wager'; end if;
  update public.profiles set cash = cash - wager where id = u;
  insert into public.duels(a, b, wager, mins) values (u, o, wager, mins) returning id into new_id;
  return jsonb_build_object('id', new_id);
end $$;
create or replace function public.duel_respond(duel_id bigint, accept boolean) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._play(); d record;
begin
  perform public._duel_settle(duel_id);
  select * into d from public.duels where id = duel_id and b = u and status = 'pending' for update;
  if not found then raise exception 'That challenge is no longer open'; end if;
  if not accept then
    update public.duels set status = 'declined' where id = d.id;
    update public.profiles set cash = cash + d.wager where id = d.a;
    return jsonb_build_object('status', 'declined');
  end if;
  perform 1 from public.profiles where id = u and cash >= d.wager for update;
  if not found then raise exception 'Not enough cash to match the wager'; end if;
  update public.profiles set cash = cash - d.wager where id = u;
  perform public._refresh_held_prices();
  update public.duels set status = 'active', start_at = now(), end_at = now() + make_interval(mins => d.mins) where id = d.id;
  update public.duels set a0 = public._val(d.a), b0 = public._val(d.b) where id = d.id;   -- after the status change, so both wagers count
  return jsonb_build_object('status', 'active');
end $$;
create or replace function public.duel_cancel(duel_id bigint) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._me(); d record;
begin
  select * into d from public.duels where id = duel_id and a = u and status = 'pending' for update;
  if not found then raise exception 'That challenge is no longer open'; end if;
  update public.duels set status = 'canceled' where id = d.id;
  update public.profiles set cash = cash + d.wager where id = u;
  return jsonb_build_object('status', 'canceled');
end $$;
create or replace function public.my_duels() returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._me(); d record; acc jsonb := '[]'; mine numeric; theirs numeric; live boolean := false;
begin
  for d in select id from public.duels where (a = u or b = u) and status in ('pending','active') loop
    perform public._duel_settle(d.id);
  end loop;
  if exists (select 1 from public.duels where (a = u or b = u) and status = 'active') then perform public._refresh_held_prices(); live := true; end if;
  for d in select x.*, pa.nickname::text na, pb.nickname::text nb from public.duels x
             join public.profiles pa on pa.id = x.a join public.profiles pb on pb.id = x.b
           where (x.a = u or x.b = u) and (x.status in ('pending','active') or x.created_at > now() - interval '7 days')
           order by x.created_at desc limit 20 loop
    mine := null; theirs := null;
    if d.status = 'active' then
      mine := public._val(u) / nullif(case when d.a = u then d.a0 else d.b0 end, 0) - 1;
      theirs := public._val(case when d.a = u then d.b else d.a end) / nullif(case when d.a = u then d.b0 else d.a0 end, 0) - 1;
    elsif d.status = 'done' then
      mine := case when d.a = u then d.a1 / nullif(d.a0, 0) else d.b1 / nullif(d.b0, 0) end - 1;
      theirs := case when d.a = u then d.b1 / nullif(d.b0, 0) else d.a1 / nullif(d.a0, 0) end - 1;
    end if;
    acc := acc || jsonb_build_object('id', d.id, 'them', case when d.a = u then d.nb else d.na end, 'mine_sent', d.a = u, 'wager', d.wager, 'mins', d.mins,
      'status', d.status, 'start', d.start_at, 'end', d.end_at, 'me', round(mine * 100, 3), 'them_pct', round(theirs * 100, 3),
      'won', case when d.status = 'done' then case when d.winner is null then null else d.winner = u end end, 'created', d.created_at);
  end loop;
  return acc;
end $$;

-- ---------- Parlays: 2 to 6 picks from sports, weather and Up/Down rounds. All must win. ----------
create or replace function public.place_parlay(legs jsonb, stake numeric) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._play(); l jsonb; out_legs jsonb := '[]'; keys text[] := '{}'; k text; mult numeric := 1; cc int; pr record;
        secs int; rs timestamptz; re timestamptz; tgt numeric; cur numeric; p float8; new_id bigint; nm text;
begin
  if jsonb_typeof(legs) <> 'array' or jsonb_array_length(legs) < 2 or jsonb_array_length(legs) > 6 then raise exception 'A parlay needs 2 to 6 picks'; end if;
  if stake is null or stake <= 0 then raise exception 'Enter an amount'; end if;
  if stake > 10000 then raise exception 'Max $10,000 per parlay'; end if;
  perform 1 from public.profiles where id = u and cash >= stake - 0.000001 for update;
  if not found then raise exception 'Not enough cash'; end if;
  for l in select x from jsonb_array_elements(legs) x loop
    if l->>'kind' = 'ud' then
      secs := coalesce((l->>'secs')::int, 900);
      if secs not in (900, 3600, 86400) then raise exception 'Unknown round length'; end if;
      if l->>'dir' not in ('hi','lo') then raise exception 'Pick Up or Down'; end if;
      perform 1 from public.markets where sym = l->>'sym';
      if not found then raise exception 'Unknown market'; end if;
      k := 'ud:' || (l->>'sym') || ':' || secs;
      rs := public._rstart(now(), secs); re := rs + make_interval(secs => secs);
      if re - now() < interval '30 seconds' then raise exception 'The % round is closing. Remove it or wait a moment.', l->>'sym'; end if;
      tgt := public._targetn(l->>'sym', rs, secs); cur := public._price(l->>'sym');
      p := public._chance_up(l->>'sym', tgt, re, cur); if l->>'dir' = 'lo' then p := 1 - p; end if;
      if p < 0.01 or p > 0.985 then raise exception '% % is basically decided', l->>'sym', case when l->>'dir' = 'hi' then 'Up' else 'Down' end; end if;
      nm := case secs when 900 then '15 min' when 3600 then '1 hour' else 'Daily' end;
      cc := greatest(1, least(99, round(p * 100)::int + 1));
      out_legs := out_legs || jsonb_build_object('kind', 'ud', 'sym', l->>'sym', 'dir', l->>'dir', 'secs', secs, 'target', tgt, 'round_end', re,
        'cents', cc, 'label', (l->>'sym') || ' ' || nm || ' ' || case when l->>'dir' = 'hi' then 'Up' else 'Down' end || ' (beat ' || tgt || ')');
    else
      k := (l->>'kind') || ':' || (l->>'mkt');
      select * into pr from public._eprice(l->>'kind', l->>'mkt', l->>'mdate', l->>'side', null);
      if not pr.live then raise exception '% is closed', pr.label; end if;
      if pr.p < 0.01 or pr.p > 0.985 then raise exception '% is basically decided', pr.label; end if;
      cc := greatest(1, least(99, round(pr.p * 100)::int + 1));
      out_legs := out_legs || jsonb_build_object('kind', l->>'kind', 'mkt', l->>'mkt', 'mdate', l->>'mdate', 'side', l->>'side',
        'line', case when l->>'kind' = 'wx' then null else pr.line end, 'cents', cc, 'label', pr.label);
    end if;
    if k = any(keys) then raise exception 'Only one pick per game or market in a parlay'; end if;
    keys := keys || k;
    mult := mult * 100.0 / cc;
  end loop;
  mult := least(round(mult, 4), 1000);
  update public.profiles set cash = cash - stake where id = u;
  insert into public.parlays(user_id, stake, mult, legs) values (u, stake, mult, out_legs) returning id into new_id;
  return jsonb_build_object('id', new_id, 'mult', mult, 'legs', out_legs);
end $$;
create or replace function public._leg_res(l jsonb) returns text
language plpgsql security definer set search_path = public, extensions as $$
declare bar record; secs int; re timestamptz;
begin
  if l->>'res' is not null then return l->>'res'; end if;
  if l->>'kind' = 'ud' then
    secs := (l->>'secs')::int; re := (l->>'round_end')::timestamptz;
    if now() < re + interval '20 seconds' then return null; end if;
    select * into bar from public._barn(l->>'sym', re - make_interval(secs => secs), secs);
    if bar.c is null then return null; end if;
    if not bar.fin and now() < re + interval '2 minutes' then return null; end if;
    return case when bar.c = (l->>'target')::numeric then 'push' when (l->>'dir' = 'hi') = (bar.c > (l->>'target')::numeric) then 'win' else 'lose' end;
  end if;
  return public._eres(l->>'kind', l->>'mkt', l->>'mdate', l->>'side', (l->>'line')::numeric);
end $$;
create or replace function public.settle_my_parlays() returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._me(); pl record; l jsonb; nl jsonb; r text; anylose boolean; alldone boolean; m numeric; wins int; amt numeric; res text; acc jsonb := '[]'; i int;
begin
  for pl in select * from public.parlays where user_id = u and status = 'open' order by placed_at for update loop
    begin
      nl := '[]'; anylose := false; alldone := true; m := 1; wins := 0;
      for i in 0 .. jsonb_array_length(pl.legs) - 1 loop
        l := pl.legs->i;
        begin r := public._leg_res(l); exception when others then r := null; end;
        if r is not null then l := l || jsonb_build_object('res', r); end if;
        if r = 'lose' then anylose := true; elsif r is null then alldone := false;
        elsif r = 'win' then m := m * 100.0 / (l->>'cents')::numeric; wins := wins + 1; end if;
        nl := nl || l;
      end loop;
      update public.parlays set legs = nl where id = pl.id;
      if not anylose and not alldone then continue; end if;
      res := case when anylose then 'lose' when wins = 0 then 'push' else 'win' end;
      amt := case res when 'win' then round(pl.stake * least(m, 1000), 2) when 'push' then pl.stake else 0 end;
      perform public._close(u, 'parlay', pl.id, jsonb_array_length(nl) || '-pick parlay', pl.stake, amt, res, null, null, null, false);
      update public.parlays set status = res, pay = amt, closed_at = now() where id = pl.id;
      update public.profiles set cash = cash + amt where id = u;
      acc := acc || jsonb_build_object('id', pl.id, 'res', res, 'pay', amt, 'stake', pl.stake, 'n', jsonb_array_length(nl));
    exception when others then continue;
    end;
  end loop;
  return acc;
end $$;
create or replace function public.my_parlays() returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  select coalesce(jsonb_agg(to_jsonb(p) - 'user_id' order by p.placed_at desc), '[]')
  from (select * from public.parlays where user_id = auth.uid() and (status = 'open' or closed_at > now() - interval '7 days') order by placed_at desc limit 30) p $$;

-- ---------- Win streaks, daily missions, levels, badges, weekly seasons ----------
create or replace function public._streak(u uuid, since timestamptz default '-infinity') returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare r record; cur int := 0; best int := 0;
begin
  for r in select res from public.results where user_id = u and kind in ('bet','ebet','parlay') and res in ('win','lose') and at >= since order by at, id loop
    if r.res = 'win' then cur := cur + 1; best := greatest(best, cur); else cur := 0; end if;
  end loop;
  return jsonb_build_object('cur', cur, 'best', best);
end $$;
create or replace function public._cday() returns date language sql stable as $$ select (now() at time zone 'America/Chicago')::date $$;
create or replace function public._missions() returns table(code text, title text, goal int, reward numeric)
language sql immutable as $$ values
  ('ud3', 'Win 3 Up/Down rounds', 3, 300::numeric), ('sport1', 'Make an NFL or NBA pick', 1, 200), ('wx1', 'Make a weather pick', 1, 150),
  ('trade2', 'Make 2 trades', 2, 150), ('spin5', 'Spin the slots 5 times', 5, 150), ('parlay1', 'Place a parlay', 1, 300),
  ('duel1', 'Start a duel with a friend', 1, 300), ('sell1', 'Sell a position for a profit', 1, 250), ('streak3', 'Win 3 in a row', 3, 400),
  ('ud1h', 'Bet on a 1 hour or daily round', 1, 200) $$;
create or replace function public._mission_prog(u uuid, c text, since timestamptz) returns int
language sql stable security definer set search_path = public, extensions as $$
  select (case c
    when 'ud3' then (select count(*) from public.results where user_id = u and kind = 'bet' and res = 'win' and at >= since)
    when 'sport1' then (select count(*) from public.ebets where user_id = u and kind in ('nfl','nba','nhl','mlb','cfb','cbb','soc') and placed_at >= since)
    when 'wx1' then (select count(*) from public.ebets where user_id = u and kind = 'wx' and placed_at >= since)
    when 'trade2' then (select count(*) from public.trades where user_id = u and at >= since)
    when 'spin5' then (select count(*) from public.spins where user_id = u and at >= since)
    when 'parlay1' then (select count(*) from public.parlays where user_id = u and placed_at >= since)
    when 'duel1' then (select count(*) from public.duels where (a = u or b = u) and status in ('active','done') and start_at >= since)
    when 'sell1' then (select count(*) from public.results where user_id = u and res in ('cashout','sold') and pay > stake and at >= since)
    when 'streak3' then (public._streak(u, since)->>'best')::bigint
    when 'ud1h' then (select count(*) from public.bets where user_id = u and secs > 900 and placed_at >= since)
    else 0 end)::int $$;
create or replace function public.my_missions() returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._me(); d date := public._cday(); since timestamptz := d::timestamp at time zone 'America/Chicago'; acc jsonb := '[]'; m record;
begin
  for m in select * from public._missions() x order by md5(x.code || d) limit 3 loop
    acc := acc || jsonb_build_object('code', m.code, 'title', m.title, 'goal', m.goal, 'reward', m.reward,
      'prog', least(public._mission_prog(u, m.code, since), m.goal),
      'claimed', exists (select 1 from public.mission_claims c where c.user_id = u and c.day = d and c.code = m.code));
  end loop;
  return jsonb_build_object('day', d, 'missions', acc, 'streak', public._streak(u));
end $$;
create or replace function public.mission_claim(code text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._play(); d date := public._cday(); since timestamptz := d::timestamp at time zone 'America/Chicago'; m record;
begin
  select * into m from (select * from public._missions() x order by md5(x.code || d) limit 3) t where t.code = mission_claim.code;
  if not found then raise exception 'That mission isn''t on today''s list'; end if;
  if public._mission_prog(u, m.code, since) < m.goal then raise exception 'Not done yet'; end if;
  insert into public.mission_claims(user_id, day, code, amount) values (u, d, m.code, m.reward) on conflict do nothing;
  if not found then raise exception 'Already claimed'; end if;
  update public.profiles set cash = cash + m.reward where id = u;
  insert into public.results(user_id, kind, label, stake, pay, res) values (u, 'mission', m.title, 0, m.reward, 'bonus');
  return jsonb_build_object('reward', m.reward);
end $$;

create or replace function public._xp(u uuid) returns int
language sql stable security definer set search_path = public, extensions as $$
  select (10 * (select count(*) from public.trades where user_id = u)
        + 10 * (select count(*) from public.bets where user_id = u)
        + 10 * (select count(*) from public.ebets where user_id = u)
        + 20 * (select count(*) from public.parlays where user_id = u)
        + 25 * (select count(*) from public.results where user_id = u and res = 'win' and kind in ('bet','ebet','parlay','duel'))
        + 50 * (select count(*) from public.mission_claims where user_id = u)
        + 30 * (select count(*) from public.duels where (a = u or b = u) and status = 'done')
        + least(500, (select count(*) from public.spins where user_id = u)))::int $$;
create or replace function public._level(xp int) returns int language sql immutable as $$ select least(50, floor(sqrt(xp / 40.0))::int + 1) $$;   -- top level is 50
-- The owner always has the top level.
create or replace function public._plevel(uid uuid) returns int language sql stable security definer set search_path = public, extensions as $$
  select case when coalesce((select is_admin from public.profiles where id = uid), false) then 50 else public._level(public._xp(uid)) end $$;
create or replace function public._badges(u uuid) returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  -- the owner always has every badge, new ones too (JZ): start every new line with 'where ow or'
  select coalesce(jsonb_agg(b), '[]') from (select coalesce((select is_admin from public.profiles where id = u), false) ow) o, lateral (
    select 'tester' b where ow or exists (select 1 from public.profiles where id = u and tester)   -- only the owner gives this one
    union all select 'first_win' where ow or exists (select 1 from public.results where user_id = u and res = 'win')
    union all select 'on_fire' where ow or (public._streak(u)->>'best')::int >= 5
    union all select 'diamond' where ow or exists (select 1 from public.holdings where user_id = u and q > 0 and opened_at < now() - interval '3 days')
    union all select 'whale' where ow or coalesce(public._val(u), 0) >= 100000
    union all select 'parlay_king' where ow or exists (select 1 from public.parlays where user_id = u and status = 'win' and jsonb_array_length(legs) >= 3)
    union all select 'jackpot' where ow or exists (select 1 from public.spins where user_id = u and pay >= bet * 100)
    union all select 'squad' where ow or exists (select 1 from public.results where user_id = u and boost > 1)
    union all select 'duelist' where ow or exists (select 1 from public.duels where winner = u)
    union all select 'weatherman' where ow or (select count(*) from public.ebets where user_id = u and kind = 'wx' and status = 'win') >= 3
    union all select 'rush' where ow or exists (select 1 from public.results where user_id = u and rush)
    union all select 'champ' where ow or exists (select 1 from public.trophies where user_id = u and place = 1)
  ) t $$;

-- Weekly seasons: a separate weekly score (profit from closed trades, picks, parlays and duels since Monday, Central time).
-- Wallets never reset. Top 3 each week get a trophy on their profile.
create or replace function public._week_start(t timestamptz default now()) returns timestamptz
language sql stable as $$ select date_trunc('week', t at time zone 'America/Chicago') at time zone 'America/Chicago' $$;
create or replace function public._season_close() returns void
language plpgsql security definer set search_path = public, extensions as $$
declare ws timestamptz := public._week_start(); pw timestamptz := ws - interval '7 days';
begin
  if exists (select 1 from public.trophies where week = (pw at time zone 'America/Chicago')::date) then return; end if;
  if not exists (select 1 from public.results where at >= pw and at < ws) then return; end if;
  insert into public.trophies(user_id, week, place, score)
    select id, (pw at time zone 'America/Chicago')::date, rk, g from (
      select p.id, sum(r.pay - r.stake) g, row_number() over (order by sum(r.pay - r.stake) desc) rk
      from public.results r join public.profiles p on p.id = r.user_id
      where r.at >= pw and r.at < ws and r.kind in ('sell','bet','ebet','parlay','duel') and not p.hidden and not p.banned
      group by p.id having sum(r.pay - r.stake) > 0) s where rk <= 3
  on conflict do nothing;
end $$;
create or replace function public.season_info() returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare ws timestamptz := public._week_start();
begin
  perform public._season_close();
  return jsonb_build_object('start', ws, 'end', ws + interval '7 days',
    'champs', coalesce((select jsonb_agg(jsonb_build_object('nickname', p.nickname::text, 'place', t.place, 'score', round(t.score, 2)) order by t.place)
                        from public.trophies t join public.profiles p on p.id = t.user_id where t.week = ((ws - interval '7 days') at time zone 'America/Chicago')::date), '[]'));
end $$;
create or replace function public.my_progress() returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._me(); xp int := public._xp(u); lv int := public._plevel(u); ws timestamptz := public._week_start();
begin
  perform public._season_close();
  return jsonb_build_object('xp', case when lv >= 50 then greatest(xp, 1) else xp end, 'level', lv, 'max', lv >= 50,
    'lvl_from', case when lv >= 50 then 0 else (lv - 1) * (lv - 1) * 40 end, 'lvl_to', case when lv >= 50 then greatest(xp, 1) else lv * lv * 40 end,
    'badges', public._badges(u), 'streak', public._streak(u), 'rush', public.rush_now(),
    'week', coalesce((select round(sum(pay - stake), 2) from public.results where user_id = u and at >= ws and kind in ('sell','bet','ebet','parlay','duel')), 0),
    'trophies', coalesce((select jsonb_agg(jsonb_build_object('week', week, 'place', place) order by week desc) from public.trophies where user_id = u), '[]'));
end $$;

-- Squad Boost status for your open positions: which friends are in the same market right now
create or replace function public.my_squad() returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  select coalesce(jsonb_object_agg(k, n), '{}') from (
    select k, public._squad(auth.uid(), t, substr(k, 5), now())->'names' n from (
      select distinct 'sym:' || sym k, 'sym' t from public.holdings where user_id = auth.uid() and q > 0
      union select distinct 'sym:' || sym, 'sym' from public.bets where user_id = auth.uid() and status = 'open'
      union select distinct 'evt:' || mkt, 'ev' from public.ebets where user_id = auth.uid() and status = 'open') s) z
  where jsonb_array_length(n) > 0 $$;

revoke all on function public._friend_ids(uuid), public._squad(uuid, text, text, timestamptz),
  public._close(uuid, text, bigint, text, numeric, numeric, text, text, text, timestamptz, boolean), public._eres(text, text, text, text, numeric),
  public._val(uuid), public._duel_settle(bigint), public._leg_res(jsonb), public._streak(uuid, timestamptz), public._mission_prog(uuid, text, timestamptz),
  public._xp(uuid), public._plevel(uuid), public._badges(uuid), public._season_close() from public, anon, authenticated;
grant execute on function public.rush_now(), public.season_info() to anon, authenticated;
grant execute on function public.duel_challenge(text, numeric, int), public.duel_respond(bigint, boolean), public.duel_cancel(bigint), public.my_duels(),
  public.place_parlay(jsonb, numeric), public.settle_my_parlays(), public.my_parlays(), public.my_missions(), public.mission_claim(text),
  public.my_progress(), public.my_squad() to authenticated;
revoke execute on function public.duel_challenge(text, numeric, int), public.duel_respond(bigint, boolean), public.duel_cancel(bigint), public.my_duels(),
  public.place_parlay(jsonb, numeric), public.settle_my_parlays(), public.my_parlays(), public.my_missions(), public.mission_claim(text),
  public.my_progress(), public.my_squad() from anon, public;

------------------------------------------------------------------
-- Live activity on a market's chart (v5.4): every player's buys, sells and Up/Down bets, with amounts only.
-- No names or ids leave the database. Anyone can read it, guests too.
------------------------------------------------------------------
create or replace function public.market_activity(s text, since timestamptz default null) returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  select coalesce(jsonb_agg(jsonb_build_object('at', at, 'k', k, 'usd', round(usd, 2)) order by at), '[]') from (
    select * from (
      select t.at, t.side k, t.usd from public.trades t
        where t.sym = s and t.at > greatest(coalesce(since, now() - interval '60 seconds'), now() - interval '2 minutes')
      union all
      select b.placed_at, case b.dir when 'hi' then 'up' else 'down' end, b.stake from public.bets b
        where b.sym = s and b.placed_at > greatest(coalesce(since, now() - interval '60 seconds'), now() - interval '2 minutes')
      union all
      select b.closed_at, 'sell', b.pay from public.bets b
        where b.sym = s and b.status = 'cashout' and b.closed_at > greatest(coalesce(since, now() - interval '60 seconds'), now() - interval '2 minutes')
    ) x order by at desc limit 40) y $$;
grant execute on function public.market_activity(text, timestamptz) to anon, authenticated;

-- ---------- Side bets between friends (v7.4) ----------
-- Pick a game in any league, a team (or a draw in soccer), a friend and an amount up to 75% of your cash. Your money is held when you offer.
-- Your friend can accept or decline until the game starts. An offer nobody answers goes away after 24 hours, or when the game starts,
-- and the money goes back. One open offer between two friends at a time. Results come from the same scores as every other game market.
create or replace function public._sb_sweep(u uuid) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare s record; g jsonb; r text; w uuid; nm text;
begin
  for s in select * from public.side_bets where (a = u or b = u) and status in ('pending','active') order by id for update loop
    begin
      if s.status = 'pending' then
        g := public._game(s.kind, s.mdate, s.gid);
        if s.created_at < now() - interval '24 hours' or (g is not null and g->>'state' <> 'pre') then
          update public.side_bets set status = 'expired', closed_at = now() where id = s.id;
          update public.profiles set cash = cash + s.amount where id = s.a;
        end if;
        continue;
      end if;
      r := public._eres(s.kind, s.gid, s.mdate, s.a_side, null);
      if r is null then continue; end if;
      w := case r when 'win' then s.a when 'lose' then s.b end;
      update public.side_bets set status = 'done', res = r, winner = w, closed_at = now() where id = s.id;
      if w is null then
        update public.profiles set cash = cash + s.amount where id in (s.a, s.b);
      else
        update public.profiles set cash = cash + s.amount * 2 where id = w;
      end if;
      nm := 'Side bet: ' || coalesce(s.label, s.game, 'game');
      insert into public.results(user_id, kind, ref, label, stake, pay, res)
        values (s.a, 'side', s.id, nm, s.amount, case when w is null then s.amount when w = s.a then s.amount * 2 else 0 end, case when w is null then 'push' when w = s.a then 'win' else 'lose' end),
               (s.b, 'side', s.id, nm, s.amount, case when w is null then s.amount when w = s.b then s.amount * 2 else 0 end, case when w is null then 'push' when w = s.b then 'win' else 'lose' end);
    exception when others then continue;
    end;
  end loop;
end $$;

create or replace function public.sidebet_offer(friend text, kind text, gid text, mdate text, side text, amount numeric, game text default null, starts timestamptz default null) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._play(); f uuid; g jsonb; c numeric; lbl text; id0 bigint;
begin
  perform public._sb_sweep(u);
  select id into f from public.profiles where lower(nickname::text) = lower(trim(friend));
  if f is null or f = u then raise exception 'Pick one of your friends'; end if;
  if not exists (select 1 from public._friend_ids(u) x where x = f) then raise exception 'You can only side bet with friends'; end if;
  if exists (select 1 from public.side_bets where status = 'pending' and ((a = u and b = f) or (a = f and b = u))) then
    raise exception 'You already have an open side bet offer with %. Wait for an answer or cancel it first.', friend; end if;
  g := public._game(kind, mdate, gid);
  if g is null then raise exception 'Game not found'; end if;
  if g->>'state' <> 'pre' then raise exception 'Side bets close when the game starts'; end if;
  if side is null or side not in (g->'home'->>'abbr', g->'away'->>'abbr', case when kind = 'soc' then 'DRAW' end) then raise exception 'Pick a team'; end if;
  amount := round(amount, 2);
  select cash into c from public.profiles where id = u for update;
  if amount is null or amount < 1 then raise exception 'Minimum side bet is $1'; end if;
  if amount > c * 0.75 then raise exception 'You can bet up to 75%% of your cash (%)', to_char(floor(c * 0.75 * 100) / 100, 'FM$999,999,999,990.00'); end if;
  if (select cash from public.profiles where id = f) * 0.75 < amount then raise exception '% doesn''t have enough cash for that bet. Try a smaller amount.', friend; end if;
  lbl := case when side = 'DRAW' then 'Draw: ' || (g->'away'->>'abbr') || ' at ' || (g->'home'->>'abbr')
              else side || ' beats ' || case when side = g->'home'->>'abbr' then g->'away'->>'abbr' else g->'home'->>'abbr' end end;
  update public.profiles set cash = cash - amount where id = u;
  insert into public.side_bets(a, b, kind, gid, mdate, a_side, label, game, starts, amount)
    values (u, f, kind, gid, mdate, side, lbl, left(game, 80), starts, amount) returning side_bets.id into id0;
  return jsonb_build_object('id', id0, 'label', lbl);
end $$;

create or replace function public.sidebet_respond(sb_id bigint, accept boolean) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._play(); s record; c numeric;
begin
  perform public._sb_sweep(u);
  select * into s from public.side_bets where id = sb_id and b = u for update;
  if not found then raise exception 'Side bet not found'; end if;
  if s.status <> 'pending' then raise exception 'That offer is no longer open'; end if;
  if not accept then
    update public.side_bets set status = 'declined', closed_at = now() where id = s.id;
    update public.profiles set cash = cash + s.amount where id = s.a;
    return jsonb_build_object('status', 'declined');
  end if;
  select cash into c from public.profiles where id = u for update;
  if s.amount > c * 0.75 then raise exception 'You can bet up to 75%% of your cash (%)', to_char(floor(c * 0.75 * 100) / 100, 'FM$999,999,999,990.00'); end if;
  update public.profiles set cash = cash - s.amount where id = u;
  update public.side_bets set status = 'active', accepted_at = now() where id = s.id;
  return jsonb_build_object('status', 'active');
end $$;

create or replace function public.sidebet_cancel(sb_id bigint) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._me(); s record;
begin
  select * into s from public.side_bets where id = sb_id and a = u for update;
  if not found or s.status <> 'pending' then raise exception 'That offer is no longer open'; end if;
  update public.side_bets set status = 'canceled', closed_at = now() where id = s.id;
  update public.profiles set cash = cash + s.amount where id = u;
  return jsonb_build_object('status', 'canceled');
end $$;

create or replace function public.my_sidebets() returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._me();
begin
  perform public._sb_sweep(u);
  return coalesce((select jsonb_agg(x order by (x->>'id')::bigint desc) from (
    select jsonb_build_object('id', s.id, 'mine', s.a = u, 'them', case when s.a = u then pb.nickname else pa.nickname end::text,
      'kind', s.kind, 'gid', s.gid, 'mdate', s.mdate, 'my_side', case when s.a = u then s.a_side else 'NOT:' || s.a_side end,
      'a_side', s.a_side, 'label', s.label, 'game', s.game, 'starts', s.starts, 'amount', s.amount, 'status', s.status, 'res', s.res,
      'won', case when s.status = 'done' then case when s.winner is null then null else s.winner = u end end,
      'created', s.created_at, 'expires', s.created_at + interval '24 hours', 'closed', s.closed_at) x
    from public.side_bets s join public.profiles pa on pa.id = s.a join public.profiles pb on pb.id = s.b
    where (s.a = u or s.b = u) and (s.status in ('pending','active') or s.closed_at > now() - interval '1 hour')
    order by s.id desc limit 30) z), '[]');
end $$;
grant execute on function public.sidebet_offer(text, text, text, text, text, numeric, text, timestamptz), public.sidebet_respond(bigint, boolean),
  public.sidebet_cancel(bigint), public.my_sidebets() to authenticated;
revoke execute on function public.sidebet_offer(text, text, text, text, text, numeric, text, timestamptz), public.sidebet_respond(bigint, boolean),
  public.sidebet_cancel(bigint), public.my_sidebets() from anon, public;
revoke execute on function public._sb_sweep(uuid) from public, anon, authenticated;

-- Tell the API about new and changed functions right away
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
alter table public.bj_players add column if not exists active timestamptz not null default now();   -- last thing they did at the table (v8.4)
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
    if s->>'pu' is not null then perform public._pl_log((s->>'pu')::uuid, 'bj', tot - coalesce((select sum((x->>'b')::numeric) from jsonb_array_elements(s->'hands') x), 0)); end if;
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
declare u uuid := public._me(); tid bigint; act timestamptz;
begin
  perform public._table_idle(u);
  select table_id, active into tid, act from public.bj_players where user_id = u;
  if tid is null then return (select jsonb_build_object('table', null, 'cash', cash, 'kick', table_kick) from public.profiles where id = u); end if;
  perform public._bj_tick(tid);
  return public._bj_view(tid, u) || jsonb_build_object('idle', greatest(0, round(900 - extract(epoch from now() - act))));
end $$;

-- sit at your own table (or stay at the one you're at)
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

-- take a player off their table (they left, or were removed for no activity). A bet that isn't dealt yet is refunded. Mid-round their
-- hands stand and still pay: with other people at the table the round goes on, otherwise the dealer plays it out right here.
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

create or replace function public.bj_leave() returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._me(); r jsonb;
begin
  r := public._bj_out(u);
  return jsonb_build_object('table', null, 'left', r, 'cash', (select cash from public.profiles where id = u));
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

-- friends sitting at a table you could join
create or replace function public.bj_friends() returns jsonb language sql security definer set search_path = public, extensions as $$
  select coalesce(jsonb_agg(jsonb_build_object('nick', pr.nickname, 'open', (select count(*) from jsonb_array_elements(t.seats) e where (e->>'bot')::boolean and not e ? 'join'))), '[]')
  from public.friendships f join public.profiles pr on pr.id = case when f.a = public._me() then f.b else f.a end
  join public.bj_players bp on bp.user_id = pr.id join public.bj_tables t on t.id = bp.table_id
  where f.status = 'accepted' and public._me() in (f.a, f.b)
    and not exists (select 1 from public.bj_players m where m.user_id = public._me() and m.table_id = t.id) $$;

revoke all on function public._bj_val(int[]), public._bj_soft(int[]), public._bj_bot(int), public._bj_move(int[], int), public._bj_deal(public.bj_tables),
  public._bj_settle(public.bj_tables), public._bj_tick(bigint), public._bj_view(bigint, uuid), public._bj_out(uuid) from public, anon, authenticated;
grant execute on function public.bj_state(), public.bj_open(), public.bj_leave(), public.bj_join(text), public.bj_bet(numeric), public.bj_act(text), public.bj_friends() to authenticated;

notify pgrst, 'reload schema';
-- ===== Texas Hold'em (v8.2, JZ): 6-seat no-limit tables. Computer players fill empty seats; friends can take one. =====
-- You buy in with chips from your wallet (100 big blinds) and get your chips back when you leave.
-- Computer players play with the house's chips, never anyone's money. The table moves forward whenever someone
-- at it asks for the state (every second or so), so there is no background job.
-- (pk_tables and pk_players are created further up, because _values counts the chips on them)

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
  perform public._pk_log(t.seats);
  t.phase := 'done'; t.phase_at := now(); t.turn := -1; t.shown := true;
  return t;
end $$;

-- everyone folded but one: they take the pot without showing
create or replace function public._pk_take(t public.pk_tables, w int) returns public.pk_tables language plpgsql as $$
declare pot numeric;
begin
  select coalesce(sum((e->>'p')::numeric), 0) into pot from jsonb_array_elements(t.seats) e;
  t.seats := jsonb_set(t.seats, array[w::text], (t.seats->w) || jsonb_build_object('st', (t.seats->w->>'st')::numeric + pot, 'w', pot, 'r', 'Win'));
  perform public._pk_log(t.seats);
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
    'best', case when t.seats->me->>'u' = u::text and jsonb_array_length(t.seats->me->'c') = 2 and array_length(t.board, 1) >= 3
      then public._pk_name(public._pk_rank(public._pk_cards(t.seats->me) || t.board)) end);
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

-- give chips back to the humans at old, forgotten tables, then remove them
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

-- sit at your own table: blinds are sb / 2×sb, buy-in is 100 big blinds (or all your cash if that's less, at least 20 big blinds)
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

-- out of chips at the table: buy in again from your wallet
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

-- nobody is left at the table: if someone who left is still in the hand, play it to the end (they only check or fold), then pay them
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

-- take a player off their table. Their chips go back to their wallet and a hand they're in is folded. Someone who is all in, or who was
-- removed for no activity, stays in the hand instead (checking or folding) and is paid when it ends.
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

-- leave: your chips go back to your wallet
create or replace function public.pk_leave() returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._me(); r jsonb;
begin
  r := public._pk_out(u);
  return jsonb_build_object('table', null, 'left', r, 'cash', (select cash from public.profiles where id = u));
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

create or replace function public.pk_friends() returns jsonb language sql security definer set search_path = public, extensions as $$
  select coalesce(jsonb_agg(jsonb_build_object('nick', pr.nickname, 'sb', t.sb, 'open', (select count(*) from jsonb_array_elements(t.seats) e where (e->>'bot')::boolean and not e ? 'join'))), '[]')
  from public.friendships f join public.profiles pr on pr.id = case when f.a = public._me() then f.b else f.a end
  join public.pk_players pp on pp.user_id = pr.id join public.pk_tables t on t.id = pp.table_id
  where f.status = 'accepted' and public._me() in (f.a, f.b)
    and not exists (select 1 from public.pk_players m where m.user_id = public._me() and m.table_id = t.id) $$;

revoke all on function public._pk_r(int), public._pk_str(int[]), public._pk_rank(int[]), public._pk_name(int), public._pk_bot(int, numeric), public._pk_cards(jsonb),
  public._pk_apply(public.pk_tables, int, text), public._pk_show(public.pk_tables), public._pk_take(public.pk_tables, int), public._pk_next(public.pk_tables),
  public._pk_bmove(public.pk_tables, int), public._pk_deal(public.pk_tables), public._pk_tick(bigint), public._pk_view(bigint, uuid), public._pk_clean(), public._pk_finish(public.pk_tables), public._pk_out(uuid, boolean) from public, anon, authenticated;
grant execute on function public.pk_state(), public.pk_open(numeric), public.pk_rebuy(), public.pk_leave(), public.pk_join(text), public.pk_act(text, numeric), public.pk_friends() to authenticated;
-- ===== No activity at a card table for 15 minutes: you're removed (v8.4, JZ). Activity is a bet, a move or a tap on the table. =====
-- One player per call, so it never waits on two tables at once. who = check just that player.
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
-- "I'm still here": a tap on the table. seen = the player has read that they were removed.
create or replace function public.table_here(seen boolean default false) returns void language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._me();
begin
  update public.bj_players set active = now() where user_id = u;
  update public.pk_players set active = now() where user_id = u;
  if seen then update public.profiles set table_kick = null where id = u; end if;
end $$;
revoke all on function public._table_idle(uuid), public.table_here(boolean) from public, anon, authenticated;
grant execute on function public.table_here(boolean) to authenticated;
------------------------------------------------------------------
-- Guess the close (v8.5). Opens at noon, guesses lock at 8:30 PM, the result is Bitcoin's price at 9 PM. All Central, every day.
-- Change a setting with one line, for example:  update public.app_settings set v = '20:00' where k = 'gc_lock';
------------------------------------------------------------------
insert into public.app_settings values ('gc_open', '12:00'), ('gc_lock', '20:30'), ('gc_end', '21:00'), ('gc_fee', '500'), ('gc_house', '10000') on conflict (k) do nothing;
create or replace function public._gc_num(key text) returns numeric language sql stable security definer set search_path = public as $$
  select v::numeric from public.app_settings where k = key $$;
create or replace function public._gc_at(d date, key text) returns timestamptz language sql stable security definer set search_path = public as $$
  select (d + (select v::time from public.app_settings where k = key)) at time zone 'America/Chicago' $$;
-- Pays out every finished night that still has open guesses. Safe to call often: only one caller works at a time.
create or replace function public._gc_settle() returns void
language plpgsql security definer set search_path = public, extensions as $$
declare d date; e timestamptz; px numeric; fin boolean; best numeric; nw int; cnt int; pot numeric; share numeric; r record;
begin
  if not exists (select 1 from public.guess_entries g where g.status = 'open' and public._gc_at(g.day, 'gc_end') <= now()) then return; end if;
  if not pg_try_advisory_xact_lock(850021) then return; end if;
  for d in select distinct g.day from public.guess_entries g where g.status = 'open' and public._gc_at(g.day, 'gc_end') <= now() order by g.day limit 3 loop
    e := public._gc_at(d, 'gc_end');
    px := round(public._avg60('BTC', e), 2);   -- average over the minute before 9 PM, like the Up/Down rounds
    fin := coalesce((select a.final from public.avg60 a where a.sym = 'BTC' and a.t = e), false);
    if (px is null or not fin) and now() < e + interval '12 hours' then continue; end if;   -- try again on the next call
    select count(*), sum(g.fee) + public._gc_num('gc_house') into cnt, pot from public.guess_entries g where g.day = d and g.status = 'open';
    select min(abs(g.guess - px)) into best from public.guess_entries g join public.profiles p on p.id = g.user_id where g.day = d and g.status = 'open' and not p.banned;
    if px is null or best is null then   -- no price in 12 hours, or nobody who can win: everyone gets their entry back
      update public.profiles p set cash = p.cash + g.fee from public.guess_entries g where g.day = d and g.status = 'open' and g.user_id = p.id;
      update public.guess_entries g set status = 'void', pay = g.fee where g.day = d and g.status = 'open';
      insert into public.guess_days(day, price, n, pot, status) values (d, px, cnt, pot, 'void') on conflict (day) do nothing;
      continue;
    end if;
    select count(*) into nw from public.guess_entries g join public.profiles p on p.id = g.user_id
      where g.day = d and g.status = 'open' and not p.banned and abs(g.guess - px) = best;
    share := floor(pot / nw * 100) / 100;   -- a tie splits the pot evenly
    insert into public.guess_days(day, price, n, pot, status) values (d, px, cnt, pot, 'done') on conflict (day) do nothing;
    for r in select g.user_id, g.fee, (not p.banned and abs(g.guess - px) = best) w from public.guess_entries g join public.profiles p on p.id = g.user_id
             where g.day = d and g.status = 'open' order by g.user_id loop
      update public.guess_entries g set status = case when r.w then 'win' else 'lose' end, pay = case when r.w then share else 0 end where g.day = d and g.user_id = r.user_id;
      if r.w then update public.profiles set cash = cash + share where id = r.user_id; end if;
      perform public._close(r.user_id, 'guess', null, 'Guess the close', r.fee, case when r.w then share else 0 end, case when r.w then 'win' else 'lose' end, null, null, null, false);
    end loop;
  end loop;
end $$;
-- One night's guesses, closest first. Only used once guesses are locked.
create or replace function public._gc_list(d date, px numeric, u uuid) returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  select coalesce(jsonb_agg(jsonb_build_object('nickname', z.nick, 'guess', z.guess, 'me', z.me, 'status', z.status, 'pay', z.pay) order by z.rk), '[]')
  from (select p.nickname::text nick, g.guess, g.user_id is not distinct from u me, g.status, g.pay,
               row_number() over (order by abs(g.guess - coalesce(px, 0)), g.at) rk
        from public.guess_entries g join public.profiles p on p.id = g.user_id where g.day = d and not p.banned) z
  where z.rk <= 100 or z.me $$;
-- Everything the screen needs. Other players' guesses stay secret until the lock, so nobody can copy or undercut one.
create or replace function public.guess_state() returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := auth.uid(); d date := (now() at time zone 'America/Chicago')::date; t1 timestamptz := public._gc_at(d, 'gc_open'); t2 timestamptz := public._gc_at(d, 'gc_lock');
  t3 timestamptz := public._gc_at(d, 'gc_end'); ph text; cnt int; fees numeric; mine record; l record; lp numeric;
begin
  if u is not null then
    begin perform public._gc_settle(); exception when others then raise warning 'gc_settle: %', sqlerrm; end;
  end if;
  select count(*), coalesce(sum(g.fee), 0) into cnt, fees from public.guess_entries g where g.day = d;
  select * into mine from public.guess_entries g where g.day = d and g.user_id = u;
  ph := case when now() < t1 then 'soon' when now() < t2 then 'open' when now() < t3 then 'locked'
             when exists (select 1 from public.guess_entries g where g.day = d and g.status = 'open') then 'closing' else 'done' end;
  select * into l from public.guess_days x order by x.day desc limit 1;
  if ph in ('locked', 'closing') then select c.price into lp from public.price_cache c where c.sym = 'BTC'; end if;
  return jsonb_build_object('now', now(), 'day', d, 'phase', ph, 'open_at', t1, 'lock_at', t2, 'end_at', t3, 'next_open', public._gc_at(d + 1, 'gc_open'),
    'fee', public._gc_num('gc_fee'), 'house', public._gc_num('gc_house'), 'n', cnt, 'pot', fees + public._gc_num('gc_house'),
    'mine', case when mine.day is not null then jsonb_build_object('guess', mine.guess, 'fee', mine.fee, 'status', mine.status, 'pay', mine.pay) end,
    'list', case when ph in ('locked', 'closing') then public._gc_list(d, lp, u) else '[]'::jsonb end,
    'last', case when l.day is not null then jsonb_build_object('day', l.day, 'price', l.price, 'n', l.n, 'pot', l.pot, 'status', l.status, 'at', public._gc_at(l.day, 'gc_end'),
              'list', public._gc_list(l.day, l.price, u)) end,
    'log', coalesce((select jsonb_agg(jsonb_build_object('day', g.day, 'guess', g.guess, 'fee', g.fee, 'status', g.status, 'pay', g.pay, 'price', x.price, 'at', x.closed_at) order by g.day desc)
              from (select * from public.guess_entries where user_id = u and status <> 'open' order by day desc limit 30) g left join public.guess_days x on x.day = g.day), '[]'));
end $$;
-- Enter tonight's game, or change your guess. The entry is paid once; changes are free until the lock.
create or replace function public.guess_enter(guess numeric) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare u uuid := public._play(); d date := (now() at time zone 'America/Chicago')::date; f numeric := public._gc_num('gc_fee'); v numeric := round(guess, 2); c numeric; pr numeric;
begin
  if clock_timestamp() < public._gc_at(d, 'gc_open') then raise exception 'Guess the close opens at noon Central'; end if;
  if clock_timestamp() >= public._gc_at(d, 'gc_lock') then raise exception 'Guesses are locked for tonight'; end if;
  if v is null or v = 'NaN'::numeric or v <= 0 then raise exception 'Enter a price first'; end if;
  select price into pr from public.price_cache where sym = 'BTC' and at > now() - interval '1 day';
  if v > 100000000 or v > pr * 3 or v < pr / 3 then raise exception 'That is too far from Bitcoin''s price. Check your number.'; end if;
  update public.guess_entries g set guess = v, at = now() where g.day = d and g.user_id = u;
  if found then return jsonb_build_object('guess', v, 'changed', true); end if;
  insert into public.guess_entries(day, user_id, guess, fee) values (d, u, v, f) on conflict do nothing;
  if not found then raise exception 'You already entered. Try again to change your guess.'; end if;   -- a double tap
  update public.profiles set cash = cash - f where id = u and cash >= f returning cash into c;
  if not found then raise exception 'Not enough cash. It costs $% to enter.', f; end if;
  return jsonb_build_object('guess', v, 'changed', false, 'cash', c);
end $$;
revoke all on function public._gc_num(text), public._gc_at(date, text), public._gc_settle(), public._gc_list(date, numeric, uuid), public.guess_state(), public.guess_enter(numeric) from public, anon, authenticated;
grant execute on function public.guess_state() to anon, authenticated;
grant execute on function public.guess_enter(numeric) to authenticated;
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
