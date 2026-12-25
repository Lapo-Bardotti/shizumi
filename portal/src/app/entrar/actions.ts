"use server";

import { cookies, headers } from "next/headers";
import { redirect } from "next/navigation";
import { z } from "zod";
import { logAccess } from "@/lib/access";
import { auth } from "@/lib/auth";
import { env } from "@/lib/env";
import { allow, clientAddress } from "@/lib/rate-limit";

const pendingCookie = "portal_email";

/// Asks for a code. The answer is the same whether or not the address has access, and the
/// e-mail is sent without being awaited, so neither the page nor its timing says which.
export async function requestCode(form: FormData) {
  const address = clientAddress(await headers());
  const parsed = z.email().max(254).safeParse(String(form.get("email") ?? "").trim().toLowerCase());
  if (!parsed.success) redirect("/entrar?erro=email");
  if (!allow(`code-ip:${address}`, 10, 600) || !allow(`code-mail:${parsed.data}`, 5, 600)) redirect("/entrar?erro=limite");
  void auth().api.sendVerificationOTP({ body: { email: parsed.data, type: "sign-in" } }).catch(() => undefined);
  (await cookies()).set(pendingCookie, parsed.data, {
    httpOnly: true, sameSite: "lax", secure: env().APP_URL.startsWith("https://"), maxAge: 600, path: "/entrar",
  });
  redirect("/entrar/codigo");
}

export async function verifyCode(form: FormData) {
  const all = await headers();
  const store = await cookies();
  const email = store.get(pendingCookie)?.value;
  const code = String(form.get("codigo") ?? "").replace(/\s/g, "");
  if (!email) redirect("/entrar");
  if (!allow(`verify-ip:${clientAddress(all)}`, 20, 600)) redirect("/entrar/codigo?erro=limite");
  let userId: string;
  try {
    userId = (await auth().api.signInEmailOTP({ body: { email, otp: code }, headers: all })).user.id;
  } catch {
    redirect("/entrar/codigo?erro=codigo");
  }
  store.delete({ name: pendingCookie, path: "/entrar" });
  await logAccess({ userId, action: "sign_in", result: "ok" });
  redirect("/");
}

export async function pendingEmail(): Promise<string | undefined> {
  return (await cookies()).get(pendingCookie)?.value;
}

export async function signOut() {
  await auth().api.signOut({ headers: await headers() }).catch(() => undefined);
  redirect("/entrar");
}
