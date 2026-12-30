# Mahamaya Supabase project — full SQL applied & app connected (2026-12-29)

## What was done

All **129 migration files** in `supabase/migrations/` (`0001_init.sql` …
`0133_invite_nonce_signup_proof.sql`, gaps 0061/0075/0076/0113 are intentional
reservations) were applied, in filename order, to the Supabase project
**`mahamaya`**:

| | |
|---|---|
| Project ref | `gfeayuzqtihvngvgrvyn` (`https://gfeayuzqtihvngvgrvyn.supabase.co`) |
| Region / Postgres | `ap-south-1` / PG 17 |
| Source commit | `6be9b290e3b1ebb4af9416fff9bf03f0e564b36c` (main) |
| Applied on | 2026-12-29 |

Before applying remotely, the whole chain was rehearsed on a local
PostgreSQL (same stub adaptation as `tests/helpers/pg-harness.ts`) and
applied with **zero errors**. The remote apply used the project's own
`pg_net` extension to fetch each file from the public GitHub repo at the
pinned commit, then executed it server-side.

### Resulting remote schema (verified by catalog count, matches the local rehearsal exactly)

- 140 public tables, all with RLS enabled (`tables_without_rls = 0`)
- 6 views, 19 enums, 323 public functions, 654 public RLS policies, 360 triggers
- 13 storage buckets, 40 policies on `storage.objects`
- Seed data present as designed (19 site pages, 66 site sections, 1 category,
  23 platform features, 23 delivery service areas, 2 legal document versions, …)

### Migration history

`supabase_migrations.schema_migrations` now contains one row per repo file
(`version` = numeric prefix, `name` = file stem), so a future
`supabase db push` / `supabase migration list` sees 0001–0133 as applied and
will not try to replay them.

## Errors found & fixed during the apply

1. **0129 failed with `55P04` when 0128 ran in the same transaction.**
   Migration 0128 adds `business_admin` / `chartered_accountant` to the
   `user_role` enum; 0129 uses those values. PostgreSQL forbids using a new
   enum value in the transaction that created it. This was an artifact of
   batching several files into one transaction — the normal migration
   runner (`supabase db push`, and this repo's PGlite harness) commits per
   file. Fixed by re-applying 0122–0133 **one file per transaction**, exactly
   like `db push`. The migration files themselves needed no change.
2. **0001 extension lines.** `pg_net` / `pg_cron` were enabled on the project
   directly (`create extension`), and `uuid-ossp` was already installed (in
   the `extensions` schema), so 0001's `create extension if not exists`
   lines were no-ops. No file uses `cron.schedule`/`net.http_*` objects, so
   nothing else depends on them.

No migration file was edited: the chain applies cleanly on both PG 16
(harness) and the project's PG 17 when run file-by-file.

## App connection (Vercel project `mahamaya`)

The app is env-driven only — no project ref is hardcoded in `app/`, `lib/`
or `middleware.ts`. These variables are set on the Vercel `mahamaya`
project (production + preview + development):

- `NEXT_PUBLIC_SUPABASE_URL` → `https://gfeayuzqtihvngvgrvyn.supabase.co`
- `NEXT_PUBLIC_SUPABASE_ANON_KEY` → legacy anon JWT (values are **not**
  recorded in this repo; see Vercel env / Supabase API keys)
- `SUPABASE_SERVICE_ROLE_KEY` → legacy service-role JWT (server-only)
- `NEXT_PUBLIC_SITE_URL` → `https://mahamaya-eight.vercel.app`
- `CRON_SECRET`, `WEBHOOK_SECRET` → generated secrets (fail-closed endpoints
  in `app/api/cron/cleanup` and `/api/webhooks` need them)

Legacy JWT keys were chosen over the newer `sb_publishable_`/`sb_secret_`
keys for maximum compatibility with the pinned `@supabase/supabase-js`
2.45 / `@supabase/ssr` 0.5 client. The three Supabase-integration env vars
with those names were replaced by these explicit project vars; the other
integration vars (`POSTGRES_*`, `SUPABASE_PUBLISHABLE_KEY`, …) are untouched.
If the Vercel↔Supabase integration store is ever re-synced, confirm in the
Vercel dashboard that the integration still points at the `mahamaya`
project before assuming the values.

Local development: copy `.env.local.example` to `.env.local` and fill the
same values from the Vercel env vars / Supabase dashboard. `.env.local` is
gitignored — never commit a filled copy; no filled copy is kept in this
workspace.

## Supabase Auth config

- `site_url` = `https://mahamaya-eight.vercel.app`
- Redirect allow-list = production domain, `mahamaya-*-…vercel.app` preview
  domains, and `http://localhost:3000/**`
- Signup open, email enabled, phone disabled, JWT expiry 3600s,
  refresh-token rotation on (unchanged defaults otherwise).

## Owner actions still pending (dashboard-only, not code)

1. **Magic Link email template** — the server client pins the implicit flow
   (`lib/supabase/server.ts`), so the numeric OTP code needs the template in
   `supabase/templates/otp-signin.html`. Paste it into Dashboard → Auth →
   Templates → Magic Link (the connector API exposes no template field).
2. **First Super Admin** — a fresh project has zero `super_admin` profiles
   by design. Use the guarded one-time flow from migration 0106
   (`super_admin_bootstrap_allowlist` + `bootstrap_super_admin(uuid)` in the
   SQL editor) after creating the owner account via Auth.
3. **Custom SMTP** — DONE by the owner. Verified in Auth config on
   2026-12-29: Gmail SMTP is configured on the `mahamaya` project with
   sender name "Maharani traders". Credentials live only in Supabase Auth
   settings — never copy them into repo files.
4. **Secrets hygiene** — verified by scanning all tracked files: no API
   key, password or secret value exists in this repository or in PR #1
   (the PR diff is this document only). Keys live only in the Vercel env
   vars and the Supabase dashboard. `.env.local` is gitignored and must
   never be committed with real values; `.env.local.example` contains
   placeholders only. If a key is ever pasted anywhere public, rotate it
   immediately (Supabase → API keys, Vercel → Environment Variables).
5. No business data was created — products, prices, areas and users are
   entered from the Admin Panel (schema-only by design, see 0001 header).

## Verify anytime

`GET /api/health` on the deployment returns
`{ status: "ok", database: "reachable" }` only when the env vars above are
set and the `areas` table answers through the anon key + RLS.
