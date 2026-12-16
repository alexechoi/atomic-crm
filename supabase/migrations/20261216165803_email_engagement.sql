alter table public.contact_notes add column track_activity boolean not null default true;

CREATE OR REPLACE FUNCTION "public"."handle_contact_note_created_or_updated"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
begin
  if new.track_activity then
    update public.contacts set last_seen = new.date where contacts.id = new.contact_id and contacts.last_seen < new.date;
  end if;
  return new;
end;
$$;

create table public.email_engagement (
    email_id text not null,
    contact_id bigint not null references public.contacts(id) on delete cascade,
    note_id bigint unique references public.contact_notes(id) on delete set null,
    subject text,
    tags jsonb not null default '{}'::jsonb,
    sent_at timestamptz,
    delivered_at timestamptz,
    delivery_delayed_at timestamptz,
    first_opened_at timestamptz,
    last_opened_at timestamptz,
    open_count integer not null default 0,
    first_clicked_at timestamptz,
    clicks jsonb not null default '{}'::jsonb,
    bounced_at timestamptz,
    bounce_type text,
    complained_at timestamptz,
    failed_at timestamptz,
    suppressed_at timestamptz,
    updated_at timestamptz not null,
    processed_event_ids text[] not null default '{}'::text[],
    primary key (email_id, contact_id)
);

create index email_engagement_contact_id_idx on public.email_engagement(contact_id);

alter table public.email_engagement enable row level security;
create policy "Enable read access for authenticated users"
    on public.email_engagement for select to authenticated using (true);
revoke all on public.email_engagement from public, anon, authenticated;
grant select on public.email_engagement to authenticated;
grant select, insert, update, delete on public.email_engagement to service_role;

-- Shared by Postmark and lifecycle webhooks. Lock by normalized email so
-- concurrent deliveries cannot both provision the same contact.
create function public.get_or_create_contact_from_email_info(
    p_contact jsonb,
    p_sales_id bigint,
    p_first_seen timestamptz default now(),
    p_engagement boolean default false
) returns bigint
    language plpgsql
    set search_path = ''
    as $$
declare
    v_email text := lower(p_contact->>'email');
    v_company_name text := p_contact->>'company_name';
    v_contact_id bigint;
    v_company_id bigint;
    v_tags bigint[] := array[]::bigint[];
    v_tag_id bigint;
begin
    perform pg_advisory_xact_lock(hashtextextended('mail-contact:' || v_email, 0));
    select id into v_contact_id
    from public.contacts
    where email_jsonb @> jsonb_build_array(jsonb_build_object('email', v_email))
    order by id limit 1;
    if found then
        return v_contact_id;
    end if;

    -- The shared email address parser omits the company for generic providers.
    if v_company_name is not null then
        perform pg_advisory_xact_lock(hashtextextended('mail-company:' || v_company_name, 0));
        select id into v_company_id
        from public.companies
        where lower(website::text) = lower(p_contact->>'website')
           or name in (v_company_name, p_contact->>'domain')
        order by id limit 1;
        if not found then
            insert into public.companies(name, sales_id, website)
            values (v_company_name, p_sales_id, p_contact->>'website')
            returning id into v_company_id;
        end if;
    end if;

    if p_engagement then
        -- CRM tags are editable and names are not unique.
        perform pg_advisory_xact_lock(hashtextextended('mail-tag:Concord Cloud', 0));
        select id into v_tag_id from public.tags where name = 'Concord Cloud' order by id limit 1;
        if not found then
            insert into public.tags(name, color) values ('Concord Cloud', '#bcd4e6')
            returning id into v_tag_id;
        end if;
        v_tags := array[v_tag_id];
    end if;

    insert into public.contacts(first_name, last_name, email_jsonb, company_id, sales_id, first_seen, last_seen, tags)
    values (p_contact->>'first_name', p_contact->>'last_name',
            jsonb_build_array(jsonb_build_object('email', v_email, 'type', 'Work')),
            v_company_id, p_sales_id, p_first_seen,
            case when not p_engagement then p_first_seen end, v_tags)
    returning id into v_contact_id;
    return v_contact_id;
end;
$$;

