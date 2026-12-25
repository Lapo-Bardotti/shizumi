"use server";

import { headers } from "next/headers";
import { redirect } from "next/navigation";
import { beginAcceptance, completeAcceptance } from "@/lib/invitations";
import { allow, clientAddress } from "@/lib/rate-limit";

/// The explicit acceptance. Only a POST gets here; opening the link does nothing.
export async function accept(token: string) {
  if (!allow(`invite-ip:${clientAddress(await headers())}`, 10, 600)) redirect(`/convite/${token}?erro=limite`);
  const pending = await beginAcceptance(token);
  redirect(pending ? `/convite/${token}/codigo` : `/convite/${token}`);
}

export async function confirm(token: string, form: FormData) {
  const all = await headers();
  if (!allow(`invite-code-ip:${clientAddress(all)}`, 20, 600)) redirect(`/convite/${token}/codigo?erro=limite`);
  const done = await completeAcceptance(token, String(form.get("codigo") ?? "").replace(/\s/g, ""), all);
  redirect(done ? `/c/${done.slug}` : `/convite/${token}/codigo?erro=codigo`);
}
