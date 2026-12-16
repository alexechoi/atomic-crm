# Resend lifecycle email engagement

Resend sends signed events directly to Atomic CRM. The function adds one note per
Resend email and CRM contact and keeps the note current as new events arrive.
If an event lists multiple recipients, the function records it for each contact
once. The event payload supplies the recipient list for attribution. Engagement
notes appear on contact pages and stay out of the dashboard and activity log.

## Deploy to Concord CRM

From an approved revision, preview and apply both migrations in order before
deploying the Edge Functions.

1. `20261216165803_email_engagement.sql`
2. `20261216175842_initialize_last_seen_from_contact_note.sql`

```sh
supabase link --project-ref iwnhxhygtmqmkuxplohq
supabase db push --dry-run
supabase db push
supabase functions deploy merge_contacts --project-ref iwnhxhygtmqmkuxplohq
supabase functions deploy resend_events --no-verify-jwt --project-ref iwnhxhygtmqmkuxplohq
```

In Resend, create a separate webhook for
`https://iwnhxhygtmqmkuxplohq.supabase.co/functions/v1/resend_events`. Subscribe
to `email.sent`, `email.delivered`, `email.delivery_delayed`, `email.opened`,
`email.clicked`, `email.bounced`, `email.complained`, `email.failed`, and
`email.suppressed`. Copy this webhook's Svix signing secret from Resend into a
local, private env file outside the repository:

```dotenv
RESEND_WEBHOOK_SECRET=whsec_<signing-secret-from-this-webhook>
# Optional comma-separated list of exact sender domains:
# ENGAGEMENT_FROM_DOMAINS=updates.getconcord.ai
# Optional Atomic CRM sales.id for ownership and note attribution:
# ENGAGEMENT_SALES_ID=<sales-row-id>
```

Load the file into the Edge Function environment:

```sh
supabase secrets set --env-file /path/to/private/resend-engagement.env --project-ref iwnhxhygtmqmkuxplohq
```

Use the earliest administrator sales row, by ascending `sales.id`, by leaving
`ENGAGEMENT_SALES_ID` unset. New recipients receive the **Concord Cloud** tag.
The default sender domain is `updates.getconcord.ai`. Supabase supplies the
function's `SUPABASE_URL` and `SUPABASE_SERVICE_ROLE_KEY`.

Enable open and click tracking in Resend for `updates.getconcord.ai`. Send
a lifecycle email to a controlled test contact, then open it and click a tracked
link. Check the CRM contact for a single note showing the send, delivery, open,
and click. Replay a delivery from the Resend dashboard and confirm that the
note ID and counts stay the same.

## Local tests

With Deno installed, run the webhook tests from the repository root. Run the
database tests against a local Supabase instance after applying both migrations.

```sh
deno test --no-lock supabase/functions/resend_events/webhook_test.ts
supabase test db --local
```
