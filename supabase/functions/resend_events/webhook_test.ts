import assert from "node:assert/strict";
import { allowedSenderDomains, parseEngagementEvent } from "./event.ts";
import { resendWebhook, WebhookConfigurationError } from "./handler.ts";
import { verifiedEventId } from "./signature.ts";

const encoder = new TextEncoder();
const secretBytes = encoder.encode("test-key-with-at-least-32-bytes-123");
const secret = `whsec_${btoa(String.fromCharCode(...secretBytes))}`;
const eventId = "msg_engagement_test";
const now = Date.parse("2026-12-16T14:30:00Z");
const emailId = "4cd95b9e-7470-4247-b954-890b62dbbc82";
const payload = {
  type: "email.opened",
  created_at: "2026-12-16T14:30:00Z",
  data: {
    email_id: emailId,
    from: '"Updates, Concord" <notice@UPDATES.GETCONCORD.AI>',
    to: ["First.Person@gmail.com", "Second.Person@example.com"],
    subject: "Your weekly update",
    tags: { message_id: "weekly-digest" },
    created_at: "2026-12-16T10:02:00Z",
  },
};

async function signedHeaders(body: string, time = now) {
  const timestamp = String(Math.floor(time / 1000));
  const key = await crypto.subtle.importKey(
    "raw",
    secretBytes,
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const signature = await crypto.subtle.sign(
    "HMAC",
    key,
    encoder.encode(`${eventId}.${timestamp}.${body}`),
  );
  return new Headers({
    "svix-id": eventId,
    "svix-timestamp": timestamp,
    "svix-signature": `v1,${btoa(String.fromCharCode(...new Uint8Array(signature)))}`,
  });
}

Deno.test(
  "verifies exact signed bytes and accepts any matching v1 signature",
  async () => {
    const body = JSON.stringify(payload, null, 2);
    const headers = await signedHeaders(body);
    headers.set(
      "svix-signature",
      `v2,aA== v1,! v1,YQ== ${headers.get("svix-signature")}`,
    );
    assert.equal(
      await verifiedEventId(encoder.encode(body), headers, secret, now),
      eventId,
    );
    assert.equal(
      await verifiedEventId(
        encoder.encode(body.trim() + "\n"),
        headers,
        secret,
        now,
      ),
      null,
    );
  },
);

Deno.test("rejects a bad signature or any missing Svix header", async () => {
  const body = encoder.encode("{}");
  const signed = await signedHeaders("{}");
  const bad = new Headers(signed);
  bad.set("svix-signature", "v1,AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=");
  assert.equal(await verifiedEventId(body, bad, secret, now), null);

  for (const name of ["svix-id", "svix-timestamp", "svix-signature"]) {
    const headers = new Headers(signed);
    headers.delete(name);
    assert.equal(await verifiedEventId(body, headers, secret, now), null);
  }
});

Deno.test(
  "rejects stale and future signatures outside five minutes",
  async () => {
    const body = encoder.encode("{}");
    for (const offset of [-301_000, 301_000]) {
      const headers = await signedHeaders("{}", now + offset);
      assert.equal(await verifiedEventId(body, headers, secret, now), null);
    }
    const atLimit = await signedHeaders("{}", now - 300_000);
    assert.equal(await verifiedEventId(body, atLimit, secret, now), eventId);
  },
);

Deno.test(
  "filters exact sender domains including display names and configured domains",
  () => {
    const domains = allowedSenderDomains();
    assert.deepEqual(allowedSenderDomains(""), domains);
    assert.ok(parseEngagementEvent(payload, eventId, domains));
    for (const from of [
      "invites@getconcord.ai",
      "notice@sub.updates.getconcord.ai",
      "notice@updates.getconcord.ai.evil.test",
      "notice@updates.getconcord.ai <other@evil.test>",
    ]) {
      assert.equal(
        parseEngagementEvent(
          { ...payload, data: { ...payload.data, from } },
          eventId,
          domains,
        ),
        null,
      );
    }
    const custom = allowedSenderDomains(
      " NEWS.EXAMPLE.COM, other.example.com,  ",
    );
    assert.equal(parseEngagementEvent(payload, eventId, custom), null);
    assert.ok(
      parseEngagementEvent(
        {
          ...payload,
          data: { ...payload.data, from: "updates@news.example.com" },
        },
        eventId,
        custom,
      ),
    );
  },
);

for (const type of [
  "email.sent",
  "email.delivered",
  "email.delivery_delayed",
  "email.opened",
  "email.clicked",
  "email.bounced",
  "email.complained",
  "email.failed",
  "email.suppressed",
]) {
  Deno.test(`normalizes ${type} for each recipient`, () => {
    const result = parseEngagementEvent(
      {
        ...payload,
        type,
        data: { ...payload.data, bounce: { type: "Permanent" } },
      },
      eventId,
      allowedSenderDomains(),
    );
    assert.ok(result);
    assert.deepEqual(result.recipients, [
      "first.person@gmail.com",
      "second.person@example.com",
    ]);
    assert.equal(result.event.type, type);
    assert.equal(result.event.email_id, emailId);
    assert.equal(result.event.event_id, eventId);
    assert.equal(result.event.occurred_at, "2026-12-16T14:30:00.000Z");
    assert.equal(result.event.email_created_at, "2026-12-16T10:02:00.000Z");
    assert.equal(
      result.event.bounce_type,
      type === "email.bounced" ? "Permanent" : null,
    );
  });
}

Deno.test("clicks use the click timestamp and group by host and path", () => {
  const links = [
    "https://app.getconcord.ai/dashboard/agents?utm_source=first#section",
    "https://app.getconcord.ai/dashboard/magic-link-token?private=another-token#fragment",
  ];

  for (const link of links) {
    const result = parseEngagementEvent(
      {
        ...payload,
        type: "email.clicked",
        data: {
          ...payload.data,
          to: ["first.person@gmail.com", "First.Person@gmail.com"],
          click: { link, timestamp: "2026-12-16T14:29:58.000Z" },
        },
      },
      eventId,
      allowedSenderDomains(),
    );
    assert.ok(result);
    assert.equal(result.event.link, "app.getconcord.ai/dashboard");
    assert.equal(result.event.occurred_at, "2026-12-16T14:29:58.000Z");
    assert.deepEqual(result.recipients, ["first.person@gmail.com"]);
  }
});

Deno.test(
  "skips unknown event types and rejects malformed supported events",
  () => {
    const domains = allowedSenderDomains();
    assert.equal(
      parseEngagementEvent(
        { ...payload, type: "email.received" },
        eventId,
        domains,
      ),
      null,
    );
    assert.throws(() =>
      parseEngagementEvent(
        { ...payload, data: { ...payload.data, to: ["invalid"] } },
        eventId,
        domains,
      ),
    );
  },
);

Deno.test(
  "the handler rejects unsigned and tampered requests before writing",
  async () => {
    const handler = resendWebhook({
      secret,
      allowedDomains: allowedSenderDomains(),
      record: () => assert.fail("Unexpected write"),
      logError: () => assert.fail("Unexpected error"),
    });
    const body = JSON.stringify(payload);
    const headers = await signedHeaders(body, Date.now());
    assert.equal(
      (await handler(new Request("https://example.test"))).status,
      401,
    );
    assert.equal(
      (
        await handler(
          new Request("https://example.test", { method: "POST", body }),
        )
      ).status,
      401,
    );
    assert.equal(
      (
        await handler(
          new Request("https://example.test", {
            method: "POST",
            body: body + " ",
            headers,
          }),
        )
      ).status,
      401,
    );
  },
);

Deno.test(
  "the handler acknowledges ignored email and surfaces retryable write failures",
  async () => {
    const errors: unknown[] = [];
    const handler = resendWebhook({
      secret,
      allowedDomains: allowedSenderDomains(),
      record: (recipients, event) => {
        assert.equal(event.email_id, emailId);
        assert.deepEqual(recipients, [
          "first.person@gmail.com",
          "second.person@example.com",
        ]);
        return Promise.reject({
          code: "23514",
          details: "first.person@gmail.com",
          message: "Sensitive database error",
        });
      },
      logError: (id) => errors.push(id),
    });
    const ignored = JSON.stringify({
      ...payload,
      data: { ...payload.data, from: "invite@getconcord.ai" },
    });
    const ignoredResponse = await handler(
      new Request("https://example.test", {
        method: "POST",
        body: ignored,
        headers: await signedHeaders(ignored, Date.now()),
      }),
    );
    assert.equal(ignoredResponse.status, 200);
    assert.deepEqual(errors, []);

    const body = JSON.stringify(payload);
    const failedResponse = await handler(
      new Request("https://example.test", {
        method: "POST",
        body,
        headers: await signedHeaders(body, Date.now()),
      }),
    );
    assert.equal(failedResponse.status, 500);
    assert.equal(await failedResponse.text(), "Webhook processing failed");
    assert.deepEqual(errors, [
      { emailId, errorClass: "database", code: "23514" },
    ]);
  },
);

Deno.test("the handler acknowledges a committed event", async () => {
  const written: string[] = [];
  const handler = resendWebhook({
    secret,
    allowedDomains: allowedSenderDomains(),
    record: (_recipients, event) => {
      written.push(event.event_id);
      return Promise.resolve();
    },
  });
  const body = JSON.stringify(payload);
  const response = await handler(
    new Request("https://example.test", {
      method: "POST",
      body,
      headers: await signedHeaders(body, Date.now()),
    }),
  );
  assert.equal(response.status, 200);
  assert.deepEqual(written, [eventId]);
});

Deno.test(
  "acknowledges malformed signed events with redacted warnings",
  async () => {
    const warnings: unknown[] = [];
    const handler = resendWebhook({
      secret,
      allowedDomains: allowedSenderDomains(),
      record: () => assert.fail("Unexpected write"),
      logWarning: (reason, id) => warnings.push({ reason, emailId: id }),
      logError: () => assert.fail("Unexpected retryable error"),
    });

    for (const body of [
      "{",
      JSON.stringify({ ...payload, data: { ...payload.data, email_id: null } }),
      JSON.stringify({
        ...payload,
        data: { ...payload.data, to: ["invalid address"] },
      }),
    ]) {
      const response = await handler(
        new Request("https://example.test", {
          method: "POST",
          body,
          headers: await signedHeaders(body, Date.now()),
        }),
      );
      assert.equal(response.status, 200);
    }

    assert.deepEqual(warnings, [
      { reason: "invalid_json", emailId: undefined },
      { reason: "missing_email_id", emailId: undefined },
      { reason: "invalid_recipients", emailId },
    ]);
  },
);

Deno.test(
  "rejects an oversized Content-Length before reading the body",
  async () => {
    const handler = resendWebhook({
      secret,
      allowedDomains: allowedSenderDomains(),
      record: () => assert.fail("Unexpected write"),
    });
    const request = new Request("https://example.test", {
      method: "POST",
      headers: { "Content-Length": String(256 * 1024 + 1) },
    });
    request.arrayBuffer = () => assert.fail("Unexpected read");
    assert.equal((await handler(request)).status, 413);
  },
);

Deno.test("configuration failures stay retryable", async () => {
  const errors: unknown[] = [];
  const body = JSON.stringify(payload);
  const headers = await signedHeaders(body, Date.now());
  for (const configuredSecret of [undefined, secret]) {
    const handler = resendWebhook({
      secret: configuredSecret,
      allowedDomains: allowedSenderDomains(),
      record: () => {
        throw new WebhookConfigurationError();
      },
      logError: (error) => errors.push(error),
    });
    const response = await handler(
      new Request("https://example.test", { method: "POST", body, headers }),
    );
    assert.equal(response.status, 500);
  }
  assert.deepEqual(errors, [
    { emailId: undefined, errorClass: "configuration", code: undefined },
    { emailId, errorClass: "configuration", code: undefined },
  ]);
});