create function public.insert_email_contact_note(
    p_contact_id bigint,
    p_sales_id bigint,
    p_text text,
    p_attachments jsonb[] default null,
    p_date timestamptz default now(),
    p_track_activity boolean default true
) returns bigint
    language sql
    set search_path = ''
    as $$
    insert into public.contact_notes(contact_id, sales_id, text, attachments, date, track_activity)
    values (p_contact_id, p_sales_id, p_text, p_attachments, p_date, p_track_activity)
    returning id;
$$;

-- The note is a plain-text projection of the committed aggregate.
create function public.render_email_engagement_note(p_row public.email_engagement)
returns text
    language sql
    stable
    set search_path = ''
    set timezone = 'UTC'
    as $$
    select '📧 Lifecycle email: ' || coalesce(nullif(p_row.subject, ''), '(no subject)')
        || coalesce(' (' || nullif(p_row.tags->>'message_id', '') || ')', '')
        || E'\n'
        || concat_ws(' · ',
            'Sent ' || to_char(p_row.sent_at, 'FMDD Mon HH24:MI') || ' UTC',
            'Delivered ' || to_char(p_row.delivered_at, 'FMDD Mon HH24:MI') || ' UTC',
            'Delivery delayed ' || to_char(p_row.delivery_delayed_at, 'FMDD Mon HH24:MI') || ' UTC',
            case when p_row.open_count > 0 then
                'Opened ' || p_row.open_count || '× (first '
                || to_char(p_row.first_opened_at, 'FMDD Mon HH24:MI') || ' UTC)'
            end,
            case when p_row.clicks <> '{}'::jsonb then
                'Clicked: ' || (select string_agg(key || ' (' || (value->>'count') || '×)', ', ' order by key)
                               from jsonb_each(p_row.clicks))
            when p_row.first_clicked_at is not null then
                'Clicked ' || to_char(p_row.first_clicked_at, 'FMDD Mon HH24:MI') || ' UTC'
            end,
            'Bounced ' || to_char(p_row.bounced_at, 'FMDD Mon HH24:MI') || ' UTC'
                || coalesce(' (' || p_row.bounce_type || ')', ''),
            'Spam complaint ' || to_char(p_row.complained_at, 'FMDD Mon HH24:MI') || ' UTC',
            'Failed ' || to_char(p_row.failed_at, 'FMDD Mon HH24:MI') || ' UTC',
            'Suppressed ' || to_char(p_row.suppressed_at, 'FMDD Mon HH24:MI') || ' UTC'
        );
$$;

create function public.record_email_engagement(
    p_contact jsonb,
    p_event jsonb,
    p_sales_id bigint default null
) returns void
    language plpgsql
    set search_path = ''
    set timezone = 'UTC'
    as $$
declare
    v_email_id text := p_event->>'email_id';
    v_event_id text := p_event->>'event_id';
    v_type text := p_event->>'type';
    v_at timestamptz := (p_event->>'occurred_at')::timestamptz;
    v_link text := p_event->>'link';
    v_bounce_type text := p_event->>'bounce_type';
    v_sales_id bigint;
    v_contact_id bigint;
    v_row public.email_engagement;
    v_note text;
    v_note_date timestamptz;
