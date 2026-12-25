import { and, arrayContained, desc, eq, gte, inArray, isNull, lte, sql } from "drizzle-orm";
import { asReader, db, reader, schema } from "@/db";
import type { ContentKind, MemberScope, Payload, ProjectScope } from "./schemas";

// The only module that reads published projections. Every function takes a Viewer, and a Viewer can
// only be made here, from a membership row. No page or route queries `entity` on its own
// ("Leitura"). Each view object is built field by field: a field that is not
// named below does not leave this file, whatever the payload holds.

const made = Symbol("viewer");

export type Viewer = {
  readonly [made]: true;
  readonly userId: string | null;
  readonly membershipId: string;
  readonly memberName: string;
  readonly clientId: string;
  readonly slug: string;
  readonly clientName: string;
  readonly timezone: string;
  readonly scope: MemberScope;
  /// The owner looking "as the client". Same projection, no access log.
  readonly preview: boolean;
};

const membershipWithClient = () =>
  db().select({ member: schema.membership, client: schema.client }).from(schema.membership)
    .innerJoin(schema.client, eq(schema.client.id, schema.membership.clientId));

function toViewer(row: { member: typeof schema.membership.$inferSelect; client: typeof schema.client.$inferSelect }, preview: boolean): Viewer {
  return {
    [made]: true, userId: row.member.userId, membershipId: row.member.id, memberName: row.member.name, clientId: row.client.id,
    slug: row.client.slug, clientName: row.client.name, timezone: row.client.timezone, scope: row.member.scope as MemberScope, preview,
  };
}

/// What makes a link usable right now: accepted by this identity, not suspended, revoked or expired,
/// for a client that was not withdrawn. Checked on every request, never cached.
const usable = (userId: string) =>
  and(
    eq(schema.membership.userId, userId),
    eq(schema.membership.state, "active"),
    isNull(schema.client.withdrawnAt),
    sql`(${schema.membership.expiresAt} is null or ${schema.membership.expiresAt} > now())`,
  );

/// The portals this identity may open. Links to different clients stay independent.
export async function portalsOf(userId: string): Promise<{ slug: string; name: string }[]> {
  const rows = await membershipWithClient().where(usable(userId)).orderBy(schema.client.name);
  return rows.map((row) => ({ slug: row.client.slug, name: row.client.name }));
}

/// The viewer of one client's portal, or null. A wrong address and an address the person may not
/// open give the same null, so the answer does not say which clients exist.
export async function viewerFor(userId: string, slug: string): Promise<Viewer | null> {
  const [row] = await membershipWithClient().where(and(usable(userId), eq(schema.client.slug, slug)));
  return row ? toViewer(row, false) : null;
}

/// Which report e-mails a member wants: "all" adds corrections to new reports.
export const reportMailChoices = ["all", "new", "none"] as const;
export type ReportMail = (typeof reportMailChoices)[number];
export type ReportChange = "new" | "corrected";

/// Members of a client who asked for an e-mail on this kind of report change and can open the portal right
/// now. Checked again at the moment of sending, so a link suspended in between gets nothing.
export async function reportSubscribers(clientId: string, change: ReportChange): Promise<{ viewer: Viewer; email: string }[]> {
  const wanted: ReportMail[] = change === "new" ? ["all", "new"] : ["all"];
  const rows = await membershipWithClient().where(and(
    eq(schema.membership.clientId, clientId), inArray(schema.membership.reportMail, wanted), eq(schema.membership.state, "active"),
    isNull(schema.client.withdrawnAt), sql`${schema.membership.userId} is not null`,
    sql`(${schema.membership.expiresAt} is null or ${schema.membership.expiresAt} > now())`,
  ));
  return rows.map((row) => ({ viewer: toViewer(row, false), email: row.member.email }));
}

/// The member's own choice of report e-mails. Anything outside the list is ignored, never stored.
export async function setReportMail(viewer: Viewer, choice: unknown): Promise<void> {
  if (viewer.preview || !reportMailChoices.includes(choice as ReportMail)) return;
  await db().update(schema.membership).set({ reportMail: choice as ReportMail }).where(eq(schema.membership.id, viewer.membershipId));
}

