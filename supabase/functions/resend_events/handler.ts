import { type EngagementEvent, parseEngagementEvent } from "./event.ts";
import { verifiedEventId } from "./signature.ts";

const decoder = new TextDecoder();

export function resendWebhook({
  secret,
  allowedDomains,
  record,
  logError = (emailId) => console.error("Resend webhook failed", emailId),
}: {
  secret: string | undefined;
  allowedDomains: ReadonlySet<string>;
  record: (recipients: string[], event: EngagementEvent) => Promise<void>;
  logError?: (emailId?: string) => void;
}) {
  return async (request: Request): Promise<Response> => {
    let emailId: string | undefined;
    try {
      const body = new Uint8Array(await request.arrayBuffer());
      const eventId = await verifiedEventId(body, request.headers, secret);
      if (!eventId) return new Response("Unauthorized", { status: 401 });
      if (request.method !== "POST") {
        return new Response(null, { status: 405, headers: { Allow: "POST" } });
      }

      const result = parseEngagementEvent(
        JSON.parse(decoder.decode(body)),
        eventId,
        allowedDomains,
      );
      if (result) {
        emailId = result.event.email_id;
        await record(result.recipients, result.event);
      }
      return new Response("OK");
    } catch {
      logError(emailId);
      return new Response("Webhook processing failed", { status: 500 });
    }
  };
}
