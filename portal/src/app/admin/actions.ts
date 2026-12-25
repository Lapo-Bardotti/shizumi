"use server";

import { cookies, headers } from "next/headers";
import { revalidatePath } from "next/cache";
import { redirect } from "next/navigation";
import { adminCookie, adminSession, adminSessionSeconds, consoleEnabled, isAdminSession, isOwnerToken, logConsole, setMemberAccess } from "@/lib/admin";
import { env } from "@/lib/env";
import { allow, clientAddress } from "@/lib/rate-limit";

async function requireConsole() {
  if (!consoleEnabled() || !isAdminSession((await cookies()).get(adminCookie)?.value)) redirect("/admin");
}

export async function signInConsole(form: FormData) {
  if (!consoleEnabled()) redirect("/admin");
  // Few attempts, counted per address: the token is long, but nothing here should invite guessing.
  if (!allow(`console:${clientAddress(await headers())}`, 5, 900)) redirect("/admin?erro=limite");
  if (!isOwnerToken(String(form.get("token") ?? ""))) {
    await logConsole("denied");
    redirect("/admin?erro=token");
  }
  (await cookies()).set(adminCookie, adminSession(), {
    httpOnly: true, sameSite: "strict", secure: env().APP_URL.startsWith("https://"), maxAge: adminSessionSeconds, path: "/admin",
  });
  await logConsole("sign_in");
  redirect("/admin");
}

export async function signOutConsole() {
  (await cookies()).delete({ name: adminCookie, path: "/admin" });
  await logConsole("sign_out");
  redirect("/admin");
}

export async function suspendMember(membershipId: string) {
  await requireConsole();
  await setMemberAccess(membershipId, "suspended");
  revalidatePath("/admin");
}

export async function revokeMember(membershipId: string) {
  await requireConsole();
  await setMemberAccess(membershipId, "revoked");
  revalidatePath("/admin");
}
