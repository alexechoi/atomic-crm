import { MAIL_PROVIDERS } from "./mailProvider.const.ts";
import { supabaseAdmin } from "./supabaseAdmin.ts";

export type EmailContact = {
  email: string;
  firstName: string;
  lastName: string;
  domain: string;
  companyName: string;
  website: string;
};

export function emailContactInfo(contact: EmailContact) {
  return {
    email: contact.email,
    first_name: contact.firstName,
    last_name: contact.lastName,
    domain: contact.domain,
    company_name: MAIL_PROVIDERS.includes(contact.domain)
      ? null
      : contact.companyName,
    website: contact.website,
  };
}

export async function getOrCreateContactFromEmailInfo(
  contact: ReturnType<typeof emailContactInfo>,
  salesId: number,
): Promise<number> {
  const { data, error } = await supabaseAdmin.rpc(
    "get_or_create_contact_from_email_info",
    { p_contact: contact, p_sales_id: salesId },
  );
  if (error) throw error;
  return data;
}

export function addNoteToContact<Attachment>(
  contactId: number,
  salesId: number,
  text: string,
  attachments: Attachment[],
) {
  return supabaseAdmin.rpc("insert_email_contact_note", {
    p_contact_id: contactId,
    p_sales_id: salesId,
    p_text: text,
    p_attachments: attachments,
  });
}
