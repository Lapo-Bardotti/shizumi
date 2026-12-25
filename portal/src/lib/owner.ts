import { createHash, timingSafeEqual } from "node:crypto";
import { env } from "./env";

const digest = (value: string) => createHash("sha256").update(value).digest();

/// Compares a presented secret with the expected one in constant time. Hashing first makes both
/// sides the same length, so the comparison does not leak how long the secret is.
export function sameSecret(presented: string | null | undefined, expected: string): boolean {
  return typeof presented === "string" && timingSafeEqual(digest(presented), digest(expected));
}

export function bearer(request: Request): string | null {
  const header = request.headers.get("authorization");
  return header?.startsWith("Bearer ") ? header.slice(7) : null;
}

/// The Mac of the single owner, by its token ("Credencial do Mac").
export const isOwner = (request: Request) => sameSecret(bearer(request), env().OWNER_API_TOKEN);
