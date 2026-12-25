import { headers } from "next/headers";
import { notFound, redirect } from "next/navigation";
import { cache } from "react";
import { logAccess, viewerFor, type Viewer } from "./access";
import { auth } from "./auth";

export type Me = { id: string; name: string; email: string; sessionId: string };

/// The signed-in identity of this request, read from the database session.
export const currentUser = cache(async (): Promise<Me | null> => {
  const session = await auth().api.getSession({ headers: await headers() });
  return session ? { id: session.user.id, name: session.user.name, email: session.user.email, sessionId: session.session.id } : null;
});

const lookup = cache(async (userId: string, slug: string) => viewerFor(userId, slug));

/// Browsers and frameworks fetch pages ahead of a click. That is not a person reading.
async function isPrefetch(): Promise<boolean> {
  const all = await headers();
  return all.has("next-router-prefetch") || /prefetch/i.test(`${all.get("purpose") ?? ""} ${all.get("sec-purpose") ?? ""}`);
}

/// Gate of every portal page. No session: sign in. No usable link to this client: the same
/// "not found" a wrong address gets. `resource` names what is being opened, for the access log;
/// a layout passes none and logs nothing.
export async function requireViewer(slug: string, resource?: string): Promise<Viewer> {
  const me = await currentUser();
  if (!me) redirect("/entrar");
  const viewer = await lookup(me.id, slug);
  if (!viewer) {
    if (resource && !(await isPrefetch())) await logAccess({ userId: me.id, action: "denied", resource: `${slug}:${resource}`, result: "denied" });
    notFound();
  }
  if (resource && !(await isPrefetch())) await logAccess({ viewer, action: "view", resource, result: "ok" });
  return viewer;
}

/// Query string values arrive as string, list or nothing.
export const list = (value: string | string[] | undefined): string[] => (value === undefined ? [] : Array.isArray(value) ? value : [value]);
export const single = (value: string | string[] | undefined): string | undefined => (Array.isArray(value) ? value[0] : value);
