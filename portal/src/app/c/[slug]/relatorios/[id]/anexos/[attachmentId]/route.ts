import { downloadAttachment } from "@/lib/attachments";
import { currentUser } from "@/lib/portal";

export const dynamic = "force-dynamic";

/// A report attachment, for a signed-in member who can read that report now. Never a public link.
export async function GET(request: Request, { params }: { params: Promise<{ slug: string; id: string; attachmentId: string }> }) {
  const { slug, id, attachmentId } = await params;
  const me = await currentUser();
  if (!me) return Response.redirect(new URL("/entrar", request.url), 307);
  return downloadAttachment(me.id, slug, id, attachmentId);
}
