import Link from "next/link";
import { notFound } from "next/navigation";
import { PrintButton } from "@/components/passkey";
import { report } from "@/lib/access";
import { attachmentLabel, cadenceLabel, formatBytes, formatDayYear, formatInstant } from "@/lib/format";
import { requireViewer } from "@/lib/portal";

export const metadata = { title: "Relatório" };

export default async function ReportPage({ params }: { params: Promise<{ slug: string; id: string }> }) {
  const { slug, id } = await params;
  const viewer = await requireViewer(slug, `relatorio:${id}`);
  const data = await report(viewer, id);
  if (!data) notFound();
  return (
    <article>
      <p className="meta no-print"><Link href={`/c/${viewer.slug}/relatorios`} prefetch={false}>Relatórios</Link></p>
      <h1 className="page">{data.title}</h1>
      <p className="lead">
        {cadenceLabel[data.cadence]} · {formatDayYear(data.period.from)} a {formatDayYear(data.period.to)} · versão {data.version} · dados até {formatInstant(data.cutoffAt, viewer.timezone)}
      </p>
      {data.projectNames.length > 0 ? <p className="meta">Projetos: {data.projectNames.join(", ")}</p> : null}
      {data.sections.map((section) => (
        <section key={section.heading}>
          <h2>{section.heading}</h2>
          {section.items.length === 0 ? <p className="empty">Nada publicado nesta parte.</p> : <ul className="steps">{section.items.map((item) => <li key={item}>{item}</li>)}</ul>}
        </section>
      ))}
      {data.attachments.length > 0 ? (
        <section>
          <h2>Anexos</h2>
          <ul className="steps">
            {data.attachments.map((file) => (
              <li key={file.id}>
                <a href={`/c/${viewer.slug}/relatorios/${data.id}/anexos/${file.id}`} download={file.name}>{file.name}</a>{" "}
                <span className="meta">{attachmentLabel(file.contentType)} · {formatBytes(file.size)}</span>
              </li>
            ))}
          </ul>
        </section>
      ) : null}
      <p className="lead"><PrintButton /></p>
    </article>
  );
}