export async function reportMailOf(viewer: Viewer): Promise<ReportMail> {
  const [row] = await db().select({ choice: schema.membership.reportMail }).from(schema.membership).where(eq(schema.membership.id, viewer.membershipId));
  return row?.choice ?? "none";
}

/// For the owner's preview: what this member sees, or would see once the invitation is accepted.
export async function previewViewer(membershipId: string): Promise<Viewer | null> {
  const [row] = await membershipWithClient()
    .where(and(eq(schema.membership.id, membershipId), inArray(schema.membership.state, ["invited", "active"]), isNull(schema.client.withdrawnAt)));
  return row ? toViewer(row, true) : null;
}

// MARK: Views

export type ProjectView = {
  id: string; name: string; description?: string; status: Payload<"project">["status"]; lastProgress?: string; nextSteps: string[];
  progress?: { done: number; total: number; method: string }; updatedAt: string; archived?: true;
};
export type TaskView = { id: string; projectId: string; title: string; description?: string; status: Payload<"task">["status"]; estimatedDate?: string };
export type ActivityView = {
  id: string; projectId: string; projectName: string; alsoIn: string[]; title: string; type: Payload<"activity">["type"]; description?: string;
  state: Payload<"activity">["state"]; outcome?: Payload<"activity">["outcome"]; occurredOn: string; durationMinutes?: number;
  publishedAt: string; updatedAt: string; corrected: boolean;
};
export type ScheduleItemView = {
  id: string; projectId: string; projectName: string; kind: Payload<"scheduleItem">["kind"]; title: string; start: string; end?: string;
  dateKind: "fixed" | "estimate"; done: boolean; note?: string;
};
export type ScheduleView = { items: ScheduleItemView[]; edges: { fromId: string; toId: string }[]; lastPublishedAt: string | null };
export type ReportSummary = { id: string; title: string; cadence: Payload<"report">["cadence"]; period: { from: string; to: string }; version: number; cutoffAt: string; publishedAt: string };
export type AttachmentView = { id: string; name: string; contentType: string; size: number };
export type ReportView = ReportSummary & { projectNames: string[]; sections: { heading: string; items: string[] }[]; attachments: AttachmentView[] };

type Row = typeof schema.entity.$inferSelect;
const iso = (date: Date) => date.toISOString();

/// True when every project the item draws from lets it out. A project without its own entry shows nothing.
function allows(viewer: Viewer, projectIds: readonly string[], test: (own: ProjectScope) => boolean): boolean {
  return projectIds.length > 0 && projectIds.every((id) => {
    const own = viewer.scope.byProject?.find((entry) => entry.project === id);
    return own !== undefined && test(own);
  });
}

/// The projects among `ids` whose policy opens this section.
const opening = (viewer: Viewer, ids: string[], section: keyof ProjectScope["sections"]) =>
  ids.filter((id) => allows(viewer, [id], (own) => own.sections[section]));

/// Published projects of this client that the member's link names. Everything else hangs from these:
/// an item of a project outside this list, or of a withdrawn project, is not read at all.
async function allowedProjects(viewer: Viewer): Promise<Map<string, ProjectView>> {
  const ids = viewer.scope.projects;
  if (ids.length === 0) return new Map();
  const rows = await reader().select().from(schema.entity)
    .where(and(eq(schema.entity.clientId, viewer.clientId), eq(schema.entity.kind, "project"), isNull(schema.entity.withdrawnAt), inArray(schema.entity.id, ids)));
  return new Map(rows.map((row) => {
    const data = row.payload as Payload<"project">;
    const view: ProjectView = {
      id: row.id, name: data.name, description: data.description, status: data.status, lastProgress: data.lastProgress,
      nextSteps: data.nextSteps ?? [], updatedAt: iso(row.updatedAt), ...(data.archived ? { archived: true as const } : {}),
      ...(allows(viewer, [row.id], (own) => own.show.progress) && data.progress ? { progress: { done: data.progress.done, total: data.progress.total, method: data.progress.method } } : {}),
    };
    return [row.id, view] as const;
  }));
}

