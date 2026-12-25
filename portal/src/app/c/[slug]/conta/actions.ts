"use server";

import { headers } from "next/headers";
import { revalidatePath } from "next/cache";
import { setReportMail } from "@/lib/access";
import { auth } from "@/lib/auth";
import { requireViewer } from "@/lib/portal";

export async function endSession(token: string) {
  await auth().api.revokeSession({ body: { token }, headers: await headers() }).catch(() => undefined);
  revalidatePath("/", "layout");
}

export async function removePasskey(id: string) {
  await auth().api.deletePasskey({ body: { id }, headers: await headers() }).catch(() => undefined);
  revalidatePath("/", "layout");
}

/// The member's own choice of report e-mails. Checked against their link; an unknown value is ignored.
export async function saveReportMail(slug: string, form: FormData) {
  await setReportMail(await requireViewer(slug), form.get("reportMail"));
  revalidatePath(`/c/${slug}/conta`);
}
