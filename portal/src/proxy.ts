import { getSessionCookie } from "better-auth/cookies";
import { NextResponse, type NextRequest } from "next/server";

const maintenance = `<!doctype html><html lang="pt-BR"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><meta name="robots" content="noindex"><title>Portal em manutenção</title></head><body><main><h1>Portal em manutenção</h1><p>O portal está temporariamente indisponível enquanto uma verificação é concluída. Tente de novo em alguns minutos.</p></main></body></html>`;

export function proxy(request: NextRequest) {
  const path = request.nextUrl.pathname;
  // The owner's console stays reachable while locked: revoking access is what a restore waits for.
  const ownerApi =
    path.startsWith("/api/v1/") || path === "/api/health" || path.startsWith("/api/cron/") || path === "/api/github/webhook" || path === "/admin" || path.startsWith("/admin/");

  // After a restore the service comes up locked: visitors wait while the Mac reconciles revocations
  // and withdrawals, and only the owner's API answers.
  if (process.env.PORTAL_LOCKED === "true" && !ownerApi) {
    return new NextResponse(maintenance, {
      status: 503,
      headers: { "Content-Type": "text/html; charset=utf-8", "Retry-After": "600", "Cache-Control": "no-store" },
    });
  }

  // Without a session cookie a client page can only send the visitor to sign in. Answering 307 here,
  // before any streaming, keeps it a real redirect. Only the cookie's presence is checked: the page
  // still validates the session and the link on every request.
  if (path.startsWith("/c/") && !getSessionCookie(request)) {
    return NextResponse.redirect(new URL("/entrar", request.url), 307);
  }

  const nonce = Buffer.from(crypto.randomUUID()).toString("base64");
  const development = process.env.NODE_ENV === "development";
  const policy = [
    "default-src 'self'",
    `script-src 'self' 'nonce-${nonce}' 'strict-dynamic'${development ? " 'unsafe-eval'" : ""}`,
    `style-src 'self' ${development ? "'unsafe-inline'" : `'nonce-${nonce}'`}`,
    "img-src 'self' data:",
    "font-src 'self'",
    "connect-src 'self'",
    "object-src 'none'",
    "base-uri 'self'",
    "form-action 'self'",
    "frame-ancestors 'none'",
  ].join("; ");

  const forwarded = new Headers(request.headers);
  forwarded.set("x-nonce", nonce);
  forwarded.set("Content-Security-Policy", policy);
  const response = NextResponse.next({ request: { headers: forwarded } });
  response.headers.set("Content-Security-Policy", policy);
  // Private projections: never stored by a shared cache, never served from one.
  response.headers.set("Cache-Control", "private, no-store");
  return response;
}

export const config = {
  matcher: [{ source: "/((?!_next/static|_next/image|favicon.ico).*)" }],
};