/// Rows of one kind inside the given projects. `<@` means every project the row draws from is in the list.
async function rows(viewer: Viewer, kind: ContentKind, projects: string[], period?: { from?: string; to?: string }, limit = 1000): Promise<Row[]> {
  if (projects.length === 0) return [];
  return reader().select().from(schema.entity)
    .where(and(
      eq(schema.entity.clientId, viewer.clientId), eq(schema.entity.kind, kind), isNull(schema.entity.withdrawnAt),
      arrayContained(schema.entity.projectIds, projects), sql`cardinality(${schema.entity.projectIds}) > 0`,
      period?.from ? gte(schema.entity.sortDate, period.from) : undefined, period?.to ? lte(schema.entity.sortDate, period.to) : undefined,
    ))
    // One page of at most 1000 rows.
    .orderBy(desc(schema.entity.sortDate), desc(schema.entity.updatedAt)).limit(limit);
}

const narrowed = (projects: Map<string, ProjectView>, wanted?: string[]) =>
  wanted && wanted.length > 0 ? [...projects.keys()].filter((id) => wanted.includes(id)) : [...projects.keys()];

function taskView(viewer: Viewer, row: Row): TaskView {
  const data = row.payload as Payload<"task">;
  return {
    id: row.id, projectId: data.projectId, title: data.title, description: data.description, status: data.status,
    ...(allows(viewer, row.projectIds, (own) => own.show.estimatedDates) && data.estimatedDate ? { estimatedDate: data.estimatedDate } : {}),
  };
}

function activityView(viewer: Viewer, row: Row, projects: Map<string, ProjectView>): ActivityView {
  const data = row.payload as Payload<"activity">;
  return {
    id: row.id, projectId: data.projectId, projectName: projects.get(data.projectId)?.name ?? "",
    // Other projects are named only when the member may see them too.
    alsoIn: (data.additionalProjectIds ?? []).flatMap((id) => projects.get(id)?.name ?? []),
    title: data.title, type: data.type, description: data.description, state: data.state, outcome: data.outcome, occurredOn: data.occurredOn,
    ...(allows(viewer, row.projectIds, (own) => own.show.durations) && data.durationMinutes ? { durationMinutes: data.durationMinutes } : {}),
    publishedAt: iso(row.publishedAt), updatedAt: iso(row.updatedAt), corrected: data.corrected ?? false,
  };
}

const detailRank = { milestones: 0, selected: 1, all: 2 } as const;

function scheduleItemVisible(viewer: Viewer, row: Row): boolean {
  const data = row.payload as Payload<"scheduleItem">;
  return allows(viewer, row.projectIds, (own) =>
    detailRank[data.detail] <= detailRank[own.scheduleDetail]
    && (data.kind !== "meeting" || own.show.meetings)
    && (data.dateKind !== "estimate" || own.show.estimatedDates));
}

export type ActivityFilter = { projects?: string[]; type?: string; from?: string; to?: string };

export async function activities(viewer: Viewer, filter: ActivityFilter = {}): Promise<ActivityView[]> {
  return asReader(viewer.clientId, async () => {
    if (!viewer.scope.sections.activities) return [];
    const projects = await allowedProjects(viewer);
    const found = await rows(viewer, "activity", opening(viewer, narrowed(projects, filter.projects), "activities"), filter);
    return found.map((row) => activityView(viewer, row, projects)).filter((item) => !filter.type || item.type === filter.type);
  });
}


export async function projects(viewer: Viewer): Promise<ProjectView[]> {
  return asReader(viewer.clientId, async () => {
    return [...(await allowedProjects(viewer)).values()].sort((a, b) => a.name.localeCompare(b.name, "pt-BR"));
  });
}


