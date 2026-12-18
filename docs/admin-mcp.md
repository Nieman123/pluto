# Pluto admin connector for Claude

Claude can read and edit festival content and read ticket numbers through a
custom connector served at `https://pluto.events/mcp` (staging:
`https://pluto-staging-92eb7.web.app/mcp`). Code: `functions/src/admin-mcp/`.

## What it can do

| Area | Read | Change |
| - | - | - |
| Lineup, schedule, vendors, info pages | yes | add, edit, remove (preview first) |
| Festival updates | yes | post now or schedule for later, with or without push |
| Ticket sales and check-ins | capacity left, ticket types, sales totals, arrivals | never |
| Orders, refunds, payments, tickets, user accounts, festival settings, stages, map | no | no |

There are no tools for the last row at all, so no prompt can reach them.

## Who can use it

Two lists, both required, checked on **every** request:

1. `adminUsers/{uid}` (already used by the admin panel), and
2. `mcpAdmins/{uid}` with `enabled: true`.

`mcpAdmins` can only be edited in the Firebase console (Firestore rules block
the app, including admins). To grant access: Firebase console → Authentication
→ copy the person's User UID → Firestore → `mcpAdmins` → add a document with
that UID as its ID and a boolean field `enabled` = `true`. To remove access,
set `enabled` to `false` or delete the document; it takes effect on the next
request.

## How sign-in works

- Connecting opens a Pluto page that asks for a fresh Google sign-in (nothing is
  remembered) and shows what Claude will be allowed to do. Only after **Allow**
  does Claude get a one-time code.
- Only Claude's own callback address (`claude.ai` / `claude.com`) is accepted,
  so a code can't be sent anywhere else. PKCE is required.
- Claude gets a 1-hour access token and a 30-day refresh token. Only SHA-256
  hashes are stored. Refresh tokens rotate on every use, and if an old one is
  ever replayed the whole connection is revoked.
- Disconnecting in Claude, or removing someone from either list, ends access.

## How changes work

1. Claude reads current content, then calls `preview_changes` with every edit
   for one request in one batch. Nothing is written yet.
2. The preview lists each change in plain words (e.g. `Sat 9:00 PM · Main
   Stage → Sat 11:00 PM · Forest`), warnings such as stage overlaps, and how
   many push notifications it would cause. It's valid for 15 minutes.
3. Claude must show the preview and wait for a "yes" before calling
   `apply_change`. For an extra lock, set `apply_change` to "Always ask" in
   Claude's connector settings so Claude also asks before each apply.
4. Apply writes everything in one transaction, or nothing. If anyone edited
   any of those items after the preview (e.g. in the admin panel), it refuses
   and asks for a fresh preview.
5. `preview_undo` + `apply_change` restores everything a change touched,
   including deleted items, with their original IDs (so people's starred sets
   survive). It refuses if those items were edited again since. Pushes that
   already went out can't be recalled.

Moving a published set while the festival is live sends the existing "time
change" push to people who starred it, same as editing in the admin panel.
Scheduled updates are posted by the 5-minute festival worker, so they go out
within 5 minutes of their time.

## What gets logged

- `mcpChanges`: every preview and change: who, when, summary, exact before and
  after values, status (`previewed`, `applied`, `undone`, `conflict`). Applied
  changes are kept; unapplied previews are deleted after 7 days.
- `mcpAuditLog`: every sign-in, refusal and tool call (reads included), with
  account, IP and outcome. Kept about 13 months.
- Cloud Logging: the same events under `admin-mcp`.
- Edited items carry `lastEditedBy: { via: 'claude', email, changeId }`.

## Set up (staging first)

1. Deploy (the release workflow includes `adminMcp`, Hosting rewrites and TTL policies).
2. Add yourself to `mcpAdmins` in that project (above).
3. Claude → Settings → Connectors → Add custom connector → paste the `/mcp`
   URL → Connect → sign in with Google → Allow.
4. Try: "What's on the Manafest schedule Saturday?", then paste a change.
