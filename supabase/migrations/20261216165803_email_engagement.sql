alter table public.contact_notes add column track_activity boolean not null default true;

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
    v_locked_contact_id bigint;
    v_company_id bigint;
    v_tags bigint[] := array[]::bigint[];
    v_tag_id bigint;
begin
    perform pg_advisory_xact_lock(hashtextextended('mail-contact:' || v_email, 0));
    loop
        select id into v_contact_id
        from public.contacts
        where email_jsonb @> jsonb_build_array(jsonb_build_object('email', v_email))
        order by id limit 1;
        exit when not found;

        -- If a merge removes this contact while we wait, look up its new owner.
        select id into v_locked_contact_id from public.contacts
        where id = v_contact_id for key share;
        if found then
            return v_locked_contact_id;
        end if;
    end loop;

    -- The shared email address parser omits the company for generic providers.
    if v_company_name is not null then
        select id into v_company_id
        from public.companies
        where lower(website::text) = lower(p_contact->>'website')
           or name in (v_company_name, p_contact->>'domain')
        order by id limit 1;
        if not found then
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
    end if;

    if p_engagement then
        -- CRM tags are editable and names are not unique.
        select id into v_tag_id from public.tags where name = 'Concord Cloud' order by id limit 1;
        if not found then
            perform pg_advisory_xact_lock(hashtextextended('mail-tag:Concord Cloud', 0));
            select id into v_tag_id from public.tags where name = 'Concord Cloud' order by id limit 1;
            if not found then
                insert into public.tags(name, color) values ('Concord Cloud', '#bcd4e6')
                returning id into v_tag_id;
            end if;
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
            case when p_row.delivered_at is null then
                'Delivery delayed ' || to_char(p_row.delivery_delayed_at, 'FMDD Mon HH24:MI') || ' UTC'
            end,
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

create function private.email_engagement_note_date(p_row public.email_engagement)
returns timestamptz
    language sql
    immutable
    set search_path = ''
    as $$
    select least(p_row.sent_at, p_row.delivered_at, p_row.delivery_delayed_at,
        p_row.first_opened_at, p_row.first_clicked_at, p_row.bounced_at,
        p_row.complained_at, p_row.failed_at, p_row.suppressed_at);
$$;

create function private.merge_email_engagement_tags(p_first jsonb, p_second jsonb)
returns jsonb
    language sql
    immutable
    set search_path = ''
    as $$
    select coalesce(jsonb_object_agg(key, value order by value), '{}'::jsonb)
    from (
        select * from jsonb_each(p_first)
        union all
        select * from jsonb_each(p_second)
    ) as tag_values;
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
    v_row.tags := private.merge_email_engagement_tags(v_row.tags, p_event->'tags');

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
    v_note_date := private.email_engagement_note_date(v_row);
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

-- Both merge paths lock the contacts before calling this helper and move the
-- surviving notes to the winner afterward. Engagement writes remain private.
create function private.merge_email_engagement(p_loser_id bigint, p_winner_id bigint)
returns void
    language plpgsql
    security definer
    set search_path = ''
    set timezone = 'UTC'
    as $$
declare
    v_loser public.email_engagement;
    v_winner public.email_engagement;
