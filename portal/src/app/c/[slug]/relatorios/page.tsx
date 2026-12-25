import Link from "next/link";
import { reports } from "@/lib/access";
import { cadenceLabel, formatDayYear } from "@/lib/format";
import { notFound } from "next/navigation";
import { requireViewer } from "@/lib/portal";

export const metadata = { title: "Relatórios" };

export default async function Reports({ params }: { params: Promise<{ slug: string }> }) {
  const { slug } = await params;
  const viewer = await requireViewer(slug, "relatorios");
  if (!viewer.scope.sections.reports) notFound();
  const found = await reports(viewer);
  return (
    <>
      <h1 className="page">Relatórios</h1>
      <p className="lead">Resumos aprovados de um período, com versão e data de corte.</p>
      {found.length === 0 ? (
        <p className="empty">Nenhum relatório publicado para você ainda.</p>
      ) : (
        <ul className="rows">
          {found.map((item) => (
            <li key={item.id}>
              <Link className="title" href={`/c/${viewer.slug}/relatorios/${item.id}`} prefetch={false}>{item.title}</Link>
              <div className="meta">{cadenceLabel[item.cadence]} · {formatDayYear(item.period.from)} a {formatDayYear(item.period.to)} · versão {item.version}</div>
            </li>
          ))}
        </ul>
      )}
    </>
  );
}
