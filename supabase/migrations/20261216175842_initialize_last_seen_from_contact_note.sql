CREATE OR REPLACE FUNCTION "public"."handle_contact_note_created_or_updated"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
begin
  if new.track_activity then
    update public.contacts set last_seen = new.date
    where contacts.id = new.contact_id
      and (contacts.last_seen is null or contacts.last_seen < new.date);
  end if;
  return new;
end;
$$;
