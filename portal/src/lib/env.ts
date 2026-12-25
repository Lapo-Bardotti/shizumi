import { z } from "zod";

/// Every variable the service reads, validated once. A missing secret stops the boot instead of
/// falling back to a default that would work and be unsafe.
/// An empty value counts as not set: compose and .env files write `NAME=` for an unused option.
const unset = <T extends z.ZodType>(type: T) => z.preprocess((value) => (value === "" ? undefined : value), type.optional());

const schema = z.object({
  NODE_ENV: z.enum(["development", "test", "production"]).default("development"),
  APP_URL: z.url(),
  DATABASE_URL: z.string().min(1),
  BETTER_AUTH_SECRET: z.string().min(32),
  /// The Mac's only credential. High entropy: 32 random bytes or more, base64 or hex.
  OWNER_API_TOKEN: z.string().min(40),
  CRON_SECRET: z.string().min(32),
  EMAIL_TRANSPORT: z.enum(["resend", "console", "file"]).default("console"),
  RESEND_API_KEY: z.string().optional(),
  EMAIL_FROM: z.string().default("Portal <portal@localhost>"),
  /// Where the "file" transport appends one JSON line per message. Tests read codes from it.
  EMAIL_FILE: z.string().optional(),
  /// Visitors see a maintenance page; the publication API keeps accepting the owner (restore procedure).
  PORTAL_LOCKED: z.enum(["true", "false"]).default("false"),
  ACCESS_LOG_RETENTION_DAYS: z.coerce.number().int().min(1).default(90),
  ADMIN_LOG_RETENTION_DAYS: z.coerce.number().int().min(1).default(730),
  INVITATION_HOURS: z.coerce.number().int().min(1).max(720).default(72),
  /// Connected GitHub mode (optional). Without the secret the webhook answers 503.
  GITHUB_WEBHOOK_SECRET: unset(z.string().min(32)),
  /// The GitHub App that reads state back (reconciliation). Both or neither.
  GITHUB_APP_ID: unset(z.string().regex(/^\d+$/)),
  GITHUB_APP_PRIVATE_KEY: unset(z.string()),
  /// The App's OAuth client, for the owner's browser authorisation. Both or neither.
  GITHUB_APP_CLIENT_ID: unset(z.string().regex(/^[A-Za-z0-9.]{1,100}$/)),
  GITHUB_APP_CLIENT_SECRET: unset(z.string().min(20)),
  /// Folder of the attachment copies. A Docker volume in production; never served as static files.
  ATTACHMENTS_DIR: z.string().min(1).default("./data/attachments"),
  /// The owner's web console for urgent suspension or revocation away from the Mac. Off unless asked.
  ADMIN_CONSOLE: z.enum(["true", "false"]).default("false"),
});

export type Env = z.infer<typeof schema>;

let cached: Env | undefined;

export function env(): Env {
  if (cached) return cached;
  const parsed = schema.parse(process.env);
  if (parsed.NODE_ENV === "production") {
    if (parsed.EMAIL_TRANSPORT !== "resend" || !parsed.RESEND_API_KEY) {
      throw new Error("In production EMAIL_TRANSPORT must be resend and RESEND_API_KEY must be set.");
    }
    if (!parsed.APP_URL.startsWith("https://")) throw new Error("In production APP_URL must be https.");
  }
  if (!parsed.GITHUB_APP_ID !== !parsed.GITHUB_APP_PRIVATE_KEY) throw new Error("Set GITHUB_APP_ID and GITHUB_APP_PRIVATE_KEY together, or neither.");
  if (!parsed.GITHUB_APP_CLIENT_ID !== !parsed.GITHUB_APP_CLIENT_SECRET) throw new Error("Set GITHUB_APP_CLIENT_ID and GITHUB_APP_CLIENT_SECRET together, or neither.");
  cached = parsed;
  return parsed;
}

export const isLocked = () => env().PORTAL_LOCKED === "true";
