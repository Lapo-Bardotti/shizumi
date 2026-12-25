import Link from "next/link";
import { StatusMark } from "@/components/marks";
import { projects } from "@/lib/access";
import { requireViewer } from "@/lib/portal";

export const metadata = { title: "Projetos" };

export default async function Projects({ params }: { params: Promise<{ slug: string }> }) {
  const { slug } = await params;
  const viewer = await requireViewer(slug, "projetos");
  const found = await projects(viewer);
  return (
    <>
      <h1 className="page">Projetos</h1>
      {found.length === 0 ? (
        <p className="empty">Nenhum projeto foi publicado para você ainda.</p>
      ) : (
        <ul className="rows">
          {found.map((project) => (
            <li key={project.id}>
              <div className="inline">
                <Link className="title" href={`/c/${viewer.slug}/projetos/${project.id}`} prefetch={false}>{project.name}</Link>
                <StatusMark status={project.status} archived={project.archived} />
              </div>
              {project.description ? <p>{project.description}</p> : null}
              {project.lastProgress ? <p className="meta">Último avanço: {project.lastProgress}</p> : null}
              {project.progress ? (
                <p className="meta">{project.progress.done} de {project.progress.total} ({project.progress.method})</p>
              ) : null}
            </li>
          ))}
        </ul>
      )}
    </>
  );
}