begin
    if p_sales_id is null then
        select id into v_sales_id from public.sales where administrator order by id limit 1;
    else
        select id into v_sales_id from public.sales where id = p_sales_id;
    end if;
    if v_sales_id is null then
        raise exception 'No engagement sales user found';
    end if;

    v_contact_id := public.get_or_create_contact_from_email_info(
        p_contact, v_sales_id, (p_event->>'email_created_at')::timestamptz, true
    );

    insert into public.email_engagement(email_id, contact_id, updated_at)
    values (v_email_id, v_contact_id, v_at)
    on conflict (email_id, contact_id) do nothing;

    select * into strict v_row from public.email_engagement
    where email_id = v_email_id and contact_id = v_contact_id for update;
    if v_event_id = any(v_row.processed_event_ids) then
        return;
    end if;

    -- Resend repeats message metadata on each event. Merge missing fields and
    -- resolve conflicting values consistently regardless of delivery order.
    v_row.subject := least(v_row.subject, nullif(p_event->>'subject', ''));
    select coalesce(jsonb_object_agg(key, value order by value), '{}'::jsonb)
    into v_row.tags
    from (
        select * from jsonb_each(v_row.tags)
        union all
        select * from jsonb_each(p_event->'tags')
    ) as tag_values;

    case v_type
        when 'email.sent' then v_row.sent_at := least(v_row.sent_at, v_at);
        when 'email.delivered' then v_row.delivered_at := least(v_row.delivered_at, v_at);
        when 'email.delivery_delayed' then v_row.delivery_delayed_at := least(v_row.delivery_delayed_at, v_at);
        when 'email.opened' then
            v_row.first_opened_at := least(v_row.first_opened_at, v_at);
            v_row.last_opened_at := greatest(v_row.last_opened_at, v_at);
            v_row.open_count := v_row.open_count + 1;
        when 'email.clicked' then
            v_row.first_clicked_at := least(v_row.first_clicked_at, v_at);
            if v_link is not null then
                v_row.clicks := jsonb_set(v_row.clicks, array[v_link], jsonb_build_object(
                    'count', coalesce((v_row.clicks->v_link->>'count')::integer, 0) + 1,
                    'first_at', least((v_row.clicks->v_link->>'first_at')::timestamptz, v_at)
                ));
            end if;
            update public.contacts set last_seen = v_at
            where id = v_contact_id and (last_seen is null or last_seen < v_at);
        when 'email.bounced' then
            if v_row.bounced_at is null or v_at < v_row.bounced_at then
                v_row.bounce_type := v_bounce_type;
            elsif v_at = v_row.bounced_at then
                v_row.bounce_type := least(v_row.bounce_type, v_bounce_type);
            end if;
            v_row.bounced_at := least(v_row.bounced_at, v_at);
        when 'email.complained' then v_row.complained_at := least(v_row.complained_at, v_at);
        when 'email.failed' then v_row.failed_at := least(v_row.failed_at, v_at);
        when 'email.suppressed' then v_row.suppressed_at := least(v_row.suppressed_at, v_at);
    end case;

    v_note := public.render_email_engagement_note(v_row);
    v_note_date := least(v_row.sent_at, v_row.delivered_at, v_row.delivery_delayed_at,
        v_row.first_opened_at, v_row.first_clicked_at, v_row.bounced_at,
        v_row.complained_at, v_row.failed_at, v_row.suppressed_at);
    if v_row.note_id is null then
        v_row.note_id := public.insert_email_contact_note(v_contact_id, v_sales_id, v_note, p_date => v_note_date, p_track_activity => false);
    else
        update public.contact_notes set text = v_note, date = v_note_date where id = v_row.note_id;
    end if;

    update public.email_engagement set
        note_id = v_row.note_id,
        subject = v_row.subject,
        tags = v_row.tags,
        sent_at = v_row.sent_at,
        delivered_at = v_row.delivered_at,
        delivery_delayed_at = v_row.delivery_delayed_at,
        first_opened_at = v_row.first_opened_at,
        last_opened_at = v_row.last_opened_at,
        open_count = v_row.open_count,
        first_clicked_at = v_row.first_clicked_at,
        clicks = v_row.clicks,
        bounced_at = v_row.bounced_at,
        bounce_type = v_row.bounce_type,
        complained_at = v_row.complained_at,
        failed_at = v_row.failed_at,
        suppressed_at = v_row.suppressed_at,
        updated_at = greatest(v_row.updated_at, v_at),
        processed_event_ids = array_append(v_row.processed_event_ids, v_event_id)
    where email_id = v_email_id and contact_id = v_contact_id;
end;
$$;

revoke all on function public.get_or_create_contact_from_email_info(jsonb, bigint, timestamptz, boolean) from public, anon, authenticated;
revoke all on function public.insert_email_contact_note(bigint, bigint, text, jsonb[], timestamptz, boolean) from public, anon, authenticated;
revoke all on function public.render_email_engagement_note(public.email_engagement) from public, anon, authenticated;
revoke all on function public.record_email_engagement(jsonb, jsonb, bigint) from public, anon, authenticated;
grant execute on function public.get_or_create_contact_from_email_info(jsonb, bigint, timestamptz, boolean) to service_role;
grant execute on function public.insert_email_contact_note(bigint, bigint, text, jsonb[], timestamptz, boolean) to service_role;
grant execute on function public.render_email_engagement_note(public.email_engagement) to service_role;
grant execute on function public.record_email_engagement(jsonb, jsonb, bigint) to service_role;
