-- Crypto Rush update v7.8.1: the owner always has every badge. Paste in the SQL Editor and press Run.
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
notify pgrst, 'reload schema';
