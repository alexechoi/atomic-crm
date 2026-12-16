begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
set local timezone = 'UTC';
select no_plan();

insert into auth.users (id, email) values
    ('00000000-0000-4000-8000-000000000211', 'engagement-admin@example.test'),
    ('00000000-0000-4000-8000-000000000212', 'engagement-owner@example.test');
update public.sales set administrator = true
where email = 'engagement-admin@example.test';

create function pg_temp.record(
    p_email_id text, p_type text, p_at timestamptz, p_event_id text,
    p_email text default 'engagement-fixture@gmail.com',
    p_link text default null, p_sales_id bigint default null,
    p_bounce_type text default null
) returns void language sql as $$
    select public.record_email_engagement(
        jsonb_build_object('email', p_email, 'first_name', 'Engagement', 'last_name', 'Fixture'),
        jsonb_build_object(
            'email_id', p_email_id, 'event_id', p_event_id, 'type', p_type,
            'occurred_at', p_at, 'email_created_at', '2026-12-16 10:02:00+00',
            'subject', 'Your weekly update', 'tags', '{"message_id":"weekly-digest"}'::jsonb,
            'link', p_link, 'bounce_type', p_bounce_type
        ),
        p_sales_id
    );
$$;

set local role service_role;
select lives_ok(
    $$select pg_temp.record('out-of-order', 'email.opened', '2026-12-16 14:30Z', 'open-2')$$,
    'can start with an open as the service role'
);
create temp table first_note as
    select note_id, contact_id from public.email_engagement where email_id = 'out-of-order';
select is(
    (select c.last_seen from public.contacts c join first_note f on f.contact_id = c.id),
    null::timestamptz, 'an engagement note does not advance last_seen'
);
select is(
    (select c.company_id from public.contacts c join first_note f on f.contact_id = c.id),
    null::bigint, 'generic mailbox does not get a company'
);
select is(
    (select c.sales_id from public.contacts c join first_note f on f.contact_id = c.id),
    (select id from public.sales where administrator order by id limit 1),
    'defaults to the earliest administrator sales row'
);
select is(
    (select t.name from public.tags t join public.contacts c on t.id = any(c.tags)
     join first_note f on f.contact_id = c.id),
    'Concord Cloud', 'tag is provisioned with the contact'
);

do $$
begin
    perform pg_temp.record('out-of-order', 'email.opened', '2026-12-16 14:45Z', 'open-2');
    perform pg_temp.record('out-of-order', 'email.delivered', '2026-12-16 10:04Z', 'delivered');
    perform pg_temp.record('out-of-order', 'email.sent', '2026-12-16 10:02Z', 'sent');
    perform pg_temp.record('out-of-order', 'email.opened', '2026-12-16 14:20Z', 'open-1');
    perform pg_temp.record('out-of-order', 'email.delivery_delayed', '2026-12-16 10:03Z', 'delayed');
end;
$$;

select is(open_count, 2, 'replayed Svix id is a no-op')
from public.email_engagement where email_id = 'out-of-order';
select is(first_opened_at, '2026-12-16 14:20Z'::timestamptz, 'first open is the earliest')
from public.email_engagement where email_id = 'out-of-order';
select is(last_opened_at, '2026-12-16 14:30Z'::timestamptz, 'last open is the latest')
from public.email_engagement where email_id = 'out-of-order';
select is(sent_at, '2026-12-16 10:02Z'::timestamptz, 'sent recorded after the open')
from public.email_engagement where email_id = 'out-of-order';
select is(delivered_at, '2026-12-16 10:04Z'::timestamptz, 'delivery recorded after the open')
from public.email_engagement where email_id = 'out-of-order';
select is(delivery_delayed_at, '2026-12-16 10:03Z'::timestamptz, 'delay recorded independently')
from public.email_engagement where email_id = 'out-of-order';
select is(note_id, (select note_id from first_note), 'subsequent events update the original note')
from public.email_engagement where email_id = 'out-of-order';