export async function schedule(viewer: Viewer, filter: { projects?: string[]; from?: string; to?: string } = {}): Promise<ScheduleView> {
  return asReader(viewer.clientId, async () => {
    if (!viewer.scope.sections.schedule) return { items: [], edges: [], lastPublishedAt: null };
    const allowed = await allowedProjects(viewer);
    const within = opening(viewer, narrowed(allowed, filter.projects), "schedule");
    const found = (await rows(viewer, "scheduleItem", within)).filter((row) => scheduleItemVisible(viewer, row));
    const items = found
      .map((row): ScheduleItemView => {
        const data = row.payload as Payload<"scheduleItem">;
        return {
          id: row.id, projectId: data.projectId, projectName: allowed.get(data.projectId)?.name ?? "", kind: data.kind, title: data.title,
          start: data.start, end: data.end, dateKind: data.dateKind, done: data.done,
          // Shown only where every project of the item lets notes out to this member.
          ...(data.note && allows(viewer, row.projectIds, (own) => own.show.forecastNotes === true) ? { note: data.note } : {}),
        };
      })
      .filter((item) => (!filter.to || item.start <= filter.to) && (!filter.from || (item.end ?? item.start) >= filter.from))
      .sort((a, b) => (a.start < b.start ? -1 : a.start > b.start ? 1 : a.title.localeCompare(b.title, "pt-BR")));
    const shown = new Set(items.map((item) => item.id));
    // An edge appears only when the relation itself and both of its ends are visible to this member,
    // so a hidden item cannot be guessed from a dangling line or a count.
    const edges = viewer.scope.show.dependencies
      ? (await rows(viewer, "dependency", within))
          .filter((row) => allows(viewer, row.projectIds, (own) => own.show.dependencies))
          .map((row) => row.payload as Payload<"dependency">)
          .filter((edge) => shown.has(edge.fromId) && shown.has(edge.toId))
          .map((edge) => ({ fromId: edge.fromId, toId: edge.toId }))
      : [];
    const last = found.reduce<Date | null>((latest, row) => (!latest || row.updatedAt > latest ? row.updatedAt : latest), null);
    return { items, edges, lastPublishedAt: last ? iso(last) : null };
  });
}


export type ProjectDetail = { project: ProjectView; tasks: TaskView[]; milestones: ScheduleItemView[]; activities: ActivityView[] };

export async function project(viewer: Viewer, id: string): Promise<ProjectDetail | null> {
  return asReader(viewer.clientId, async () => {
    const allowed = await allowedProjects(viewer);
    const found = allowed.get(id);
    if (!found) return null;
    // One after the other: inside the reader's transaction they share one connection.
    const tasks = await rows(viewer, "task", [id]);
    const plan = await schedule(viewer, { projects: [id] });
    const recent = await rows(viewer, "activity", opening(viewer, [id], "activities"), undefined, 20);
    return {
      project: found,
      tasks: tasks.map((row) => taskView(viewer, row)).sort((a, b) => a.title.localeCompare(b.title, "pt-BR")),
      milestones: plan.items.filter((item) => item.kind === "milestone" || item.kind === "delivery"),
      activities: recent.map((row) => activityView(viewer, row, allowed)),
    };
  });
}


function reportSummary(row: Row): ReportSummary {
  const data = row.payload as Payload<"report">;
  return {
    id: row.id, title: data.title, cadence: data.cadence, period: { from: data.period.from, to: data.period.to }, version: data.version,
    cutoffAt: data.cutoffAt, publishedAt: iso(row.publishedAt),
  };
}

/// A report is readable only while everything it was written from is still readable by this member.
/// Withdrawing an item therefore takes the reports derived from it with it.
async function reportRows(viewer: Viewer): Promise<Row[]> {
  if (!viewer.scope.sections.reports) return [];
  const allowed = await allowedProjects(viewer);
  const candidates = await rows(viewer, "report", opening(viewer, [...allowed.keys()], "reports"));
  const wanted = candidates.flatMap((row) => (row.payload as Payload<"report">).sources ?? []);
  if (wanted.length === 0) return candidates;
  const visible = new Set<string>();
  for (const kind of ["project", "task", "activity", "scheduleItem"] as const) {
    if (!wanted.some((source) => source.kind === kind)) continue;
    if (kind === "project") allowed.forEach((_, id) => visible.add(`project:${id}`));
    else if (kind === "activity") (await activities(viewer)).forEach((item) => visible.add(`activity:${item.id}`));
    else if (kind === "scheduleItem") (await schedule(viewer)).items.forEach((item) => visible.add(`scheduleItem:${item.id}`));
    else (await rows(viewer, "task", [...allowed.keys()])).forEach((row) => visible.add(`task:${row.id}`));
  }
  return candidates.filter((row) => ((row.payload as Payload<"report">).sources ?? []).every((source) => visible.has(`${source.kind}:${source.id}`)));
}

