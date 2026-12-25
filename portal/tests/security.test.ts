import { NextRequest } from "next/server";
import { afterEach, describe, expect, test } from "vitest";
import { proxy } from "@/proxy";

// The request filter in front of every page and route. The other
// Security cases live next to the code they test: cross-client access in isolation.test.ts, writes
// without authorisation in api.test.ts, forged or replayed webhooks and SSRF in github.test.ts.

const request = (path: string, cookie?: string) =>
  new NextRequest(`http://localhost:3000${path}`, { headers: cookie ? { cookie } : {} });

afterEach(() => {
  delete process.env.PORTAL_LOCKED;
});

describe("a locked portal after a restore", () => {
  test("visitors get the maintenance page on every page", async () => {
    process.env.PORTAL_LOCKED = "true";
    for (const path of ["/", "/entrar", "/c/clinica-exemplo", "/api/auth/get-session", "/convite/abc"]) {
      const response = proxy(request(path));
      expect(response.status).toBe(503);
      expect(response.headers.get("Retry-After")).toBe("600");
      expect(await response.text()).toContain("Portal em manutenção");
    }
  });

  test("the owner's API, health, cron and GitHub's webhook keep answering", () => {
    process.env.PORTAL_LOCKED = "true";
    for (const path of ["/api/v1/state", "/api/health", "/api/cron/purge", "/api/cron/github", "/api/github/webhook"]) {
      expect(proxy(request(path)).status).not.toBe(503);
    }
  });

  test("a path that only looks like the owner's API is still locked", () => {
    process.env.PORTAL_LOCKED = "true";
    for (const path of ["/api/v1", "/api/healthz", "/api/github/webhook/x", "/c/api/v1/state"]) {
      expect(proxy(request(path)).status).toBe(503);
    }
  });
});

describe("pages of a client", () => {
  test("without a session cookie the visitor is sent to sign in", () => {
    const response = proxy(request("/c/clinica-exemplo/projetos"));
    expect(response.status).toBe(307);
    expect(new URL(response.headers.get("location")!).pathname).toBe("/entrar");
  });

  test("every answer carries a strict content policy and is never cached by a shared cache", () => {
    const response = proxy(request("/entrar"));
    const policy = response.headers.get("Content-Security-Policy")!;
    expect(policy).toMatch(/script-src 'self' 'nonce-[^']+' 'strict-dynamic'/);
    for (const rule of ["default-src 'self'", "object-src 'none'", "frame-ancestors 'none'", "form-action 'self'", "base-uri 'self'"]) expect(policy).toContain(rule);
    expect(policy).not.toContain("unsafe-eval");
    expect(response.headers.get("Cache-Control")).toBe("private, no-store");
  });

  test("each answer gets its own nonce", () => {
    const nonce = (response: Response) => response.headers.get("Content-Security-Policy")!.match(/'nonce-([^']+)'/)![1];
    expect(nonce(proxy(request("/entrar")))).not.toBe(nonce(proxy(request("/entrar"))));
  });
});
