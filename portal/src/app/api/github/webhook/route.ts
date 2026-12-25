import { MAX_BODY_BYTES, receiveDelivery } from "@/lib/github";
import { refuse } from "@/lib/owner-route";
import { allow, clientAddress } from "@/lib/rate-limit";

export const dynamic = "force-dynamic";

const messages: Record<string, string> = {
  not_configured: "The GitHub webhook is not configured.",
  too_large: "The delivery is larger than 5 MB.",
  bad_signature: "The signature does not match.",
  bad_headers: "The delivery headers are missing or invalid.",
  bad_payload: "The body is not a JSON object.",
};

/// GitHub's deliveries. Answers as soon as the delivery is recorded;
/// processing happens later in /api/cron/github, so a slow step never makes GitHub retry.
export async function POST(request: Request): Promise<Response> {
  const address = clientAddress(request.headers);
  // Refused before reading: a declared length over the limit never reaches memory.
  if (Number(request.headers.get("content-length") ?? 0) > MAX_BODY_BYTES) return refuse(413, "too_large", messages.too_large!);
  const received = await receiveDelivery({
    id: request.headers.get("x-github-delivery"),
    event: request.headers.get("x-github-event"),
    signature: request.headers.get("x-hub-signature-256"),
    body: await request.text(),
  });
  if (received.code === "bad_signature" && !allow(`webhook-fail:${address}`, 20, 60)) return refuse(429, "rate_limited", "Too many attempts.");
  if (received.outcome === "refused") return refuse(received.status, received.code!, messages[received.code!] ?? "Refused.");
  return Response.json({ outcome: received.outcome }, { status: received.status, headers: { "Cache-Control": "no-store" } });
}
