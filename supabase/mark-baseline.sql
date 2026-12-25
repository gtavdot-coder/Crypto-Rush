-- Crypto Rush: run this ONCE in the Supabase SQL Editor, before turning on the GitHub connection.
-- It tells Supabase that everything up to v8.5 is already in this database, so the baseline is not run again.
-- It changes no game tables and no player data. Running it twice is harmless.
create schema if not exists supabase_migrations;
create table if not exists supabase_migrations.schema_migrations (version text not null primary key);
alter table supabase_migrations.schema_migrations add column if not exists statements text[];
alter table supabase_migrations.schema_migrations add column if not exists name text;
do $$ begin
  if to_regclass('public.guess_entries') is null then
    raise exception 'v8.5 is not in this database, so nothing was marked. Check that this is the Crypto Rush project.';
  end if;
  insert into supabase_migrations.schema_migrations(version, name) values ('20261225073000', 'baseline_v8_5') on conflict (version) do nothing;
end $$;
select version, name from supabase_migrations.schema_migrations order by version;
