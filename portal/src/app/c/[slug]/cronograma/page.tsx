import Link from "next/link";
import { notFound } from "next/navigation";
import { projects, schedule, todayIn, type ScheduleItemView } from "@/lib/access";
import { addDays, daysBetween, formatDay, formatDayLong, formatDayYear, formatInstant, formatMonth, scheduleKindLabel, startOfWeek } from "@/lib/format";
import { list, requireViewer, single } from "@/lib/portal";

export const metadata = { title: "Cronograma" };

type Props = { params: Promise<{ slug: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> };

/// Fixed or estimate, done or planned: always said in words, the shape only repeats it (test 4).
const situation = (item: ScheduleItemView) =>
  item.done ? "concluído" : item.dateKind === "fixed" ? "data combinada" : "previsão, não é compromisso";

const when = (item: ScheduleItemView) => (item.end && item.end !== item.start ? `${formatDay(item.start)} a ${formatDayYear(item.end)}` : formatDayYear(item.start));

export default async function Schedule({ params, searchParams }: Props) {
  const { slug } = await params;
  const query = await searchParams;
  const viewer = await requireViewer(slug, "cronograma");
  // A section the link does not include does not exist for this member, even by typing the address.
  if (!viewer.scope.sections.schedule) notFound();
  const base = `/c/${viewer.slug}/cronograma`;
  const today = todayIn(viewer.timezone);
  const allProjects = await projects(viewer);
  const chosen = list(query.projeto).filter((id) => allProjects.some((project) => project.id === id));
  const view = single(query.vista) === "calendario" ? "calendario" : "timeline";
  const month = /^\d{4}-\d{2}$/.test(single(query.mes) ?? "") ? `${single(query.mes)}-01` : `${today.slice(0, 7)}-01`;
  const data = await schedule(viewer, { projects: chosen });

  const link = (changes: Record<string, string>) => {
    const next = new URLSearchParams();
    for (const id of chosen) next.append("projeto", id);
    next.set("vista", view);
    if (view === "calendario") next.set("mes", month.slice(0, 7));
    for (const [key, value] of Object.entries(changes)) next.set(key, value);
    return `${base}?${next.toString()}`;
  };

  return (
    <>
      <h1 className="page">Cronograma</h1>
      <p className="lead">Marcos, entregas e períodos publicados para você. Somente leitura.</p>
      <p className="meta">
        {data.lastPublishedAt ? `Última publicação: ${formatInstant(data.lastPublishedAt, viewer.timezone)}.` : "Nada publicado ainda."}
      </p>
      <nav className="switch" aria-label="Visualização">
        <Link href={link({ vista: "timeline" })} prefetch={false} aria-current={view === "timeline" ? "true" : undefined}>Timeline</Link>
        <Link href={link({ vista: "calendario" })} prefetch={false} aria-current={view === "calendario" ? "true" : undefined}>Calendário</Link>
      </nav>
      {allProjects.length > 1 ? (
        <form className="filters" method="get" action={base}>
          <input type="hidden" name="vista" value={view} />
          {view === "calendario" ? <input type="hidden" name="mes" value={month.slice(0, 7)} /> : null}
          <fieldset>
            <legend>Projetos</legend>
            <div className="checks">
              {allProjects.map((project) => (
                <label key={project.id}><input type="checkbox" name="projeto" value={project.id} defaultChecked={chosen.includes(project.id)} />{project.name}</label>
              ))}
            </div>
          </fieldset>
          <button type="submit">Filtrar</button>
        </form>
      ) : null}

      {data.items.length === 0 ? (
        <p className="empty">Nenhum marco, entrega ou período publicado{chosen.length > 0 ? " para os projetos escolhidos" : ""}.</p>
      ) : view === "timeline" ? (
        <Timeline items={data.items} edges={data.edges} today={today} />
      ) : (
        <Calendar items={data.items} month={month} today={today} link={link} />
      )}
    </>
  );
}

function Legend() {
  return (
    <ul className="legend" aria-label="Legenda">
      <li><svg viewBox="0 0 28 14" aria-hidden="true"><rect className="mark" x="2" y="3" width="24" height="8" rx="2" /></svg>Período com data combinada</li>
      <li><svg viewBox="0 0 28 14" aria-hidden="true"><rect className="mark estimate" x="2" y="3" width="24" height="8" rx="2" /></svg>Previsão</li>
      <li><svg viewBox="0 0 28 14" aria-hidden="true"><path className="mark" d="M14 2l5 5-5 5-5-5z" /></svg>Marco ou entrega, sem duração</li>
      <li><svg viewBox="0 0 28 14" aria-hidden="true"><path className="mark done" d="M14 2l5 5-5 5-5-5z" /></svg>Concluído</li>
    </ul>
  );
}

const ROW = 32;
const LABEL = 220;

function Timeline({ items, edges, today }: { items: ScheduleItemView[]; edges: { fromId: string; toId: string }[]; today: string }) {
  const first = items.reduce((min, item) => (item.start < min ? item.start : min), today);
  const last = items.reduce((max, item) => ((item.end ?? item.start) > max ? item.end ?? item.start : max), today);
  const start = addDays(first, -3);
  const days = daysBetween(start, last) + 7;
  const dayWidth = Math.max(8, Math.min(28, 720 / days));
  const width = LABEL + days * dayWidth;
  const height = ROW * (items.length + 1);
  const x = (iso: string) => LABEL + daysBetween(start, iso) * dayWidth;
  const row = new Map(items.map((item, index) => [item.id, index]));
  // One label per week, Monday first.
  const weeks: string[] = [];
  for (let monday = startOfWeek(addDays(start, 6)); daysBetween(monday, last) >= -7; monday = addDays(monday, 7)) weeks.push(monday);

  return (
    <>
      <div className="scroll only-wide">
        {/* The drawing repeats the table below; assistive technology reads the table. */}
        <svg className="timeline" width={width} height={height} viewBox={`0 0 ${width} ${height}`} aria-hidden="true">
          {weeks.map((monday) => (
            <g key={monday}>
              <line className="grid" x1={x(monday)} x2={x(monday)} y1={ROW - 8} y2={height} />
              <text className="faint" x={x(monday) + 4} y={18}>{formatDay(monday)}</text>
            </g>
          ))}
          <line className="today" x1={x(today) + dayWidth / 2} x2={x(today) + dayWidth / 2} y1={ROW - 8} y2={height} />
          {edges.map((edge) => {
            const from = items[row.get(edge.fromId) ?? -1];
            const to = items[row.get(edge.toId) ?? -1];
            if (!from || !to) return null;
            const fy = ROW * ((row.get(from.id) ?? 0) + 1) + ROW / 2;
            const ty = ROW * ((row.get(to.id) ?? 0) + 1) + ROW / 2;
            const fx = x(from.end ?? from.start) + dayWidth;
            return <path key={`${edge.fromId}-${edge.toId}`} className="edge" d={`M${fx} ${fy}h6V${ty}H${x(to.start)}`} />;
          })}
          {items.map((item, index) => {
            const y = ROW * (index + 1);
            const mid = y + ROW / 2;
            const kind = `mark${item.dateKind === "estimate" ? " estimate" : ""}${item.done ? " done" : ""}`;
            const hasSpan = item.end && item.end !== item.start;
            return (
              <g key={item.id}>
                <text x={8} y={mid + 4}>{item.title.length > 28 ? `${item.title.slice(0, 27)}…` : item.title}</text>
                {hasSpan ? (
                  <rect className={kind} x={x(item.start) + 1} y={mid - 6} width={Math.max(daysBetween(item.start, item.end!) + 1, 1) * dayWidth - 2} height={12} rx={3} />
                ) : (
                  // A date with no duration is a point, never a bar of invented length.
                  <path className={kind} d={`M${x(item.start) + dayWidth / 2} ${mid - 7}l7 7-7 7-7-7z`} />
                )}
              </g>
            );
          })}
        </svg>
      </div>
      <Legend />
      <ItemTable items={items} today={today} caption="Itens do cronograma, em ordem de data" />
    </>
  );
}

function ItemTable({ items, today, caption }: { items: ScheduleItemView[]; today: string; caption: string }) {
  return (
    <div className="scroll">
      <table>
        <caption>{caption}</caption>
        <thead><tr><th scope="col">Item</th><th scope="col" className="only-wide">Projeto</th><th scope="col">Quando</th><th scope="col">Situação</th></tr></thead>
        <tbody>
          {items.map((item) => (
            <tr key={item.id}>
              <th scope="row">
                {item.title}
                <div className="meta only-narrow">{item.projectName}</div>
                <div className="meta">{scheduleKindLabel[item.kind]}{item.note ? ` · ${item.note}` : ""}</div>
              </th>
              <td className="only-wide">{item.projectName}</td>
              <td>{when(item)}{!item.done && (item.end ?? item.start) < today ? <div className="meta">data já passou</div> : null}</td>
              <td>{situation(item)}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

function Calendar({ items, month, today, link }: { items: ScheduleItemView[]; month: string; today: string; link: (changes: Record<string, string>) => string }) {
  const nextMonth = addDays(month, 32).slice(0, 7);
  const previousMonth = addDays(month, -1).slice(0, 7);
  const lastDay = addDays(`${nextMonth}-01`, -1);
  const gridStart = startOfWeek(month);
  // Whole weeks, Monday first, from the week of the 1st to the week of the last day.
  const weeks: string[][] = [];
  for (let monday = gridStart; monday <= lastDay; monday = addDays(monday, 7)) {
    weeks.push(Array.from({ length: 7 }, (_, offset) => addDays(monday, offset)));
  }
  const on = (day: string) => items.filter((item) => item.start <= day && (item.end ?? item.start) >= day);
  const inMonth = items.filter((item) => item.start <= lastDay && (item.end ?? item.start) >= month);
  const weekdays = ["Seg", "Ter", "Qua", "Qui", "Sex", "Sáb", "Dom"];

  return (
    <>
      <nav className="inline months" aria-label="Mês">
        <Link href={link({ mes: previousMonth })} prefetch={false}>Mês anterior</Link>
        <h2 aria-live="polite">{formatMonth(month)}</h2>
        <Link href={link({ mes: nextMonth })} prefetch={false}>Próximo mês</Link>
        {month.slice(0, 7) !== today.slice(0, 7) ? <Link href={link({ mes: today.slice(0, 7) })} prefetch={false}>Este mês</Link> : null}
      </nav>
      <table className="month">
        <caption>Calendário de {formatMonth(month)}. A lista abaixo traz o mesmo conteúdo.</caption>
        <thead><tr>{weekdays.map((name) => <th key={name} scope="col">{name}</th>)}</tr></thead>
        <tbody>
          {weeks.map((week) => (
            <tr key={week[0]}>
              {week.map((day) => (
                <td key={day} className={`${day.slice(0, 7) !== month.slice(0, 7) ? "out" : ""}${day === today ? " is-today" : ""}`}>
                  <span className="num">{Number(day.slice(8))}</span>
                  {day === today ? <span className="meta"> hoje</span> : null}
                  <ul>
                    {on(day).map((item) => (
                      <li key={item.id}>{item.title} <span className="meta">({situation(item)})</span></li>
                    ))}
                  </ul>
                </td>
              ))}
            </tr>
          ))}
        </tbody>
      </table>
      {inMonth.length === 0 ? (
        <p className="empty">Nada publicado para {formatMonth(month)}.</p>
      ) : (
        <>
          <h2>Neste mês</h2>
          <ul className="rows">
            {inMonth.map((item) => (
              <li key={item.id}>
                <span className="title">{item.title}</span>
                <div className="meta">{scheduleKindLabel[item.kind]} · {item.projectName} · {when(item)} · {situation(item)}</div>
                {item.start === item.end || !item.end ? null : <div className="meta">De {formatDayLong(item.start)} a {formatDayLong(item.end)}</div>}
              </li>
            ))}
          </ul>
        </>
      )}
    </>
  );
}
