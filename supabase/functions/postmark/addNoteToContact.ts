import { supabaseAdmin } from "../_shared/supabaseAdmin.ts";
import {
  addNoteToContact as insertNote,
  emailContactInfo,
  type EmailContact,
  getOrCreateContactFromEmailInfo,
} from "../_shared/emailContacts.ts";
import type { Attachment } from "./extractAndUploadAttachments.ts";

export const findActiveSaleByEmail = async (salesEmail: string) => {
  const normalizedEmail = salesEmail.trim().toLowerCase();

  const byPrimaryEmail = await supabaseAdmin
    .from("sales")
    .select("*")
    .eq("email", normalizedEmail)
    .neq("disabled", true)
    .maybeSingle();

  if (byPrimaryEmail.error || byPrimaryEmail.data) {
    return byPrimaryEmail;
  }

  const bySecondaryEmail = await supabaseAdmin
    .from("sales")
    .select("*")
    .contains("secondary_emails", JSON.stringify([normalizedEmail]))
    .neq("disabled", true)
    .order("id", { ascending: true })
    .limit(2);

  if (bySecondaryEmail.error) {
    return { data: null, error: bySecondaryEmail.error };
  }

  const matches = bySecondaryEmail.data ?? [];

  if (matches.length > 1) {
    console.error(
      `Ambiguous sender ${normalizedEmail}: registered as a secondary email by sales ${matches
        .map((sale: { id: number }) => sale.id)
        .join(", ")}. Refusing to attribute the note.`,
    );
    return { data: null, error: null };
  }

  return { data: matches[0] ?? null, error: null };
};

export const addNoteToContact = async ({
  sales,
  salesEmail,
  noteContent,
  attachments,
  ...contact
}: EmailContact & {
  sales: { id: number };
  salesEmail: string;
  noteContent: string;
  attachments: Attachment[];
}) => {
  let contactId: number;
  try {
    contactId = await getOrCreateContactFromEmailInfo(
      emailContactInfo(contact),
      sales.id,
    );
  } catch (error) {
    console.error(
      "Error in getOrCreateContactFromEmailInfo for email:",
      contact.email,
      "sales:",
      salesEmail,
      "error:",
      error,
    );
    return new Response(
      `Could not get or create contact from database, email: ${contact.email}, sales: ${salesEmail}`,
      { status: 500 },
    );
  }

  const { error } = await insertNote(
    contactId,
    sales.id,
    noteContent,
    attachments,
  );
  if (error) {
    return new Response(
      `Could not add note to contact ${contact.email}, sales ${salesEmail}`,
      { status: 500 },
    );
  }

  await supabaseAdmin
    .from("contacts")
    .update({ last_seen: new Date() })
    .eq("id", contactId);
};