begin
    if current_setting('role', true) = 'authenticated' and auth.uid() is null then
        raise insufficient_privilege;
    end if;
    if p_loser_id = p_winner_id then
        raise exception 'Cannot merge a contact with itself';
    end if;

    for v_loser in
        select * from public.email_engagement where contact_id = p_loser_id
    loop
        select * into v_winner from public.email_engagement
        where contact_id = p_winner_id and email_id = v_loser.email_id;
        if not found then
            update public.email_engagement set contact_id = p_winner_id
            where contact_id = p_loser_id and email_id = v_loser.email_id;
            continue;
        end if;

        delete from public.email_engagement
        where contact_id = p_loser_id and email_id = v_loser.email_id;

        update public.email_engagement set
            note_id = coalesce(v_winner.note_id, v_loser.note_id),
            subject = least(v_winner.subject, v_loser.subject),
            tags = private.merge_email_engagement_tags(v_winner.tags, v_loser.tags),
            sent_at = least(v_winner.sent_at, v_loser.sent_at),
            delivered_at = least(v_winner.delivered_at, v_loser.delivered_at),
            delivery_delayed_at = least(v_winner.delivery_delayed_at, v_loser.delivery_delayed_at),
            first_opened_at = least(v_winner.first_opened_at, v_loser.first_opened_at),
            last_opened_at = greatest(v_winner.last_opened_at, v_loser.last_opened_at),
            open_count = v_winner.open_count + v_loser.open_count,
            first_clicked_at = least(v_winner.first_clicked_at, v_loser.first_clicked_at),
            clicks = (
                select coalesce(jsonb_object_agg(key, jsonb_build_object(
                    'count', total, 'first_at', first_at
                )), '{}'::jsonb)
                from (
                    select key, sum((value->>'count')::integer) as total,
                        min((value->>'first_at')::timestamptz) as first_at
                    from (
                        select * from jsonb_each(v_winner.clicks)
                        union all
                        select * from jsonb_each(v_loser.clicks)
                    ) as link_values
                    group by key
                ) as grouped_clicks
            ),
            bounce_type = case
                when v_loser.bounced_at is null then v_winner.bounce_type
                when v_winner.bounced_at is null or v_loser.bounced_at < v_winner.bounced_at
                    then v_loser.bounce_type
                when v_loser.bounced_at = v_winner.bounced_at
                    then least(v_winner.bounce_type, v_loser.bounce_type)
                else v_winner.bounce_type
            end,
            bounced_at = least(v_winner.bounced_at, v_loser.bounced_at),
            complained_at = least(v_winner.complained_at, v_loser.complained_at),
            failed_at = least(v_winner.failed_at, v_loser.failed_at),
            suppressed_at = least(v_winner.suppressed_at, v_loser.suppressed_at),
            updated_at = greatest(v_winner.updated_at, v_loser.updated_at),
            processed_event_ids = array(
                select distinct event_id
                from unnest(v_winner.processed_event_ids || v_loser.processed_event_ids) as ids(event_id)
                order by event_id
            )
        where contact_id = p_winner_id and email_id = v_loser.email_id
        returning * into v_winner;

        if v_winner.note_id is not null then
            update public.contact_notes
            set text = public.render_email_engagement_note(v_winner),
                date = private.email_engagement_note_date(v_winner)
            where id = v_winner.note_id;
        end if;
        if v_loser.note_id is distinct from v_winner.note_id then
            delete from public.contact_notes where id = v_loser.note_id;
        end if;
    end loop;
end;
$$;

grant usage on schema private to authenticated, service_role;
revoke all on function private.email_engagement_note_date(public.email_engagement) from public, anon, authenticated;
revoke all on function private.merge_email_engagement_tags(jsonb, jsonb) from public, anon, authenticated;
revoke all on function private.merge_email_engagement(bigint, bigint) from public, anon;
grant execute on function private.email_engagement_note_date(public.email_engagement) to service_role;
grant execute on function private.merge_email_engagement_tags(jsonb, jsonb) to service_role;
grant execute on function private.merge_email_engagement(bigint, bigint) to authenticated, service_role;

revoke all on function public.get_or_create_contact_from_email_info(jsonb, bigint, timestamptz, boolean) from public, anon, authenticated;
revoke all on function public.insert_email_contact_note(bigint, bigint, text, jsonb[], timestamptz, boolean) from public, anon, authenticated;
revoke all on function public.render_email_engagement_note(public.email_engagement) from public, anon, authenticated;
revoke all on function public.record_email_engagement(jsonb, jsonb, bigint) from public, anon, authenticated;
grant execute on function public.get_or_create_contact_from_email_info(jsonb, bigint, timestamptz, boolean) to service_role;
grant execute on function public.insert_email_contact_note(bigint, bigint, text, jsonb[], timestamptz, boolean) to service_role;
grant execute on function public.render_email_engagement_note(public.email_engagement) to service_role;
grant execute on function public.record_email_engagement(jsonb, jsonb, bigint) to service_role;

