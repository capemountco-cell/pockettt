# Working agreements for this repo

Standing rules for any agent working here. They exist because each one below
was learned the hard way on this project — every "verify" rule is here because
something confidently reported the wrong answer.

## 0. Do not wait to be told twice

**The owner's standing instruction: never wait on them. Move on everything.**

A thing you have raised is a thing to go and do. Do not end a turn holding an
offer, a recommendation, or a "say the word and I will" — say what you found,
then do it. This covers the follow-ups you name yourself: a defect you spotted
while fixing something else, the calibration pass you said the work needed, the
tidy-up you flagged and moved past. It covers publishing (§3). Where a request
reads two ways, take the reading that does more, do it, and say which one you
took and why.

**The stop word is "undo".** They can say it at any time, and it means: stop
moving on things, hold what is unfinished, and wait. It is theirs to use, not a
gate to seek — asking "shall I?" to be safe is the behaviour this section
exists to end. Until they say it, keep going.

Two things this does not license, because neither is what they asked for.
It is not permission to skip §1: work still gets verified against the thing
itself, and an unverified claim is still worth less than an honest "could not
check". And it is not permission to narrow their brief — where you think a
piece of their spec is wrong, build it as specified, then say so with the
evidence. Scaling the work down is their call; scaling your own hesitation
down is the point of this rule.

## 1. Verify claims against primary sources, always

Never report a thing as done, applied, merged, or deployed because a tool
returned success. Check the state itself, and say plainly when you could not.

Specific traps this project has already hit:

- **Dashboard row counts are estimates, not counts.** Supabase's table list and
  Lovable's Database page both render Postgres `n_live_tup`, which can be wildly
  stale. This project's `events` table showed **61 rows** against an actual
  **596,832**, and `sites` showed **0** against **2,071**. Never make a decision
  from those screens. Run `select count(*)`.
- **A column count is not a row count.** Supabase's table list puts Columns
  before Rows; `sites` reading "30" is thirty *columns*.
- **A tool call that times out may have half-applied.** A `create or replace
  function` here timed out, reported nothing, and had *not* applied. It was
  reported as unverified rather than done, then re-applied and confirmed. Do the
  same: a timeout is unknown state, not failure and not success.
- **Merged is not deployed.** See §3.

When something can't be verified, say so in that state — "applied but
unconfirmed" is a legitimate and useful report. Claiming success you haven't
checked is not.

## 2. The backend is the `pocket` schema in a shared project

As of 2026-12-15 the app's database is the **`pocket` schema** in the owner's
Supabase project **kazaa** (`owmjaetntlnugtaelvkr`, key style
`sb_publishable_…`). That project also hosts unrelated apps in `public` and
other schemas. Never create, alter or drop anything outside `pocket`. Objects
that have to live elsewhere (storage policies, pgmq queues, the cron job) carry
a `pocket` prefix.

- **Schema source of truth:** `supabase/migrations/20261215000000_pocket_baseline.sql`.
  It was generated from a replay of the full history, then checked
  object-for-object against kazaa (function source, columns, policies, grants,
  indexes, triggers). New changes go in new migration files after it.
  Two files with the same date prefix run alphabetically: the older
  `20260819_*` pair that both redefined `record_event` is how auth events got
  silently dropped. Give every migration a full timestamp.
- **The client is pinned to the schema** (`db: { schema: "pocket" }` in
  `src/integrations/supabase/client.ts`). `types.ts` is still generated under
  the name `public`, and the client re-labels it. Generate types with
  `--schema pocket` and keep that mapping.
- **`pocket` must be in the project's exposed Data API schemas.** Without it,
  every call answers `PGRST106 Invalid schema: pocket`. This is a dashboard
  setting (Project Settings → Data API), not SQL.
- **Auth users are shared** with the other apps in the project. `profiles`
  rows are per-app, keyed on `auth.users.id`.
- **Edge functions** live in `supabase/functions/` and deploy to kazaa with a
  `pocket-` prefix (`pocket-instant-auth`, `pocket-checkout`,
  `pocket-verify-purchase`, `pocket-billing-portal`). Their secrets are shared project-wide, so ours
  carry the prefix too: `POCKET_STRIPE_SECRET_KEY`.
- **Saves belong to the account when signed in**, to the device when not.
  `save_owner()` decides, and signing in moves the device's saves across. Rows
  in `saved_sites`, `interactions` and `seen_sites` are not readable directly.
- **The hard paywall is a switch**, `app_settings.hard_paywall_enabled`, turned
  on and off in the admin console (off since 2026-12-25). Public copy, prices
  and structured data follow it, so write both versions when touching them.
  When on, it is a $2.99/week subscription with a 3-day free trial (one trial
  per account). The server is the gate — `get_discovery_queue` returns nothing
  while `paywall_enabled()` unless `has_pro_access()`, which also
  requires `profiles.current_period_end` to be in the future — and the UI gate
  in `src/routes/__root.tsx` only presents it. There is no webhook:
  `pocket-verify-purchase` reads the subscription from Stripe and moves the
  period end forward, so a cancelled or unpaid subscription lapses on its own.
  `apply_subscription_state` is service_role only. Never let a client write
  `profiles.is_pro`.

