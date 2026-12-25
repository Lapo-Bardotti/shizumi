// Counters live in this process's memory, so they are right for a single container.
const windows = new Map<string, { count: number; resetAt: number }>();

/// True while `key` has made at most `max` attempts in the current window.
export function allow(key: string, max: number, windowSeconds: number, now = Date.now()): boolean {
  const current = windows.get(key);
  if (!current || current.resetAt <= now) {
    windows.set(key, { count: 1, resetAt: now + windowSeconds * 1000 });
    if (windows.size > 10_000) for (const [k, v] of windows) if (v.resetAt <= now) windows.delete(k);
    return true;
  }
  current.count += 1;
  return current.count <= max;
}

export function resetRateLimits() {
  windows.clear();
}

/// The address the reverse proxy saw. The right-most entry of X-Forwarded-For is the one the
/// proxy appended; anything to its left was sent by the client and proves nothing.
export function clientAddress(headers: Headers): string {
  return headers.get("x-forwarded-for")?.split(",").at(-1)?.trim() || "direct";
}
