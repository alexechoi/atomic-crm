# Issue 212 — Resend engagement

- [x] Confirm the CRM schema, Postmark integration, and deployment scope.
- [x] Extract shared contact resolution and note persistence for both webhooks.
- [x] Generate the migration and implement a service-role RPC that atomically merges events, updates the note, and advances `last_seen` on clicks.
- [x] Verify Svix signatures and normalize supported events before calling the RPC.
- [x] Verify webhook handling, SQL transitions and permissions, and CRM regressions locally.
- [x] Write the deployment runbook and prepare the review commits.

A Resend email can have multiple recipients. Store one engagement row and note per email and CRM contact. The contact-note insert trigger needs a transaction-scoped opt-out so it cannot advance `last_seen` for engagement notes.

## Review

- Deno webhook tests passed (18), along with Deno type checks for both webhooks.
- The migration applied to an isolated Supabase database and its pgTAP suite passed (43).
- A local HTTP smoke test exercised duplicate and concurrent events against PostgREST and verified the resulting links, notes, contact activity, and Postmark attachments.
- CRM typecheck and lint passed. With the canonical macOS temp path, the CRM suites passed 717 tests with one skipped.