do $$
begin
    perform pg_temp.record('out-of-order', 'email.clicked', '2026-12-16 15:03Z', 'click-2',
        p_link => 'app.getconcord.ai/dashboard/agents');
    perform pg_temp.record('out-of-order', 'email.clicked', '2026-12-16 15:01Z', 'click-1',
        p_link => 'app.getconcord.ai/dashboard/agents');
    perform pg_temp.record('out-of-order', 'email.clicked', '2026-12-16 15:02Z', 'click-3',
        p_link => 'app.getconcord.ai/dashboard');
    perform pg_temp.record('out-of-order', 'email.bounced', '2026-12-16 17:00Z', 'bounce-2',
        p_bounce_type => 'Permanent');
    perform pg_temp.record('out-of-order', 'email.bounced', '2026-12-16 16:00Z', 'bounce-1',
        p_bounce_type => 'Transient');
    perform pg_temp.record('out-of-order', 'email.complained', '2026-12-16 18:00Z', 'complaint');
    perform pg_temp.record('out-of-order', 'email.failed', '2026-12-16 19:00Z', 'failure');
    perform pg_temp.record('out-of-order', 'email.suppressed', '2026-12-16 20:00Z', 'suppression');
end;
$$;

select is(first_clicked_at, '2026-12-16 15:01Z'::timestamptz, 'first click is the earliest')
from public.email_engagement where email_id = 'out-of-order';
select is((clicks->'app.getconcord.ai/dashboard/agents'->>'count')::int, 2, 'counts grouped clicks')
from public.email_engagement where email_id = 'out-of-order';
select is((clicks->'app.getconcord.ai/dashboard/agents'->>'first_at')::timestamptz,
    '2026-12-16 15:01Z'::timestamptz, 'stores the first click for each link')
from public.email_engagement where email_id = 'out-of-order';
select is(bounced_at, '2026-12-16 16:00Z'::timestamptz, 'bounce timestamp recorded')
from public.email_engagement where email_id = 'out-of-order';
select is(bounce_type, 'Transient', 'bounce type corresponds to first bounce')
from public.email_engagement where email_id = 'out-of-order';
select is(complained_at, '2026-12-16 18:00Z'::timestamptz, 'complaint timestamp recorded')
from public.email_engagement where email_id = 'out-of-order';
select is(failed_at, '2026-12-16 19:00Z'::timestamptz, 'failure timestamp recorded')
from public.email_engagement where email_id = 'out-of-order';
select is(suppressed_at, '2026-12-16 20:00Z'::timestamptz, 'suppression timestamp recorded')
from public.email_engagement where email_id = 'out-of-order';
select is(updated_at, '2026-12-16 20:00Z'::timestamptz, 'latest event controls updated_at')
from public.email_engagement where email_id = 'out-of-order';

select is(c.last_seen, '2026-12-16 15:03Z'::timestamptz, 'only clicks advance last_seen and only forward')
from public.contacts c join first_note f on f.contact_id = c.id;
select is(n.text,
    E'📧 Lifecycle email: Your weekly update (weekly-digest)\n'
    || 'Sent 16 Dec 10:02 UTC · Delivered 16 Dec 10:04 UTC'
    || ' · Opened 2× (first 16 Dec 14:20 UTC)'
    || ' · Clicked: app.getconcord.ai/dashboard (1×), app.getconcord.ai/dashboard/agents (2×)'
    || ' · Bounced 16 Dec 16:00 UTC (Transient) · Spam complaint 16 Dec 18:00 UTC'
    || ' · Failed 16 Dec 19:00 UTC · Suppressed 16 Dec 20:00 UTC', 'renders one plain-text summary')
from public.contact_notes n join first_note f on f.note_id = n.id;
select is((select count(*) from public.contact_notes n join first_note f using (contact_id)),
    1::bigint, 'only one note exists for the email and contact');

