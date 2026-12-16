const TOLERANCE_SECONDS = 5 * 60;
const encoder = new TextEncoder();

function decodeBase64(value: string) {
  return Uint8Array.from(atob(value), (char) => char.charCodeAt(0));
}

export async function verifiedEventId(
  body: Uint8Array<ArrayBuffer>,
  headers: Headers,
  secret: string | undefined,
  now = Date.now(),
): Promise<string | null> {
  const id = headers.get("svix-id");
  const timestamp = headers.get("svix-timestamp");
  const signatures = headers.get("svix-signature");
  if (!id || !timestamp || !signatures || !/^\d+$/.test(timestamp)) return null;
  if (
    Math.abs(Math.floor(now / 1000) - Number(timestamp)) > TOLERANCE_SECONDS
  ) {
    return null;
  }

  if (!secret?.startsWith("whsec_") || secret.length === "whsec_".length) {
    throw new Error("Missing or invalid Resend webhook secret");
  }
  const key = await crypto.subtle.importKey(
    "raw",
    decodeBase64(secret.slice("whsec_".length)),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["verify"],
  );
  const prefix = encoder.encode(`${id}.${timestamp}.`);
  const signedContent = new Uint8Array(prefix.length + body.length);
  signedContent.set(prefix);
  signedContent.set(body, prefix.length);

  for (const candidate of signatures.split(/\s+/)) {
    if (!candidate.startsWith("v1,")) continue;
    let signature: Uint8Array<ArrayBuffer>;
    try {
      signature = decodeBase64(candidate.slice(3));
    } catch {
      continue;
    }
    // Web Crypto verifies HMAC signatures with a timing-safe comparison.
    if (await crypto.subtle.verify("HMAC", key, signature, signedContent)) {
      return id;
    }
  }
  return null;
}
