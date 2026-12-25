const day = new Intl.DateTimeFormat("pt-BR", { day: "numeric", month: "short", timeZone: "UTC" });
const dayLong = new Intl.DateTimeFormat("pt-BR", { weekday: "long", day: "numeric", month: "long", timeZone: "UTC" });
const dayYear = new Intl.DateTimeFormat("pt-BR", { day: "numeric", month: "short", year: "numeric", timeZone: "UTC" });
const month = new Intl.DateTimeFormat("pt-BR", { month: "long", year: "numeric", timeZone: "UTC" });

const at = (iso: string) => new Date(`${iso}T00:00:00Z`);

/// Civil days travel as `yyyy-mm-dd` and are formatted in UTC, so no time zone can shift them.
export const formatDay = (iso: string) => day.format(at(iso)).replace(".", "");
export const formatDayLong = (iso: string) => dayLong.format(at(iso));
export const formatDayYear = (iso: string) => dayYear.format(at(iso)).replace(".", "");
export const formatMonth = (iso: string) => month.format(at(iso));

export function formatInstant(iso: string, timezone: string): string {
  return new Intl.DateTimeFormat("pt-BR", { day: "numeric", month: "short", hour: "2-digit", minute: "2-digit", timeZone: timezone })
    .format(new Date(iso)).replace(".", "");
}

export function addDays(iso: string, days: number): string {
  const date = at(iso);
  date.setUTCDate(date.getUTCDate() + days);
  return date.toISOString().slice(0, 10);
}

/// Monday of the week that holds `iso`.
export function startOfWeek(iso: string): string {
  return addDays(iso, -((at(iso).getUTCDay() + 6) % 7));
}

export const daysBetween = (from: string, to: string) => Math.round((at(to).getTime() - at(from).getTime()) / 86_400_000);
export const isDay = (value: unknown): value is string => typeof value === "string" && /^\d{4}-\d{2}-\d{2}$/.test(value) && !Number.isNaN(at(value).getTime());

export function formatDuration(minutes: number): string {
  const hours = Math.floor(minutes / 60);
  const rest = minutes % 60;
  if (hours === 0) return `${rest} min`;
  return rest === 0 ? `${hours} h` : `${hours} h ${rest} min`;
}

export function greeting(timezone: string, now = new Date()): string {
  const hour = Number(new Intl.DateTimeFormat("en-GB", { hour: "2-digit", hour12: false, timeZone: timezone }).format(now));
  return hour < 5 ? "Boa noite" : hour < 12 ? "Bom dia" : hour < 18 ? "Boa tarde" : "Boa noite";
}

export const statusLabel = { todo: "A fazer", doing: "Em andamento", review: "Em revisão", done: "Concluído", waiting: "Aguardando retorno" } as const;
export const typeLabel = {
  implementation: "Implementação", fix: "Correção", maintenance: "Manutenção", meeting: "Reunião", training: "Treinamento",
  research: "Pesquisa", support: "Suporte", review: "Revisão", delivery: "Entrega", other: "Outros",
} as const;
export const outcomeLabel = {
  progress: "progresso", completion: "concluído", blocker: "bloqueio", decision: "decisão", meeting_held: "realizada", other: "registrado",
} as const;
export const stateLabel = { planned: "planejada", done: "realizada", canceled: "cancelada" } as const;
export const scheduleKindLabel = { milestone: "Marco", delivery: "Entrega", interval: "Intervalo planejado", meeting: "Reunião" } as const;
export const cadenceLabel = { daily: "Diário", weekly: "Semanal", monthly: "Mensal", custom: "Período" } as const;

export const attachmentLabel = (contentType: string) => ({ "application/pdf": "PDF", "image/png": "imagem PNG", "image/jpeg": "imagem JPEG" })[contentType] ?? "arquivo";

export function formatBytes(size: number): string {
  if (size < 1024) return `${size} B`;
  const unit = size < 1024 * 1024 ? ["KB", 1024] as const : ["MB", 1024 * 1024] as const;
  return `${(size / unit[1]).toLocaleString("pt-BR", { maximumFractionDigits: 1 })} ${unit[0]}`;
}