do $$
begin
    perform pg_temp.record('chronological', 'email.sent', '2026-12-16 10:02Z', 'sent');
    perform pg_temp.record('chronological', 'email.delivery_delayed', '2026-12-16 10:03Z', 'delayed');
end;
$$;
select ok(n.text like '%Delivery delayed%', 'shows the delay while the email is pending')
from public.contact_notes n join public.email_engagement e on e.note_id = n.id
where e.email_id = 'chronological';

do $$
begin
    perform pg_temp.record('chronological', 'email.delivered', '2026-12-16 10:04Z', 'delivered');
    perform pg_temp.record('chronological', 'email.opened', '2026-12-16 14:20Z', 'open-1');
    perform pg_temp.record('chronological', 'email.opened', '2026-12-16 14:30Z', 'open-2');
    perform pg_temp.record('chronological', 'email.clicked', '2026-12-16 15:01Z', 'click-1',
        p_link => 'app.getconcord.ai/dashboard/agents');
    perform pg_temp.record('chronological', 'email.clicked', '2026-12-16 15:02Z', 'click-3',
        p_link => 'app.getconcord.ai/dashboard');
    perform pg_temp.record('chronological', 'email.clicked', '2026-12-16 15:03Z', 'click-2',
        p_link => 'app.getconcord.ai/dashboard/agents');
    perform pg_temp.record('chronological', 'email.bounced', '2026-12-16 16:00Z', 'bounce-1',
        p_bounce_type => 'Transient');
    perform pg_temp.record('chronological', 'email.bounced', '2026-12-16 17:00Z', 'bounce-2',
        p_bounce_type => 'Permanent');
    perform pg_temp.record('chronological', 'email.complained', '2026-12-16 18:00Z', 'complaint');
    perform pg_temp.record('chronological', 'email.failed', '2026-12-16 19:00Z', 'failure');
    perform pg_temp.record('chronological', 'email.suppressed', '2026-12-16 20:00Z', 'suppression');
end;
$$;

select is(
    (select to_jsonb(e) - array['email_id', 'note_id', 'processed_event_ids']
     from public.email_engagement e where email_id = 'chronological'),
    (select to_jsonb(e) - array['email_id', 'note_id', 'processed_event_ids']
     from public.email_engagement e where email_id = 'out-of-order'),
    'chronological and out-of-order delivery converge'
);
select is(
    (select n.text from public.contact_notes n join public.email_engagement e on e.note_id = n.id
     where e.email_id = 'chronological'),
    (select n.text from public.contact_notes n join first_note f on f.note_id = n.id),
    'notes converge regardless of delivery order'
);

select lives_ok(
    $$select pg_temp.record('out-of-order', 'email.opened', '2026-12-16 14:30Z', 'open-2',
        p_email => 'engagement-second@gmail.com',
        p_sales_id => (select id from public.sales where email = 'engagement-owner@example.test'))$$,
    'the same event can be recorded for another recipient'
);
select is(count(distinct note_id), 2::bigint, 'each recipient has its own note')
from public.email_engagement where email_id = 'out-of-order';
select is(c.sales_id, (select id from public.sales where email = 'engagement-owner@example.test'),
    'configured sales id owns newly created contacts')
from public.contacts c where email_jsonb @> '[{"email":"engagement-second@gmail.com"}]';
select is(
    (select c.tags from public.contacts c where email_jsonb @> '[{"email":"engagement-second@gmail.com"}]'),
    (select c.tags from public.contacts c join first_note f on f.contact_id = c.id),
    'uses the existing Concord Cloud tag'
);

-- Postmark uses the same helpers. Default notes still advance last_seen and preserve attachments.
create temp table postmark_fixture as
select public.get_or_create_contact_from_email_info(
    '{"email":"postmark-fixture@company.example","company_name":"Company Fixture","domain":"company.example","website":"https://company.example"}',
    (select id from public.sales where email = 'engagement-owner@example.test'), '2026-12-16 09:00Z'
) as contact_id;

