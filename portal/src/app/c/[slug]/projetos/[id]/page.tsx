import Link from "next/link";
import { notFound } from "next/navigation";
import { StatusMark } from "@/components/marks";
import { project } from "@/lib/access";
import { formatDay, formatDayLong, outcomeLabel, scheduleKindLabel, stateLabel, statusLabel, typeLabel } from "@/lib/format";
import { requireViewer } from "@/lib/portal";

export const metadata = { title: "Projeto" };

const order = ["doing", "review", "waiting", "todo", "done"] as const;

export default async function ProjectPage({ params }: { params: Promise<{ slug: string; id: string }> }) {
  const { slug, id } = await params;
  const viewer = await requireViewer(slug, `projeto:${id}`);
  const data = await project(viewer, id);
  if (!data) notFound();
  const base = `/c/${viewer.slug}`;
  return (
    <>
      <p className="meta"><Link href={`${base}/projetos`} prefetch={false}>Projetos</Link></p>
      <h1 className="page">{data.project.name}</h1>
      <p className="lead"><StatusMark status={data.project.status} archived={data.project.archived} /></p>
      {data.project.description ? <p className="lead">{data.project.description}</p> : null}
      {data.project.progress ? (
        <p className="note">{data.project.progress.done} de {data.project.progress.total}. Como é contado: {data.project.progress.method}.</p>
      ) : null}
      {data.project.lastProgress ? <><h2>Último avanço</h2><p>{data.project.lastProgress}</p></> : null}
      {data.project.nextSteps.length > 0 ? (
        <><h2>Próximos passos</h2><ul className="steps">{data.project.nextSteps.map((step) => <li key={step}>{step}</li>)}</ul></>
      ) : null}

      <h2>Marcos e entregas</h2>
      {data.milestones.length === 0 ? (
        <p className="empty">Nenhum marco publicado para este projeto.</p>
      ) : (
        <ul className="rows">
          {data.milestones.map((item) => (
            <li key={item.id}>
              <span className="title">{item.title}</span>
              <div className="meta">
                {scheduleKindLabel[item.kind]} · {item.done ? "concluído" : item.dateKind === "fixed" ? "data combinada" : "previsão, não é compromisso"}: {formatDay(item.start)}
              </div>
            </li>
          ))}
        </ul>
      )}

      <h2>Tarefas publicadas</h2>
      {data.tasks.length === 0 ? (
        <p className="empty">Nenhuma tarefa publicada para este projeto.</p>
      ) : (
        order.filter((status) => data.tasks.some((task) => task.status === status)).map((status) => (
          <div className="group" key={status}>
            <h3>{statusLabel[status]}</h3>
            <ul className="rows">
              {data.tasks.filter((task) => task.status === status).map((task) => (
                <li key={task.id}>
                  <div className="inline"><span className="title">{task.title}</span><StatusMark status={task.status} /></div>
                  {task.description ? <p>{task.description}</p> : null}
                  {task.estimatedDate ? <p className="meta">Previsão: {formatDay(task.estimatedDate)}. Uma previsão não é um compromisso.</p> : null}
                </li>
              ))}
            </ul>
          </div>
        ))
      )}

      {viewer.scope.sections.activities ? (
        <>
          <h2>Histórico recente</h2>
          {data.activities.length === 0 ? (
            <p className="empty">Nenhuma atualização publicada para este projeto.</p>
          ) : (
            <ul className="rows">
              {data.activities.map((item) => (
                <li key={item.id}>
                  <span className="title">{item.title}</span>
                  <div className="meta">{formatDayLong(item.occurredOn)} · {typeLabel[item.type]} · {item.outcome ? outcomeLabel[item.outcome] : stateLabel[item.state]}</div>
                </li>
              ))}
            </ul>
          )}
        </>
      ) : null}
    </>
  );
}
