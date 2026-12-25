import { z } from "zod";

// Every object is strict: a field this file does not name is refused, never ignored. That is what
// keeps a new private field of the Mac's model private until someone adds it here on purpose.

const id = z.string().regex(/^[A-Za-z0-9_-]{8,64}$/);
const line = (max: number) => z.string().trim().min(1).max(max);
const day = z
  .string()
  .regex(/^\d{4}-\d{2}-\d{2}$/)
  .refine((value) => !Number.isNaN(Date.parse(`${value}T00:00:00Z`)) && new Date(`${value}T00:00:00Z`).toISOString().startsWith(value));
const instant = z.iso.datetime({ offset: true });
const timezone = z.string().refine((zone) => {
  try {
    new Intl.DateTimeFormat("en", { timeZone: zone });
    return true;
  } catch {
    return false;
  }
});

/// External states, mapped from the private columns on the Mac.
export const externalStatus = z.enum(["todo", "doing", "review", "done", "waiting"]);
export const activityType = z.enum([
  "implementation", "fix", "maintenance", "meeting", "training", "research", "support", "review", "delivery", "other",
]);

/// The client's logo inline: base64 of at most 48 KB whose first bytes say the type it claims.
const logo = z.strictObject({
  contentType: z.enum(["image/png", "image/jpeg"]),
  data: z.string().max(65_536).regex(/^[A-Za-z0-9+/]+={0,2}$/),
}).refine((value) => value.data.startsWith(value.contentType === "image/png" ? "iVBORw0KGgo" : "/9j/"));

const client = z.strictObject({
  slug: z.string().regex(/^[a-z0-9](?:[a-z0-9-]{1,38}[a-z0-9])$/),
  name: line(120),
  /// Zone used for "today" and "this week" in this client's portal.
  timezone,
  logo: logo.optional(),
});

const project = z.strictObject({
  name: line(160),
  description: line(2000).optional(),
  status: externalStatus,
  lastProgress: line(500).optional(),
  nextSteps: z.array(line(300)).max(10).optional(),
  /// Shown only with its method and denominator, never inferred from a card count.
  progress: z.strictObject({ done: z.int().min(0), total: z.int().min(1), method: line(160) }).refine((p) => p.done <= p.total).optional(),
  /// Archived on the Mac and kept here by the owner's choice; never `false`.
  archived: z.literal(true).optional(),
});

const task = z.strictObject({
  projectId: id,
  title: line(200),
  description: line(2000).optional(),
  status: externalStatus,
  estimatedDate: day.optional(),
});

const activity = z.strictObject({
  projectId: id,
  /// Other projects of the same client this activity also served. It still counts once.
  additionalProjectIds: z.array(id).max(10).optional(),
  taskId: id.optional(),
  title: line(200),
  type: activityType,
  description: line(4000).optional(),
  state: z.enum(["planned", "done", "canceled"]),
  outcome: z.enum(["progress", "completion", "blocker", "decision", "meeting_held", "other"]).optional(),
  /// The day the work happened, in the client's own calendar.
  occurredOn: day,
  durationMinutes: z.int().min(1).max(1440).optional(),
  /// True when this revision corrects something already published.
  corrected: z.boolean().optional(),
});

const scheduleItem = z
  .strictObject({
    projectId: id,
    kind: z.enum(["milestone", "delivery", "interval", "meeting"]),
    title: line(200),
    start: day,
    end: day.optional(),
    /// A commitment or a forecast. The portal says which in words and in shape.
    dateKind: z.enum(["fixed", "estimate"]),
    done: z.boolean(),
    /// The lowest level of detail at which this item appears.
    detail: z.enum(["milestones", "selected", "all"]),
    /// Editorial explanation of a change of forecast, written and reviewed by the owner.
    note: line(500).optional(),
  })
  .refine((item) => item.end === undefined || item.end >= item.start, { path: ["end"] })
  // A date without a duration never becomes a bar.
  .refine((item) => (item.kind === "interval") === (item.end !== undefined), { path: ["end"] });

const dependency = z.strictObject({ projectId: id, fromId: id, toId: id }).refine((edge) => edge.fromId !== edge.toId);