export async function reports(viewer: Viewer): Promise<ReportSummary[]> {
  return asReader(viewer.clientId, async () => {
    return (await reportRows(viewer)).map(reportSummary);
  });
}


export async function report(viewer: Viewer, id: string): Promise<ReportView | null> {
  return asReader(viewer.clientId, async () => {
    const row = (await reportRows(viewer)).find((candidate) => candidate.id === id);
    if (!row) return null;
    const data = row.payload as Payload<"report">;
    const allowed = await allowedProjects(viewer);
    return {
      ...reportSummary(row),
      projectNames: data.projectIds.flatMap((projectId) => allowed.get(projectId)?.name ?? []),
      sections: data.sections.map((section) => ({ heading: section.heading, items: [...section.items] })),
      attachments: (await listedAttachments(viewer, row)).map((file) => ({ id: file.id, name: file.name, contentType: file.contentType, size: file.size })),
    };
  });
}

/// The copies a readable report lists, each only with the hash the report names.
async function listedAttachments(viewer: Viewer, row: Row) {
  const listed = (row.payload as Payload<"report">).attachments ?? [];
  if (listed.length === 0) return [];
  const files = await reader().select().from(schema.attachment)
    .where(and(eq(schema.attachment.clientId, viewer.clientId), eq(schema.attachment.reportId, row.id), inArray(schema.attachment.id, listed.map((item) => item.id))));
  return listed.flatMap((item) => files.find((file) => file.id === item.id && file.sha256 === item.sha256) ?? []);
}

/// One attachment of a report this member can read right now, or null. Called on every download.
export async function reportAttachment(viewer: Viewer, reportId: string, attachmentId: string) {
  return asReader(viewer.clientId, async () => {
    const row = (await reportRows(viewer)).find((candidate) => candidate.id === reportId);
    const file = row ? (await listedAttachments(viewer, row)).find((item) => item.id === attachmentId) : undefined;
    return file ? { key: `${file.clientId}/${file.id}`, name: file.name, contentType: file.contentType, size: file.size, sha256: file.sha256 } : null;
  });
}


export type Overview = {
  lastPublishedAt: string | null;
  projects: ProjectView[];
  /// Counted over what this member can see, and over nothing else.
  counts: { activeProjects: number; tasksDoing: number; tasksInReview: number; tasksWaiting: number };
  today: ActivityView[];
  upcoming: ScheduleItemView[];
};

export function todayIn(timezone: string, now = new Date()): string {
  return new Intl.DateTimeFormat("en-CA", { timeZone: timezone, year: "numeric", month: "2-digit", day: "2-digit" }).format(now);
}

async function lastPublished(viewer: Viewer, ids: string[]): Promise<string | null> {
  const [last] = ids.length === 0 ? [] : await reader().select({ at: sql<Date | null>`max(${schema.entity.updatedAt})` }).from(schema.entity)
    .where(and(eq(schema.entity.clientId, viewer.clientId), isNull(schema.entity.withdrawnAt), arrayContained(schema.entity.projectIds, ids), sql`cardinality(${schema.entity.projectIds}) > 0`));
  return last?.at ? iso(new Date(last.at)) : null;
}

/// Past this many days without a publication, the pages say the data may not reflect the work now.
export const STALE_AFTER_DAYS = 14;

/// Refusals that leave the portal correct: an older copy, an item already withdrawn, an access already closed.
const HARMLESS_REFUSALS = new Set([
  "stale_revision", "withdrawn", "revoked", "client_withdrawn", "unknown_client", "unknown_membership", "already_accepted",
  "email_locked", "token_reused",
]);

export type Freshness = { lastPublishedAt: string | null; staleDays: number | null; syncError: boolean };