select is(c.last_seen, '2026-12-16 09:00Z'::timestamptz, 'Postmark contacts still initialize last_seen')
from public.contacts c join postmark_fixture f on f.contact_id = c.id;
select is(co.name, 'Company Fixture', 'Postmark helper still creates companies')
from public.companies co join public.contacts c on c.company_id = co.id join postmark_fixture f on f.contact_id = c.id;
select is(
    public.get_or_create_contact_from_email_info(
        '{"email":"POSTMARK-FIXTURE@company.example","company_name":"Company Fixture","domain":"company.example","website":"https://company.example"}',
        (select id from public.sales where email = 'engagement-owner@example.test')
    ),
    (select contact_id from postmark_fixture),
    'shared resolver reuses an existing contact regardless of address case'
);
select lives_ok(
    $$select public.insert_email_contact_note(
        (select contact_id from postmark_fixture),
        (select id from public.sales where email = 'engagement-owner@example.test'),
        'Postmark note', array['{"path":"postmark-fixture"}'::jsonb], '2026-12-16 11:00Z'
    )$$,
    'Postmark still writes ordinary notes'
);
select is(n.attachments[1]->>'path', 'postmark-fixture', 'Postmark attachments are retained')
from public.contact_notes n join postmark_fixture f using (contact_id);
select is(c.last_seen, '2026-12-16 11:00Z'::timestamptz, 'ordinary notes still advance last_seen')
from public.contacts c join postmark_fixture f on f.contact_id = c.id;

-- Verify ordinary notes can initialize activity on contacts created by Resend.
do $$
begin
    perform pg_temp.record('note-activity', 'email.delivered', '2026-12-16 11:00Z', 'delivered',
        p_email => 'engagement-note-activity@gmail.com');
end;
$$;
create temp table note_activity_fixture as
select contact_id, note_id from public.email_engagement where email_id = 'note-activity';
select is(c.last_seen, null::timestamptz, 'delivery leaves a new contact without last_seen')
from public.contacts c join note_activity_fixture f on c.id = f.contact_id;
select is(
    (select count(*) from public.activity_log a join note_activity_fixture f
     on a.id = 'contactNote.' || f.note_id || '.created'),
    0::bigint, 'engagement notes are excluded from the activity log'
);
create temp table manual_note as
select public.insert_email_contact_note(
    (select contact_id from note_activity_fixture),
    (select id from public.sales where email = 'engagement-owner@example.test'),
    'Manual contact note', p_date => '2026-12-16 11:30Z'
) as id;
select is(c.last_seen, '2026-12-16 11:30Z'::timestamptz, 'an ordinary note initializes last_seen')
from public.contacts c join note_activity_fixture f on c.id = f.contact_id;
select is(
    (select count(*) from public.activity_log a join manual_note n
     on a.id = 'contactNote.' || n.id || '.created'),
    1::bigint, 'ordinary notes still appear in the activity log'
);

-- Force a note write to fail after the contact and engagement row are provisioned.
reset role;
alter table public.contact_notes add constraint reject_engagement_fixture
    check (text not like '%Force rollback%') not valid;
set local role service_role;
select throws_ok(
    $$select public.record_email_engagement(
        '{"email":"engagement-rollback@gmail.com"}',
        '{"email_id":"rolled-back","event_id":"rollback","type":"email.sent",
          "occurred_at":"2026-12-16T10:00:00Z","email_created_at":"2026-12-16T10:00:00Z",
          "subject":"Force rollback","tags":{}}'
    )$$,
    '23514', null, 'a failed note write raises a retryable error'
);
select is(
    (select count(*) from public.email_engagement where email_id = 'rolled-back'),
    0::bigint, 'note write failure rolls back engagement state'
);
select is(
    (select count(*) from public.contacts where email_jsonb @> '[{"email":"engagement-rollback@gmail.com"}]'),
    0::bigint, 'note write failure rolls back contact provisioning'
);
reset role;
alter table public.contact_notes drop constraint reject_engagement_fixture;

