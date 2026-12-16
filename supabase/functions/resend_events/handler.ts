import {
  type EngagementEvent,
  InvalidEngagementEvent,
  parseEngagementEvent,
} from "./event.ts";
import { verifiedEventId } from "./signature.ts";

const decoder = new TextDecoder();
const MAX_BODY_BYTES = 256 * 1024;

type WebhookFailure = {
  emailId?: string;
  errorClass: "request" | "configuration" | "database";
  code?: string;
};

export class WebhookConfigurationError extends Error {}

function errorCode(error: unknown): string | undefined {
  const code =
    error && typeof error === "object" && "code" in error
      ? error.code
      : undefined;
  if (
    typeof code === "string" &&
    /^(?:[A-Z0-9]{5}|PGRST[0-9]{3})$/.test(code)
  ) {
    return code;
  }
}

export function resendWebhook({
  secret,
  allowedDomains,
  record,
  logError = (failure) => console.error("Resend webhook failed", failure),
  logWarning = (reason, emailId) =>
    console.warn("Ignored malformed Resend webhook", { reason, emailId }),
}: {
  secret: string | undefined;
  allowedDomains: ReadonlySet<string>;
  record: (recipients: string[], event: EngagementEvent) => Promise<void>;
  logError?: (failure: WebhookFailure) => void;
  logWarning?: (reason: string, emailId?: string) => void;
}) {
  return async (request: Request): Promise<Response> => {
    if (Number(request.headers.get("Content-Length")) > MAX_BODY_BYTES) {
      return new Response("Payload too large", { status: 413 });
    }

    let emailId: string | undefined;
    let errorClass: WebhookFailure["errorClass"] = "request";
    try {
      const body = new Uint8Array(await request.arrayBuffer());
      errorClass = "configuration";
      const eventId = await verifiedEventId(body, request.headers, secret);
      if (!eventId) return new Response("Unauthorized", { status: 401 });
      if (request.method !== "POST") {
        return new Response(null, { status: 405, headers: { Allow: "POST" } });
      }

      errorClass = "request";
      let payload: unknown;
      try {
        payload = JSON.parse(decoder.decode(body));
      } catch {
        logWarning("invalid_json");
        return new Response("OK");
      }

      const result = parseEngagementEvent(payload, eventId, allowedDomains);
      if (result) {
        emailId = result.event.email_id;
        errorClass = "database";
        await record(result.recipients, result.event);
      }
      return new Response("OK");
    } catch (error) {
      if (error instanceof InvalidEngagementEvent) {
        logWarning(error.reason, error.emailId);
        return new Response("OK");
      }

      logError({
        emailId,
        errorClass:
          error instanceof WebhookConfigurationError
            ? "configuration"
            : errorClass,
        code: errorCode(error),
      });
      return new Response("Webhook processing failed", { status: 500 });
    }
  };
}
