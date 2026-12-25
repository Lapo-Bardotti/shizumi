import Link from "next/link";
import { StatusMark } from "@/components/marks";
import { Scene } from "@/components/scene";
import { overview } from "@/lib/access";
import { formatDay, formatInstant, greeting, outcomeLabel, scheduleKindLabel } from "@/lib/format";
import { requireViewer } from "@/lib/portal";

export const metadata = { title: "Início" };

export default async function Home({ params }: { params: Promise<{ slug: string }> }) {
  const { slug } = await params;
  const viewer = await requireViewer(slug, "inicio");
  const data = await overview(viewer);
  const base = `/c/${viewer.slug}`;
  const byProject = Map.groupBy(data.today, (item) => item.projectName);
  const nextSteps = data.projects.flatMap((project) => project.nextSteps.map((step) => ({ project: project.name, step })));
  return (
    <>
      <Scene />
      <h1 className="voice">{greeting(viewer.timezone)}, {viewer.memberName.split(" ")[0]}.</h1>
      <p className="lead">
        {data.lastPublishedAt ? `Última atualização publicada: ${formatInstant(data.lastPublishedAt, viewer.timezone)}.` : "Nada foi publicado para você ainda."}
      </p>

      {data.projects.length > 0 ? (
        <dl className="facts" aria-label="Resumo do que está publicado para você">
          <div><dt>Projetos ativos</dt><dd>{data.counts.activeProjects}</dd></div>
          <div><dt>Tarefas em andamento</dt><dd>{data.counts.tasksDoing}</dd></div>
          <div><dt>Em revisão</dt><dd>{data.counts.tasksInReview}</dd></div>
          <div><dt>Aguardando seu retorno</dt><dd>{data.counts.tasksWaiting}</dd></div>
        </dl>
      ) : null}
      {data.projects.length > 0 ? <p className="meta">Os números contam só o que está publicado para você.</p> : null}

      <div className={data.upcoming.length > 0 || nextSteps.length > 0 ? "columns" : undefined}>
        {viewer.scope.sections.activities ? (
          <section aria-labelledby="hoje">
            <h2 id="hoje">Hoje</h2>
            {data.today.length === 0 ? (
              <p className="empty">Nenhuma atualização publicada hoje. <Link href={`${base}/atividades`}>Ver os dias anteriores</Link></p>
            ) : (
              [...byProject].map(([project, items]) => (
                <div className="group" key={project}>
                  <h3>{project}</h3>
                  <ul className="rows">
                    {items.map((item) => (
                      <li key={item.id}><span className="title">{item.title}</span>{item.outcome ? <span className="meta">, {outcomeLabel[item.outcome]}</span> : null}</li>
                    ))}
                  </ul>
                </div>
              ))
            )}
          </section>
        ) : null}

        {data.upcoming.length > 0 || nextSteps.length > 0 ? (
          <section aria-labelledby="proximos" className="next">
            <h2 id="proximos">Próximos passos</h2>
            <ul className="rows">
              {data.upcoming.map((item) => (
                <li key={item.id}>
                  <span className="title">{item.title}</span>
                  <div className="meta">{item.projectName} · {scheduleKindLabel[item.kind]} · {item.dateKind === "fixed" ? "data combinada" : "previsão"}: {formatDay(item.start)}{item.end && item.end !== item.start ? ` a ${formatDay(item.end)}` : ""}</div>
                </li>
              ))}
              {nextSteps.map((item) => (
                <li key={`${item.project}:${item.step}`}><span className="title">{item.step}</span><div className="meta">{item.project}</div></li>
              ))}
            </ul>
          </section>
        ) : null}

        <section aria-labelledby="projetos">
          <h2 id="projetos">Projetos</h2>
          {data.projects.length === 0 ? (
            <p className="empty">Nenhum projeto foi publicado para você ainda.</p>
          ) : (
            <ul className="rows">
              {data.projects.map((project) => (
                <li key={project.id} className="inline">
                  <Link className="title" href={`${base}/projetos/${project.id}`}>{project.name}</Link>
                  <StatusMark status={project.status} archived={project.archived} />
                </li>
              ))}
            </ul>
          )}
        </section>
      </div>
    </>
  );
}