set local role authenticated;
select is(count(*), 2::bigint, 'authenticated CRM users can read engagement')
from public.email_engagement where email_id = 'out-of-order';
select throws_ok(
    $$update public.email_engagement set open_count = 0 where email_id = 'out-of-order'$$,
    '42501', null, 'authenticated CRM users cannot write engagement'
);
select throws_ok(
    $$select public.record_email_engagement('{}', '{}')$$,
    '42501', null, 'authenticated CRM users cannot invoke the write RPC'
);
select throws_ok(
    $$select private.merge_email_engagement(1, 2)$$,
    '42501', null, 'the merge helper requires an authenticated user'
);
reset role;
set local role anon;
select throws_ok($$select * from public.email_engagement$$, '42501', null, 'anon cannot read engagement');
reset role;

-- Use real webhook events and merge with the same role and claims as the Edge Function.
set local role service_role;
do $$
begin
    perform pg_temp.record('merge-shared', 'email.opened', '2026-12-16 14:00Z', 'same-open',
        p_email => 'engagement-merge-winner@gmail.com');
    perform pg_temp.record('merge-shared', 'email.opened', '2026-12-16 14:00Z', 'same-open',
        p_email => 'engagement-merge-loser@gmail.com');
    perform pg_temp.record('merge-shared', 'email.opened', '2026-12-16 10:00Z', 'early-open',
        p_email => 'engagement-merge-loser@gmail.com');
    perform pg_temp.record('merge-shared', 'email.clicked', '2026-12-16 15:00Z', 'winner-click',
        p_email => 'engagement-merge-winner@gmail.com', p_link => 'app.getconcord.ai/dashboard');
    perform pg_temp.record('merge-shared', 'email.clicked', '2026-12-16 12:00Z', 'loser-click',
        p_email => 'engagement-merge-loser@gmail.com', p_link => 'app.getconcord.ai/dashboard');
    perform pg_temp.record('merge-shared', 'email.clicked', '2026-12-16 13:00Z', 'docs-click',
        p_email => 'engagement-merge-loser@gmail.com', p_link => 'app.getconcord.ai/docs');
    perform pg_temp.record('merge-unique', 'email.sent', '2026-12-16 09:00Z', 'sent',
        p_email => 'engagement-merge-loser@gmail.com');
    perform pg_temp.record('merge-missing-note', 'email.sent', '2026-12-16 09:00Z', 'sent',
        p_email => 'engagement-merge-winner@gmail.com');
    perform pg_temp.record('merge-missing-note', 'email.opened', '2026-12-16 10:00Z', 'opened',
        p_email => 'engagement-merge-loser@gmail.com');
end;
$$;

create temp table merge_fixture as
select
    (select contact_id from public.email_engagement where email_id = 'merge-unique') as loser_id,
    (select c.id from public.contacts c where email_jsonb @> '[{"email":"engagement-merge-winner@gmail.com"}]') as winner_id,
    (select note_id from public.email_engagement where email_id = 'merge-unique') as unique_note,
    (select note_id from public.email_engagement where email_id = 'merge-shared'
        and contact_id = (select id from public.contacts where email_jsonb @> '[{"email":"engagement-merge-loser@gmail.com"}]')) as duplicate_note,
    (select note_id from public.email_engagement where email_id = 'merge-shared'
        and contact_id = (select id from public.contacts where email_jsonb @> '[{"email":"engagement-merge-winner@gmail.com"}]')) as winner_note,
    (select note_id from public.email_engagement where email_id = 'merge-missing-note'
        and contact_id = (select id from public.contacts where email_jsonb @> '[{"email":"engagement-merge-loser@gmail.com"}]')) as fallback_note;