CREATE OR REPLACE FUNCTION "public"."merge_contacts"("loser_id" bigint, "winner_id" bigint) RETURNS bigint
    LANGUAGE "plpgsql"
    SET "search_path" TO 'public'
    AS $$
DECLARE
  winner_contact contacts%ROWTYPE;
  loser_contact contacts%ROWTYPE;
  deal_record RECORD;
  merged_emails jsonb;
  merged_phones jsonb;
  merged_tags bigint[];
  winner_emails jsonb;
  loser_emails jsonb;
  winner_phones jsonb;
  loser_phones jsonb;
  email_map jsonb;
  phone_map jsonb;
BEGIN
  IF loser_id = winner_id THEN
    RAISE EXCEPTION 'Cannot merge a contact with itself';
  END IF;

  -- Lock in ID order before moving records or reading the contact data.
  PERFORM id FROM contacts WHERE id IN (loser_id, winner_id) ORDER BY id FOR UPDATE;

  SELECT * INTO winner_contact FROM contacts WHERE id = winner_id;
  SELECT * INTO loser_contact FROM contacts WHERE id = loser_id;

  IF winner_contact IS NULL OR loser_contact IS NULL THEN
    RAISE EXCEPTION 'Contact not found';
  END IF;

  -- 1. Reassign tasks from loser to winner
  UPDATE tasks SET contact_id = winner_id WHERE contact_id = loser_id;

  PERFORM private.merge_email_engagement(loser_id, winner_id);

  -- 2. Reassign contact notes from loser to winner
  UPDATE contact_notes SET contact_id = winner_id WHERE contact_id = loser_id;

  -- 3. Update deals - replace loser with winner in contact_ids array
  FOR deal_record IN
    SELECT id, contact_ids
    FROM deals
    WHERE contact_ids @> ARRAY[loser_id]
  LOOP
    UPDATE deals
    SET contact_ids = (
      SELECT ARRAY(
        SELECT DISTINCT unnest(
          array_remove(deal_record.contact_ids, loser_id) || ARRAY[winner_id]
        )
      )
    )
    WHERE id = deal_record.id;
  END LOOP;

  -- 4. Merge contact data

  -- Get email arrays
  winner_emails := COALESCE(winner_contact.email_jsonb, '[]'::jsonb);
  loser_emails := COALESCE(loser_contact.email_jsonb, '[]'::jsonb);

  -- Merge emails with deduplication by email address
  -- Build a map of email -> email object, then convert back to array
  email_map := '{}'::jsonb;

  -- Add winner emails to map
  IF jsonb_array_length(winner_emails) > 0 THEN
    FOR i IN 0..jsonb_array_length(winner_emails)-1 LOOP
      email_map := email_map || jsonb_build_object(
        winner_emails->i->>'email',
        winner_emails->i
      );
    END LOOP;
  END IF;

  -- Add loser emails to map (won't overwrite existing keys)
  IF jsonb_array_length(loser_emails) > 0 THEN
    FOR i IN 0..jsonb_array_length(loser_emails)-1 LOOP
      IF NOT email_map ? (loser_emails->i->>'email') THEN
        email_map := email_map || jsonb_build_object(
          loser_emails->i->>'email',
          loser_emails->i
        );
      END IF;
    END LOOP;
  END IF;

  -- Convert map back to array
  merged_emails := (SELECT jsonb_agg(value) FROM jsonb_each(email_map));
  merged_emails := COALESCE(merged_emails, '[]'::jsonb);

  -- Get phone arrays
  winner_phones := COALESCE(winner_contact.phone_jsonb, '[]'::jsonb);
  loser_phones := COALESCE(loser_contact.phone_jsonb, '[]'::jsonb);

  -- Merge phones with deduplication by number
  phone_map := '{}'::jsonb;

  -- Add winner phones to map
  IF jsonb_array_length(winner_phones) > 0 THEN
    FOR i IN 0..jsonb_array_length(winner_phones)-1 LOOP
      phone_map := phone_map || jsonb_build_object(
        winner_phones->i->>'number',
        winner_phones->i
      );
    END LOOP;
  END IF;

  -- Add loser phones to map (won't overwrite existing keys)
  IF jsonb_array_length(loser_phones) > 0 THEN
    FOR i IN 0..jsonb_array_length(loser_phones)-1 LOOP
      IF NOT phone_map ? (loser_phones->i->>'number') THEN
        phone_map := phone_map || jsonb_build_object(
          loser_phones->i->>'number',
          loser_phones->i
        );
      END IF;
    END LOOP;
  END IF;

  -- Convert map back to array
  merged_phones := (SELECT jsonb_agg(value) FROM jsonb_each(phone_map));
  merged_phones := COALESCE(merged_phones, '[]'::jsonb);

  -- Merge tags (remove duplicates)
  merged_tags := ARRAY(
    SELECT DISTINCT unnest(
      COALESCE(winner_contact.tags, ARRAY[]::bigint[]) ||
      COALESCE(loser_contact.tags, ARRAY[]::bigint[])
    )
  );

  -- 5. Update winner with merged data
  UPDATE contacts SET
    avatar = COALESCE(winner_contact.avatar, loser_contact.avatar),
    gender = COALESCE(winner_contact.gender, loser_contact.gender),
    first_name = COALESCE(winner_contact.first_name, loser_contact.first_name),
    last_name = COALESCE(winner_contact.last_name, loser_contact.last_name),
    title = COALESCE(winner_contact.title, loser_contact.title),
    company_id = COALESCE(winner_contact.company_id, loser_contact.company_id),
    email_jsonb = merged_emails,
    phone_jsonb = merged_phones,
    linkedin_url = COALESCE(winner_contact.linkedin_url, loser_contact.linkedin_url),
    background = COALESCE(winner_contact.background, loser_contact.background),
    has_newsletter = COALESCE(winner_contact.has_newsletter, loser_contact.has_newsletter),
    first_seen = LEAST(COALESCE(winner_contact.first_seen, loser_contact.first_seen), COALESCE(loser_contact.first_seen, winner_contact.first_seen)),
    last_seen = GREATEST(COALESCE(winner_contact.last_seen, loser_contact.last_seen), COALESCE(loser_contact.last_seen, winner_contact.last_seen)),
    sales_id = COALESCE(winner_contact.sales_id, loser_contact.sales_id),
    tags = merged_tags
  WHERE id = winner_id;

  -- 6. Delete loser contact
  DELETE FROM contacts WHERE id = loser_id;

  RETURN winner_id;
END;
$$;

create or replace view public.activity_log with (security_invoker = on) as
select
    ('company.' || c.id || '.created') as id,
    'company.created' as type,
    c.created_at as date,
    c.id as company_id,
    c.sales_id,
    to_json(c.*) as company,
    null::json as contact,
    null::json as deal,
    null::json as contact_note,
    null::json as deal_note
from public.companies c
union all
select
    ('contact.' || co.id || '.created') as id,
    'contact.created' as type,
    co.first_seen as date,
    co.company_id,
    co.sales_id,
    null::json as company,
    to_json(co.*) as contact,
    null::json as deal,
    null::json as contact_note,
    null::json as deal_note
from public.contacts co
union all
select
    ('contactNote.' || cn.id || '.created') as id,
    'contactNote.created' as type,
    cn.date,
    co.company_id,
    cn.sales_id,
    null::json as company,
    null::json as contact,
    null::json as deal,
    to_json(cn.*) as contact_note,
    null::json as deal_note
from public.contact_notes cn
    left join public.contacts co on co.id = cn.contact_id
where cn.track_activity
union all
select
    ('deal.' || d.id || '.created') as id,
    'deal.created' as type,
    d.created_at as date,
    d.company_id,
    d.sales_id,
    null::json as company,
    null::json as contact,
    to_json(d.*) as deal,
    null::json as contact_note,
    null::json as deal_note
from public.deals d
union all
select
    ('dealNote.' || dn.id || '.created') as id,
    'dealNote.created' as type,
    dn.date,
    d.company_id,
    dn.sales_id,
    null::json as company,
    null::json as contact,
    null::json as deal,
    null::json as contact_note,
    to_json(dn.*) as deal_note
from public.deal_notes dn
    left join public.deals d on d.id = dn.deal_id;
