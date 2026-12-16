import { emailContactInfo } from "../_shared/emailContacts.ts";
import { extractMailContactData } from "../_shared/extractMailContactData.ts";
import { supabaseAdmin } from "../_shared/supabaseAdmin.ts";
import { allowedSenderDomains } from "./event.ts";
import { resendWebhook, WebhookConfigurationError } from "./handler.ts";

const salesId = Deno.env.get("ENGAGEMENT_SALES_ID")?.trim();

Deno.serve(
  resendWebhook({
    secret: Deno.env.get("RESEND_WEBHOOK_SECRET"),
    allowedDomains: allowedSenderDomains(
      Deno.env.get("ENGAGEMENT_FROM_DOMAINS"),
    ),
    async record(recipients, event) {
      if (salesId && !/^[1-9]\d*$/.test(salesId)) {
        throw new WebhookConfigurationError();
      }
      const contacts = extractMailContactData(
        recipients.map((email) => ({ Email: email, Name: "" })),
      );

      // A retry safely skips each recipient already committed.
      const results = await Promise.allSettled(
        contacts.map(async (contact) => {
          const { error } = await supabaseAdmin.rpc("record_email_engagement", {
            p_contact: emailContactInfo(contact),
            p_event: event,
            p_sales_id: salesId || null,
          });
          if (error) throw error;
        }),
      );
      const failure = results.find((result) => result.status === "rejected");
      if (failure) throw failure.reason;
    },
  }),
);