delete from public.contact_notes where id = (
    select e.note_id from public.email_engagement e join merge_fixture f on e.contact_id = f.winner_id
    where e.email_id = 'merge-missing-note'
);
grant select on merge_fixture to authenticated;
reset role;

set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-4000-8000-000000000212';
select is(
    (select public.merge_contacts(loser_id, winner_id) from merge_fixture),
    (select winner_id from merge_fixture),
    'authenticated contact merge succeeds'
);
select is(
    (select count(*) from public.email_engagement where email_id in ('merge-shared', 'merge-unique')
        and contact_id = (select winner_id from merge_fixture)),
    2::bigint, 'moves the loser-only email and consolidates the shared email on the winner'
);
select is(e.note_id, f.unique_note, 'preserves the note ID for the moved email')
from public.email_engagement e cross join merge_fixture f where e.email_id = 'merge-unique';
select is(e.note_id, f.winner_note, 'keeps the winner note for the shared email')
from public.email_engagement e cross join merge_fixture f where e.email_id = 'merge-shared';
select is(
    (select count(*) from public.contact_notes n join merge_fixture f on n.id = f.duplicate_note),
    0::bigint, 'deletes the duplicate note'
);
select is(
    (select count(*) from public.contact_notes n join merge_fixture f on n.contact_id = f.winner_id),
    3::bigint, 'all surviving engagement notes belong to the winner'
);
select is(e.note_id, f.fallback_note, 'retains the loser note when the winner note was deleted')
from public.email_engagement e cross join merge_fixture f where e.email_id = 'merge-missing-note';
select is(open_count, 3, 'adds open counts from both contacts')
from public.email_engagement where email_id = 'merge-shared';
select is(first_opened_at, '2026-12-16 10:00Z'::timestamptz, 'keeps the earliest open')
from public.email_engagement where email_id = 'merge-shared';
select is(last_opened_at, '2026-12-16 14:00Z'::timestamptz, 'keeps the latest open')
from public.email_engagement where email_id = 'merge-shared';
select is(updated_at, '2026-12-16 15:00Z'::timestamptz, 'keeps the latest event timestamp')
from public.email_engagement where email_id = 'merge-shared';
select is(clicks, '{
    "app.getconcord.ai/dashboard": {"count":2,"first_at":"2026-12-16T12:00:00+00:00"},
    "app.getconcord.ai/docs": {"count":1,"first_at":"2026-12-16T13:00:00+00:00"}
}'::jsonb, 'combines click counts and keeps first click times by link')
from public.email_engagement where email_id = 'merge-shared';
select is(processed_event_ids, array['docs-click','early-open','loser-click','same-open','winner-click'],
    'keeps a deterministic union of processed event IDs')
from public.email_engagement where email_id = 'merge-shared';
select ok(n.text like '%Opened 3×%Clicked: app.getconcord.ai/dashboard (2×), app.getconcord.ai/docs (1×)%',
    'renders the merged aggregate in the surviving note')
from public.contact_notes n join merge_fixture f on n.id = f.winner_note;

reset role;
set local role service_role;
do $$
begin
    perform pg_temp.record('merge-shared', 'email.opened', '2026-12-16 10:00Z', 'early-open',
        p_email => 'engagement-merge-loser@gmail.com');
end;
$$;
select is(e.open_count, 3, 'a replay to the loser address stays deduplicated after the merge')
from public.email_engagement e where email_id = 'merge-shared';
do $$
begin
    perform pg_temp.record('merge-shared', 'email.opened', '2026-12-16 16:00Z', 'new-open',
        p_email => 'engagement-merge-loser@gmail.com');
end;
$$;
select is(e.open_count, 4, 'a new event to the loser address updates the retained aggregate')
from public.email_engagement e where email_id = 'merge-shared';
select is(e.note_id, f.winner_note, 'post-merge events update the same note')
from public.email_engagement e cross join merge_fixture f where email_id = 'merge-shared';
reset role;

select * from finish();
rollback;
