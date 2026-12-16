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
    || 'Sent 16 Dec 10:02 UTC · Delivered 16 Dec 10:04 UTC · Delivery delayed 16 Dec 10:03 UTC'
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
reset role;
set local role anon;
select throws_ok($$select * from public.email_engagement$$, '42501', null, 'anon cannot read engagement');
reset role;

select * from finish();
rollback;