const report = z
  .strictObject({
    projectIds: z.array(id).min(1).max(50),
    title: line(200),
    cadence: z.enum(["daily", "weekly", "monthly", "custom"]),
    period: z.strictObject({ from: day, to: day }).refine((p) => p.from <= p.to),
    version: z.int().min(1),
    cutoffAt: instant,
    sections: z.array(z.strictObject({ heading: line(160), items: z.array(line(1000)).max(100) })).min(1).max(30),
    /// The published items this report was written from. If one is withdrawn, so is the report.
    sources: z.array(z.strictObject({ kind: z.enum(["project", "task", "activity", "scheduleItem"]), id })).max(500).optional(),
    /// Copies uploaded for this report, by id and hash. A file not listed here is never served.
    attachments: z
      .array(z.strictObject({ id, sha256: z.string().regex(/^[a-f0-9]{64}$/) }))
      .max(10)
      .refine((list) => new Set(list.map((item) => item.id)).size === list.length)
      .optional(),
  });

const view = {
  sections: z.strictObject({ activities: z.boolean(), schedule: z.boolean(), reports: z.boolean() }),
  scheduleDetail: z.enum(["milestones", "selected", "all"]),
  show: z.strictObject({
    durations: z.boolean(),
    estimatedDates: z.boolean(),
    dependencies: z.boolean(),
    meetings: z.boolean(),
    progress: z.boolean(),
    /// The owner's explanation of a changed forecast, on the schedule item it is about.
    forecastNotes: z.boolean(),
  }),
};
const projectScope = z.strictObject({ project: id, ...view });
export type ProjectScope = z.infer<typeof projectScope>;

/// The top-level view joins every project and only picks the pages to list. Each item is filtered by
/// `byProject`, so one project's wider policy never opens another.
export const memberScope = z.strictObject({
  projects: z.array(id).max(200),
  ...view,
  byProject: z.array(projectScope).max(200),
});
export type MemberScope = z.infer<typeof memberScope>;

const membership = z.strictObject({
  email: z.email().max(254).transform((value) => value.toLowerCase()),
  name: line(120),
  /// enabled: invited until the address is proven, active after. revoked is final.
  access: z.enum(["enabled", "suspended", "revoked"]),
  scope: memberScope,
  expiresAt: instant.optional(),
});

const invitation = z.strictObject({
  membershipId: id,
  /// 32 random bytes or more, base64url, minted on the Mac. Only its hash is kept here.
  token: z.string().regex(/^[A-Za-z0-9_-]{43,128}$/),
  sendEmail: z.boolean(),
});

export const payloads = { client, project, task, activity, scheduleItem, dependency, report, membership, invitation } as const;
export type Kind = keyof typeof payloads;
export type Payload<K extends Kind> = z.infer<(typeof payloads)[K]>;
export const contentKinds = ["project", "task", "activity", "scheduleItem", "dependency", "report"] as const;
export type ContentKind = (typeof contentKinds)[number];

export const envelope = z
  .strictObject({
    operationId: z.string().regex(/^[A-Za-z0-9_-]{16,64}$/),
    type: z.enum(["upsert", "withdraw", "invite"]),
    kind: z.enum(Object.keys(payloads) as [Kind, ...Kind[]]),
    id,
    clientId: id,
    revision: z.int().min(1),
    policyVersion: z.int().min(1),
    /// Required to publish again something that was withdrawn. Without it a withdrawn item stays withdrawn.
    republish: z.boolean().optional(),
    payload: z.unknown().optional(),
  })
  .superRefine((op, context) => {
    const fail = (message: string) => context.addIssue({ code: "custom", message, path: ["type"] });
    if (op.type === "invite" && op.kind !== "invitation") fail("invite applies to kind invitation");
    if (op.type !== "invite" && op.kind === "invitation") fail("kind invitation takes type invite");
    if (op.type === "withdraw" && op.kind === "membership") fail("a membership is revoked by an upsert with access revoked");
    if (op.type === "withdraw" && op.payload !== undefined) context.addIssue({ code: "custom", message: "withdraw takes no payload", path: ["payload"] });
    if (op.type !== "withdraw" && op.payload === undefined) context.addIssue({ code: "custom", message: "payload is required", path: ["payload"] });
    if (op.kind === "client" && op.id !== op.clientId) context.addIssue({ code: "custom", message: "for kind client, id and clientId are the same", path: ["clientId"] });
  });
export type Envelope = z.infer<typeof envelope>;

/// Paths and messages only: the values that failed are never echoed back or logged.
export function issues(error: z.ZodError): { path: string; message: string }[] {
  return error.issues.map((issue) => ({ path: issue.path.join("."), message: issue.message }));
}
