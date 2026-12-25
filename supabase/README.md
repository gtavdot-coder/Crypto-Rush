# Crypto Rush database

Database changes are Supabase migrations in `migrations/`. Once the Supabase GitHub connection is on, merging a pull request into `main` runs any new migration on the live database. Nothing needs to be pasted into the SQL Editor.

| File | What it is |
| --- | --- |
| `migrations/20261225073000_baseline_v8_5.sql` | The whole database as of v8.5. Never edit it. |
| `migrations/<time>_<name>.sql` | One file for each later change. |
| `mark-baseline.sql` | Run once, by hand, before turning the connection on. |
| `setup.sql` | The full current copy of the database code, for reading and testing. |
| `update-v*.sql` | Old hand-run updates. All of them are already in the live database. **Never run them again:** they would undo newer changes. |

## Turning it on (once)

1. Run `mark-baseline.sql` in the Supabase SQL Editor. It records the baseline as already applied.
2. In Supabase, open Project Settings > Integrations > GitHub, and connect this repository.
3. Set **Working directory** to `.` and the production branch to `main`. Turn on **Deploy to production**, and leave **Automatic branching** off (it needs a paid plan).

## Making a change

1. Add `migrations/YYYYMMDDHHMMSS_short_name.sql` (UTC time, later than every existing file) with only what changes. `npx supabase migration new short_name` makes the file for you.
2. Make the same change in `setup.sql`, so it stays the full copy.
3. Test the migration on a local copy, then open a pull request. Merging it changes the live database.

Rules:

- Never edit, rename or delete a migration that has been merged. Fix a mistake with a new migration.
- Each file runs in one transaction, so a failed migration changes nothing. Don't use statements that can't run in a transaction, such as `create index concurrently`.
- Use `create or replace function` with the newest version of the function, and end with `notify pgrst, 'reload schema';`.
- Keep player data. This repository is public, so never put emails, passwords or keys in a migration.
