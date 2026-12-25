import { db, schema } from "@/db";
import { reports, reportSubscribers, type ReportChange } from "./access";
import { env } from "./env";
import { reportMail, sendMail } from "./mail";

/// E-mails the members who asked for this kind of change when a report is published or corrected
///. The audience is computed now, through the same reads as the portal: a member who
/// cannot open this report today gets nothing. A failed message is counted, never retried blindly.
export async function notifyReport(clientId: string, reportId: string, change: ReportChange): Promise<{ sent: number; failed: number }> {
  let sent = 0;
  let failed = 0;
  for (const { viewer, email } of await reportSubscribers(clientId, change)) {
    if (!(await reports(viewer)).some((item) => item.id === reportId)) continue;
    const link = `${env().APP_URL}/c/${viewer.slug}/relatorios/${encodeURIComponent(reportId)}`;
    try {
      await sendMail(reportMail(email, viewer.memberName, viewer.clientName, link, change));
      sent += 1;
    } catch {
      failed += 1;
    }
  }
  await db().insert(schema.adminEvent).values({
    action: `notify:report:${change}`, clientId, resource: reportId, result: `sent:${sent} failed:${failed}`,
  });
  return { sent, failed };
}
