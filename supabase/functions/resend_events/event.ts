const eventTypes = [
  "email.sent",
  "email.delivered",
  "email.delivery_delayed",
  "email.opened",
  "email.clicked",
  "email.bounced",
  "email.complained",
  "email.failed",
  "email.suppressed",
] as const;

type EventType = (typeof eventTypes)[number];
const supportedTypes: ReadonlySet<string> = new Set(eventTypes);

export type EngagementEvent = {
  type: EventType;
  email_id: string;
  event_id: string;
  occurred_at: string;
  email_created_at: string;
  subject: string | null;
  tags: Record<string, string>;
  link: string | null;
  bounce_type: string | null;
};

type InvalidEventReason =
  | "invalid_payload"
  | "missing_email_id"
  | "invalid_sender"
  | "invalid_recipients"
  | "invalid_timestamp";

export class InvalidEngagementEvent extends Error {
  constructor(
    readonly reason: InvalidEventReason,
    readonly emailId?: string,
  ) {
    super(reason);
  }
}

export function allowedSenderDomains(config?: string): ReadonlySet<string> {
  return new Set(
    (config || "updates.getconcord.ai")
      .split(",")
      .map((domain) => domain.trim().toLowerCase())
      .filter(Boolean),
  );
}

function asObject(value: unknown): Record<string, unknown> {
  if (typeof value === "object" && value !== null && !Array.isArray(value)) {
    return value as Record<string, unknown>;
  }
  return {};
}

function text(value: unknown) {
  return typeof value === "string" && value ? value : null;
}

function emailAddress(value: unknown): string | null {
  if (typeof value !== "string") return null;

  const address = (value.match(/<([^<>]+)>\s*$/)?.[1] ?? value)
    .trim()
    .toLowerCase();
  return /^[^\s@<>]+@[a-z\d.-]+$/.test(address) ? address : null;
}

function timestamp(value: unknown) {
  if (typeof value !== "string" || !Number.isFinite(Date.parse(value))) {
    return null;
  }
  return new Date(value).toISOString();
}

function displayLink(value: unknown) {
  if (typeof value !== "string") return null;

  try {
    const url = new URL(value);
    if (url.protocol === "https:" || url.protocol === "http:") {
      const firstSegment = url.pathname.split("/")[1];
      return firstSegment ? `${url.host}/${firstSegment}` : url.host;
    }
  } catch {
    // An unparseable URL does not prevent us from recording the click time.
  }
  return null;
}

export function parseEngagementEvent(
  input: unknown,
  eventId: string,
  allowedDomains: ReadonlySet<string>,
): { recipients: string[]; event: EngagementEvent } | null {
  const payload = asObject(input);
  const type = text(payload.type);
  if (!type) throw new InvalidEngagementEvent("invalid_payload");
  if (!supportedTypes.has(type)) return null;

  const data = asObject(payload.data);
  const sender = emailAddress(data.from);
  if (sender && !allowedDomains.has(sender.split("@")[1])) return null;

  const emailId = text(data.email_id);
  if (!emailId || !/^[a-zA-Z0-9_-]{1,128}$/.test(emailId)) {
    throw new InvalidEngagementEvent("missing_email_id");
  }
  if (!sender) throw new InvalidEngagementEvent("invalid_sender", emailId);

  const click = type === "email.clicked" ? asObject(data.click) : {};
  const emailCreatedAt = timestamp(data.created_at);
  const occurredAt =
    timestamp(click.timestamp) ??
    timestamp(payload.created_at) ??
    emailCreatedAt;
  const recipients = Array.isArray(data.to) ? data.to.map(emailAddress) : [];
  if (!occurredAt) {
    throw new InvalidEngagementEvent("invalid_timestamp", emailId);
  }
  if (!recipients.length || !recipients.every((email) => email !== null)) {
    throw new InvalidEngagementEvent("invalid_recipients", emailId);
  }

  const tags = Object.fromEntries(
    Object.entries(asObject(data.tags)).filter(
      (entry): entry is [string, string] => typeof entry[1] === "string",
    ),
  );

  return {
    recipients: [...new Set(recipients)],
    event: {
      type: type as EventType,
      email_id: emailId,
      event_id: eventId,
      occurred_at: occurredAt,
      email_created_at: emailCreatedAt ?? occurredAt,
      subject: text(data.subject),
      tags,
      link: displayLink(click.link),
      bounce_type:
        type === "email.bounced" ? text(asObject(data.bounce).type) : null,
    },
  };
}
