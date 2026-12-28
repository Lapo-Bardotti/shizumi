// Every setting comes from the environment. A missing required one stops the boot with a clear message.

export interface Config {
  repository: string; // owner/name
  token: string; // empty for a public repository
  publicUrl: string; // no trailing slash
  appName: string;
  siteUrl: string;
  refreshMinutes: number;
  webhookSecret: string;
  statsToken: string;
  dataDir: string;
  port: number;
  includePrereleases: boolean;
  feedLimit: number;
}

export function loadConfig(env: NodeJS.ProcessEnv = process.env): Config {
  const problems: string[] = [];
  const required = (name: string): string => {
    const value = env[name]?.trim() ?? "";
    if (!value) problems.push(`${name} is required`);
    return value;
  };
  const number = (name: string, fallback: number): number => {
    const raw = env[name]?.trim();
    if (!raw) return fallback;
    const value = Number(raw);
    if (!Number.isFinite(value) || value <= 0) problems.push(`${name} must be a positive number`);
    return value;
  };

  const repository = required("GITHUB_REPOSITORY");
  if (repository && !/^[\w.-]+\/[\w.-]+$/.test(repository)) problems.push("GITHUB_REPOSITORY must look like owner/name");
  const publicUrl = required("PUBLIC_URL").replace(/\/+$/, "");
  if (publicUrl && !/^https?:\/\//.test(publicUrl)) problems.push("PUBLIC_URL must start with https://");
  const webhookSecret = env.WEBHOOK_SECRET?.trim() ?? "";
  const statsToken = env.STATS_TOKEN?.trim() ?? "";
  if (statsToken && statsToken.length < 24) problems.push("STATS_TOKEN must have at least 24 characters");

  const config: Config = {
    repository,
    token: env.GITHUB_TOKEN?.trim() ?? "",
    publicUrl,
    appName: env.APP_NAME?.trim() || "Shizumi",
    siteUrl: (env.SITE_URL?.trim() || publicUrl).replace(/\/+$/, ""),
    refreshMinutes: number("REFRESH_MINUTES", 10),
    webhookSecret,
    statsToken,
    dataDir: env.DATA_DIR?.trim() || "/data",
    port: number("PORT", 3000),
    includePrereleases: env.INCLUDE_PRERELEASES === "true",
    feedLimit: number("FEED_LIMIT", 20),
  };
  if (problems.length) throw new Error(`Invalid configuration:\n- ${problems.join("\n- ")}`);
  return config;
}