/// Whether what this member sees may be old ("estado desatualizado quando conhecido").
/// `syncError` is known only from this portal's own trail: the last update sent for the client, or for an item
/// this member can see, was refused and nothing for it was applied since. Refusals of items the member cannot
/// see, or of items never stored, say nothing here.
export async function freshness(viewer: Viewer, now = new Date()): Promise<Freshness> {
  return asReader(viewer.clientId, async () => {
    const allowed = await allowedProjects(viewer);
    const ids = [...allowed.keys()];
    const lastPublishedAt = await lastPublished(viewer, ids);
    const age = lastPublishedAt ? Math.floor((now.getTime() - Date.parse(lastPublishedAt)) / 86_400_000) : null;
    const events = await reader().select({ resource: schema.adminEvent.resource, at: schema.adminEvent.at, result: schema.adminEvent.result })
      .from(schema.adminEvent).where(eq(schema.adminEvent.clientId, viewer.clientId)).orderBy(desc(schema.adminEvent.id)).limit(500);
    const latest = new Map<string, string>();
    const harmless = (result: string) => result.startsWith("refused:") && HARMLESS_REFUSALS.has(result.slice(8));
    for (const event of events) if (event.resource && !harmless(event.result) && !latest.has(event.resource)) latest.set(event.resource, event.result);
    const failed = [...latest].filter(([, result]) => result.startsWith("refused:")).map(([id]) => id);
    const sees = (projectIds: string[]) => allows(viewer, projectIds, () => true);
    let syncError = failed.includes(viewer.clientId) || failed.some((id) => allowed.has(id) && sees([id]));
    if (!syncError && failed.length > 0 && ids.length > 0) {
      const stored = await reader().select({ projectIds: schema.entity.projectIds }).from(schema.entity)
        .where(and(eq(schema.entity.clientId, viewer.clientId), isNull(schema.entity.withdrawnAt), inArray(schema.entity.id, failed),
          arrayContained(schema.entity.projectIds, ids), sql`cardinality(${schema.entity.projectIds}) > 0`));
      syncError = stored.some((row) => sees(row.projectIds));
    }
    return { lastPublishedAt, staleDays: age !== null && age >= STALE_AFTER_DAYS ? age : null, syncError };
  });
}

/// The client's logo for the page header, or null. Branding of the client itself, the same for every member.
export async function clientLogo(viewer: Viewer): Promise<string | null> {
  return asReader(viewer.clientId, async () => {
    const [row] = await reader().select({ logo: schema.client.logo }).from(schema.client).where(eq(schema.client.id, viewer.clientId));
    return row?.logo ? `data:${row.logo.contentType};base64,${row.logo.data}` : null;
  });
}

export async function overview(viewer: Viewer, now = new Date()): Promise<Overview> {
  return asReader(viewer.clientId, async () => {
    const allowed = await allowedProjects(viewer);
    const ids = [...allowed.keys()];
    const today = todayIn(viewer.timezone, now);
    const tasks = await rows(viewer, "task", ids);
    const todays = await activities(viewer, { from: today, to: today });
    const plan = await schedule(viewer, { from: today });
    const statuses = tasks.map((row) => (row.payload as Payload<"task">).status);
    return {
      lastPublishedAt: await lastPublished(viewer, ids),
      projects: [...allowed.values()].sort((a, b) => a.name.localeCompare(b.name, "pt-BR")),
      counts: {
        activeProjects: [...allowed.values()].filter((item) => item.status !== "done").length,
        tasksDoing: statuses.filter((status) => status === "doing").length,
        tasksInReview: statuses.filter((status) => status === "review").length,
        tasksWaiting: statuses.filter((status) => status === "waiting").length,
      },
      today: todays,
      upcoming: plan.items.filter((item) => !item.done).slice(0, 5),
    };
  });
}


// MARK: Access log

export type AccessAction = "sign_in" | "accept_invitation" | "view" | "denied";

/// One line per human action. Never called for a prefetch, a preview by the owner, or a health check.
export async function logAccess(event: {
  viewer?: Viewer | null; userId?: string | null; clientId?: string | null; action: AccessAction; resource?: string; result: "ok" | "denied";
}): Promise<void> {
  if (event.viewer?.preview) return;
  await db().insert(schema.accessEvent).values({
    userId: event.viewer?.userId ?? event.userId ?? null, membershipId: event.viewer?.membershipId ?? null,
    clientId: event.viewer?.clientId ?? event.clientId ?? null, action: event.action, resource: event.resource ?? null, result: event.result,
  });
  if (event.viewer && event.result === "ok") {
    await db().update(schema.membership).set({ lastAccessAt: new Date() }).where(eq(schema.membership.id, event.viewer.membershipId));
  }
}
