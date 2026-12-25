import { isOwner } from "./owner";
import { Refusal } from "./publish";
import { allow, clientAddress } from "./rate-limit";

export const refuse = (status: number, code: string, message: string, details?: Record<string, unknown>) =>
  Response.json({ error: { code, message, ...(details ? { details } : {}) } }, { status, headers: { "Cache-Control": "no-store" } });

/// Wraps every route of `/api/v1`: rate limit, owner token, and refusals turned into the error format of docs/portal/api.md.
export function ownerRoute(handler: (request: Request) => Promise<Response>) {
  return async (request: Request): Promise<Response> => {
    const address = clientAddress(request.headers);
    if (!isOwner(request)) {
      // Wrong tokens are counted apart and much more tightly than real traffic.
      if (!allow(`owner-fail:${address}`, 10, 60)) return refuse(429, "rate_limited", "Too many attempts.");
      return refuse(401, "unauthorized", "A valid owner token is required.");
    }
    if (!allow(`owner:${address}`, 600, 60)) return refuse(429, "rate_limited", "Too many requests.");
    try {
      const response = await handler(request);
      response.headers.set("Cache-Control", "no-store");
      return response;
    } catch (error) {
      if (error instanceof Refusal) return refuse(error.status, error.code, error.message, error.details);
      console.error("[api/v1] unexpected failure", error instanceof Error ? error.message : "unknown");
      return refuse(500, "internal", "The operation failed and nothing was stored.");
    }
  };
}