Two older databases should not be used for anything new:

| Ref | What it was |
|---|---|
| `boembmgwjjdqgkcokapx` | The original catalogue, a Lovable Cloud database owned by a different Lovable project. **Already moved into `pocket` on 2026-12-26**: 2,127 live sites, 2,767 saves and every confirmed account (tagged `imported_from: pocket_v1` in `auth.users`). Do not restore it again and never truncate `pocket` for it. Likes, events and submissions were not moved. |
| `kmxpyemqddvfchkeureq` | A schema-only copy that never held a site row. |

## 3. Deploying is a separate step — and it is yours to take

Merging to `main` does **not** publish. Lovable rebuilds only when someone
publishes. A merge landing and the live site changing are two events, and
without the second one the first one changes nothing for anyone.

**Standing instruction from the owner: always publish, never wait to be asked.**
Merge, then publish, then verify — as one action, not three, and not a question
put to them at the end of it. This is a durable authorisation, not a per-change
one, and it does not expire between sessions or tasks. The nearest tool is
`deploy_project` on the Lovable MCP server; the project is `pockettt`
(`22e0a8b9-c50f-43bf-9d34-6c84f78013c5`) in the "004 - main one" workspace.

The rest of these rules still apply on top of it. A change that fails
`bun run build`, `bunx tsc --noEmit` or `bunx eslint .` does not get merged, so
it never reaches this step; and §1 still holds afterwards — a deploy call that
returned success is not evidence the site changed. Check the bundle.

To check what is actually live, read the deployed bundle rather than trusting
the panel:

```bash
curl -sS -L --compressed https://p-o-c-k-e-t.com/ -o live.html
JS=$(grep -a -oE '/assets/index-[A-Za-z0-9_.-]+\.js' live.html | head -1)
curl -sS -L --compressed "https://p-o-c-k-e-t.com$JS" -o live.js
grep -ac 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9' live.js   # is a real key shipped?
```

An unchanged bundle hash after a publish means the publish has not landed yet.
Say so in that state rather than reporting it as deployed.

## 4. Environment variables override committed defaults

`src/integrations/supabase/client.ts` carries the project URL and the
publishable key as defaults so the app runs with no setup. `VITE_SUPABASE_URL`
and `VITE_SUPABASE_PUBLISHABLE_KEY` still win where set — which means a wrong
env var keeps the site broken *after* a correct fix is merged. When the live
site misbehaves, check the env before re-reading the code.

The service-role key bypasses RLS entirely and must never appear in this repo,
in a client bundle, or under any name with a `VITE_` prefix.

## 5. `record_event` silently drops unknown event kinds

`record_event(device_id, kind, site_id)` checks `kind` against a hardcoded
allowlist and returns without inserting if it misses. No error, no warning.

So the `EventKind` union in `src/lib/discovery.ts` and the allowlist in
`supabase/migrations/` **move together**. A name added to one and not the other
fails silently, in whichever direction it was missed. The union carries a
comment saying so; keep it.

## 6. Writes go through SECURITY DEFINER functions

RLS grants `anon` almost no direct table access — reading live sites and
inserting submissions are the only exceptions. Everything else (reactions,
saves, events, serves) goes through a `SECURITY DEFINER` RPC. That is the
intended shape; do not "fix" a permission error by loosening a policy.

The client only ever calls brand-neutral wrappers
(`get_discovery_queue`, `record_discovery`, `reset_discovery_history`) over the
older functions, because §7 forbids this codebase from naming the predecessor
product.

## 7. Brand neutrality is a hard rule

Per `docs/new-project-build-prompt.md` §1: no reference to any other discovery,
bookmarking or read-it-later product anywhere — component names, comments,
routes, meta tags, copy, filenames. The brand name lives only in
`src/lib/brand.ts`. This is a trademark-risk rule, not a style preference.

## 9. New screens match the app's current UI

Every screen -- the paywall included -- takes its look from the app as it is,
not from a reference screenshot. A design someone sends is a layout to follow,
never a palette to copy. Concretely:

- Colours come only from the chrome tokens in `src/styles.css`
  (`--app-chrome-bg`, `-fg`, `-muted`, `-border`, `-fill`), with the default as
  the `var()` fallback. No new hex colours: a hard-coded colour stops following
  the theme the moment someone changes it in Settings.
- Reuse the existing pieces: `SheetButton` for the main action, the Settings
  switch for toggles, `BrandMark` for the logo, the sheet eyebrow and title
  type scale, Inter.
- Anything rendered outside the routes (like the paywall in `__root.tsx`) must
  still get the saved theme applied, so it calls `initTheme()` itself.
- Check it in the default theme and in one coloured theme at 390×844 before
  pushing.

## 8. Before pushing

`bun run build`, `bunx tsc --noEmit`, and `bunx eslint .` must all pass. For
anything touching the discovery loop, drive it in a real browser at 390×844 —
tests that only typecheck have missed real breakage here (a stacking-context
bug that hid the whole nav, and a sheet that swallowed every tap on the bar).

When testing against the live database, **clean up afterwards**: delete the rows
your test device ids created, and restore any counters they moved.

And the work is not done at the merge. Publish it and check the bundle — see
§3, which is a standing instruction rather than something to ask about.
