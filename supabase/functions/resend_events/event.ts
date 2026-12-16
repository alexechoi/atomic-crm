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

export function allowedSenderDomains(config?: string): ReadonlySet<string> {
  return new Set(
    (config ?? "updates.getconcord.ai")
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
      return `${url.host}${url.pathname === "/" ? "" : url.pathname}`;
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
  const data = asObject(payload.data);
  const sender = emailAddress(data.from);
  const senderDomain = sender?.split("@")[1];
  const type = text(payload.type);
  if (
    !senderDomain ||
    !allowedDomains.has(senderDomain) ||
    !type ||
    !supportedTypes.has(type)
  ) {
    return null;
  }

  const click = type === "email.clicked" ? asObject(data.click) : {};
  const emailId = text(data.email_id);
  const emailCreatedAt = timestamp(data.created_at);
  const occurredAt =
    timestamp(click.timestamp) ??
    timestamp(payload.created_at) ??
    emailCreatedAt;
  const recipients = Array.isArray(data.to) ? data.to.map(emailAddress) : [];
  if (
    !emailId ||
    !occurredAt ||
    !recipients.length ||
    !recipients.every((email) => email !== null)
  ) {
    throw new Error("Invalid Resend email event");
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
