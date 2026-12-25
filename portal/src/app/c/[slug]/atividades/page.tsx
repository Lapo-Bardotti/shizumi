import Link from "next/link";
import { activities, projects, todayIn } from "@/lib/access";
import { addDays, formatDayLong, formatDuration, formatInstant, isDay, outcomeLabel, startOfWeek, stateLabel, typeLabel } from "@/lib/format";
import { list, requireViewer, single } from "@/lib/portal";

export const metadata = { title: "Atividades" };

type Props = { params: Promise<{ slug: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> };

export default async function Activities({ params, searchParams }: Props) {
  const { slug } = await params;
  const query = await searchParams;
  const viewer = await requireViewer(slug, "atividades");
  const base = `/c/${viewer.slug}/atividades`;
  const today = todayIn(viewer.timezone);
  const allProjects = await projects(viewer);
  const chosen = list(query.projeto).filter((id) => allProjects.some((project) => project.id === id));
  const type = single(query.tipo);
  const period = single(query.periodo) ?? "semana";
  const custom = { from: single(query.de), to: single(query.ate) };
  const range =
    period === "hoje" ? { from: today, to: today }
    : period === "ontem" ? { from: addDays(today, -1), to: addDays(today, -1) }
    : period === "tudo" ? {}
    : period === "personalizado" ? { from: isDay(custom.from) ? custom.from : undefined, to: isDay(custom.to) ? custom.to : undefined }
    : { from: startOfWeek(today), to: addDays(startOfWeek(today), 6) };
  const found = await activities(viewer, { projects: chosen, type: type && type in typeLabel ? type : undefined, ...range });
  const days = Map.groupBy(found, (item) => item.occurredOn);
  const shortcut = (key: string, label: string) => (
    <Link href={`${base}?periodo=${key}`} prefetch={false} aria-current={period === key ? "true" : undefined}>{label}</Link>
  );
  return (
    <>
      <h1 className="page">Atividades</h1>
      <p className="lead">O que foi feito, dia a dia, nos projetos publicados para você.</p>
      <nav className="switch" aria-label="Período">
        {shortcut("hoje", "Hoje")}{shortcut("ontem", "Ontem")}{shortcut("semana", "Esta semana")}{shortcut("tudo", "Tudo")}
      </nav>
      <form className="filters" method="get" action={base}>
        <input type="hidden" name="periodo" value="personalizado" />
        {allProjects.length > 1 ? (
          <fieldset>
            <legend>Projetos</legend>
            <div className="checks">
              {allProjects.map((project) => (
                <label key={project.id}><input type="checkbox" name="projeto" value={project.id} defaultChecked={chosen.includes(project.id)} />{project.name}</label>
              ))}
            </div>
          </fieldset>
        ) : null}
        <div>
          <label htmlFor="tipo">Tipo</label>
          <select id="tipo" name="tipo" defaultValue={type ?? ""}>
            <option value="">Todos os tipos</option>
            {Object.entries(typeLabel).map(([key, label]) => <option key={key} value={key}>{label}</option>)}
          </select>
        </div>
        <div><label htmlFor="de">De</label><input id="de" name="de" type="date" defaultValue={range.from ?? ""} /></div>
        <div><label htmlFor="ate">Até</label><input id="ate" name="ate" type="date" defaultValue={range.to ?? ""} /></div>
        <button type="submit">Filtrar</button>
      </form>

      {found.length === 0 ? (
        <p className="empty">Nenhuma atualização publicada para este período.</p>
      ) : (
        [...days].map(([day, items]) => (
          <section key={day} aria-label={formatDayLong(day)}>
            <h2>{formatDayLong(day)}{day === today ? " · hoje" : ""}</h2>
            {[...Map.groupBy(items, (item) => item.projectName)].map(([project, entries]) => (
              <div className="group" key={project}>
                <h3>{project}</h3>
                <ul className="rows">
                  {entries.map((item) => (
                    <li key={item.id}>
                      <div className="inline">
                        <span className="title">{item.title}</span>
                        <span className="tag">{typeLabel[item.type]}</span>
                        <span className="meta">{item.outcome ? outcomeLabel[item.outcome] : stateLabel[item.state]}{item.durationMinutes ? ` · ${formatDuration(item.durationMinutes)}` : ""}</span>
                        {item.corrected ? <span className="tag">corrigido</span> : null}
                      </div>
                      {item.description ? <p>{item.description}</p> : null}
                      {item.alsoIn.length > 0 ? <p className="meta">Também em: {item.alsoIn.join(", ")}</p> : null}
                      <p className="meta">
                        Publicado em {formatInstant(item.publishedAt, viewer.timezone)}
                        {item.updatedAt !== item.publishedAt ? `, alterado em ${formatInstant(item.updatedAt, viewer.timezone)}` : ""}
                      </p>
                    </li>
                  ))}
                </ul>
              </div>
            ))}
          </section>
        ))
      )}
    </>
  );
}
