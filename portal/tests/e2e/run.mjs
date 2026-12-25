// End-to-end isolation and click-through over HTTP, with a real browser.
// Starts the portal on loopback against the disposable PostgreSQL in DATABASE_URL, publishes made-up
// clients through /api/v1 exactly as the Mac would, and walks three invited people through the
// screens. Each line printed is one check; the process exits with 1 if any failed.
//
//   DATABASE_URL=postgres://... npm run test:e2e
//
// The database is emptied first: never point it at real data.

import { spawn } from "node:child_process";
import { createHash, randomBytes } from "node:crypto";
import { mkdir, readFile, rm } from "node:fs/promises";
import path from "node:path";
import pg from "pg";
import { chromium } from "playwright-core";

const root = path.resolve(import.meta.dirname, "../..");
const port = Number(process.env.E2E_PORT ?? 3107);
const base = `http://127.0.0.1:${port}`;
const owner = "e2e-owner-token-e2e-owner-token-e2e-owner-0001";
const mailFile = path.join(root, "tests/.tmp/mail.jsonl");
const attachmentsDir = path.join(root, "tests/.tmp/e2e-attachments");
if (!process.env.DATABASE_URL) throw new Error("Set DATABASE_URL to a disposable PostgreSQL.");

let failures = 0;
let count = 0;
const check = (label, ok, detail = "") => {
  count += 1;
  if (!ok) failures += 1;
  console.log(`${String(count).padStart(2, "0")} ${ok ? "PASS" : "FAIL"} ${label}${detail ? `: ${detail}` : ""}`);
};

// ---- Server ------------------------------------------------------------------------------------

async function emptyDatabase() {
  const client = new pg.Client({ connectionString: process.env.DATABASE_URL });
  await client.connect();
  const { rows } = await client.query("select to_regclass('public.entity') as present");
  if (rows[0].present) {
    await client.query(`truncate table access_event, admin_event, operation, invitation, membership, entity, client, passkey, verification, session, account, "user", attachment restart identity cascade`);
  }
  await client.end();
}

function startServer() {
  const child = spawn("npx", ["next", "dev", "-p", String(port), "-H", "127.0.0.1"], {
    cwd: root,
    env: {
      ...process.env,
      NODE_ENV: "development",
      APP_URL: base,
      BETTER_AUTH_SECRET: "e2e-secret-e2e-secret-e2e-secret-e2e-01",
      OWNER_API_TOKEN: owner,
      CRON_SECRET: "e2e-cron-secret-e2e-cron-secret-e2e-01",
      EMAIL_TRANSPORT: "file",
      EMAIL_FILE: mailFile,
      ATTACHMENTS_DIR: attachmentsDir,
      PORTAL_LOCKED: "false",
      NEXT_TELEMETRY_DISABLED: "1",
    },
    stdio: ["ignore", "pipe", "pipe"],
  });
  let log = "";
  child.stdout.on("data", (chunk) => (log += chunk));
  child.stderr.on("data", (chunk) => (log += chunk));
  child.log = () => log;
  return child;
}

async function waitForHealth() {
  for (let i = 0; i < 120; i++) {
    try {
      const response = await fetch(`${base}/api/health`);
      if (response.ok) return;
    } catch {}
    await new Promise((resolve) => setTimeout(resolve, 1000));
  }
  throw new Error("the portal did not answer /api/health within two minutes");
}

// ---- Publishing, as the Mac does ---------------------------------------------------------------

const newId = (prefix) => `${prefix}_${randomBytes(8).toString("hex")}`;

async function publish(type, kind, id, clientId, revision, payload) {
  const response = await fetch(`${base}/api/v1/operations`, {
    method: "POST",
    headers: { Authorization: `Bearer ${owner}`, "Content-Type": "application/json" },
    body: JSON.stringify({ operationId: newId("operation"), type, kind, id, clientId, revision, policyVersion: 1, ...(payload ? { payload } : {}) }),
  });
  if (response.status !== 201) throw new Error(`publishing ${kind} answered ${response.status}: ${await response.text()}`);
}

// Every project gets the same view as the top level, as the Mac sends it for one policy.
const scope = (projects, more = {}) => {
  const view = {
    sections: { activities: true, schedule: true, reports: true },
    scheduleDetail: "all",
    show: { durations: true, estimatedDates: true, dependencies: true, meetings: true, progress: true, forecastNotes: true },
    ...more,
  };
  const { sections, scheduleDetail, show } = view;
  return { projects, ...view, byProject: projects.map((project) => ({ project, sections, scheduleDetail, show })) };
};

async function invite(clientId, email, name, memberScope) {
  const membershipId = newId("member");
  const membership = { email, name, access: "enabled", scope: memberScope };
  await publish("upsert", "membership", membershipId, clientId, 1, membership);
  const token = randomBytes(32).toString("base64url");
  await publish("invite", "invitation", newId("invite"), clientId, 1, { membershipId, token, sendEmail: true });
  return { membershipId, membership, token };
}

async function lastCode(email) {
  for (let i = 0; i < 20; i++) {
    const lines = (await readFile(mailFile, "utf8").catch(() => "")).trim().split("\n").filter(Boolean).map((line) => JSON.parse(line));
    const code = lines.filter((mail) => mail.to === email && /código de acesso é/.test(mail.text)).at(-1)?.text.match(/\b(\d{6})\b/)?.[1];
    if (code) return code;
    await new Promise((resolve) => setTimeout(resolve, 500));
  }
  throw new Error(`no code was mailed to ${email}`);
}

const mailsTo = async (email) =>
  (await readFile(mailFile, "utf8").catch(() => "")).trim().split("\n").filter(Boolean).map((line) => JSON.parse(line)).filter((mail) => mail.to === email).length;

// ---- Browser -----------------------------------------------------------------------------------

async function acceptInvitation(browser, person) {
  const context = await browser.newContext({ locale: "pt-BR" });
  const page = await context.newPage();
  await page.goto(`${base}/convite/${person.token}`);
  await page.getByRole("button", { name: "Confirmar convite e receber o código" }).click();
  await page.waitForURL(/\/codigo$/);
  await page.getByLabel("Código de 6 dígitos").fill(await lastCode(person.membership.email));
  await page.getByRole("button", { name: "Entrar no portal" }).click();
  await page.waitForURL(/\/c\//);
  await settled(page);
  return { context, page };
}

/// Status of a navigation, following redirects: what the person ends up seeing.
async function visit(page, url) {
  const response = await page.goto(`${base}${url}`, { waitUntil: "networkidle" });
  await settled(page);
  return { status: response?.status() ?? 0, url: page.url().replace(base, ""), text: await page.locator("body").innerText() };
}

/// Streaming is over: the loading state is gone and the page's own content is in place.
const settled = (page) => page.waitForFunction(() => !document.querySelector('[aria-busy="true"]'), null, { timeout: 60_000 });
const mainText = async (page) => {
  await settled(page);
  return page.getByRole("main").innerText();
};

// ---- Run ---------------------------------------------------------------------------------------

await mkdir(path.dirname(mailFile), { recursive: true });
await rm(mailFile, { force: true });
await rm(attachmentsDir, { recursive: true, force: true });
await emptyDatabase();
const server = startServer();
let browser;
try {
  await waitForHealth();

  // Two clients with made-up names. Nothing here is real data.
  const aurora = newId("client");
  const boreal = newId("client");
  await publish("upsert", "client", aurora, aurora, 1, { slug: "clinica-aurora", name: "Clínica Aurora", timezone: "America/Sao_Paulo" });
  await publish("upsert", "client", boreal, boreal, 1, { slug: "estudio-boreal", name: "Estúdio Boreal", timezone: "America/Sao_Paulo" });
  const site = newId("project");
  const app = newId("project");
  const identity = newId("project");
  await publish("upsert", "project", site, aurora, 1, { name: "Site novo", status: "doing", progress: { done: 1, total: 3, method: "entregas aceitas" } });
  await publish("upsert", "project", app, aurora, 1, { name: "Aplicativo de agendamento", status: "todo" });
  await publish("upsert", "project", identity, boreal, 1, { name: "Identidade visual", status: "doing" });
  const launch = newId("item");
  const design = newId("item");
  await publish("upsert", "scheduleItem", design, aurora, 1, { projectId: site, kind: "interval", title: "Desenho das páginas", start: "2026-12-07", end: "2026-12-11", dateKind: "estimate", done: false, detail: "all" });
  await publish("upsert", "scheduleItem", launch, aurora, 1, { projectId: site, kind: "milestone", title: "Lançamento do site", start: "2026-12-18", dateKind: "fixed", done: false, detail: "milestones" });
  await publish("upsert", "dependency", newId("edge"), aurora, 1, { projectId: site, fromId: design, toId: launch });
  await publish("upsert", "scheduleItem", newId("item"), aurora, 1, { projectId: app, kind: "delivery", title: "Protótipo do aplicativo", start: "2026-12-15", dateKind: "fixed", done: false, detail: "milestones" });
  await publish("upsert", "scheduleItem", newId("item"), boreal, 1, { projectId: identity, kind: "milestone", title: "Entrega do manual da marca", start: "2026-12-12", dateKind: "fixed", done: false, detail: "milestones" });
  await publish("upsert", "activity", newId("activity"), aurora, 1, { projectId: site, title: "Página inicial revisada", type: "implementation", state: "done", occurredOn: "2026-12-02" });
  await publish("upsert", "activity", newId("activity"), boreal, 1, { projectId: identity, title: "Paleta de cores escolhida", type: "delivery", state: "done", occurredOn: "2026-12-02" });
  const auroraReport = newId("report");
  // The report carries one attachment: an explicit copy, uploaded before the report that lists it.
  const minutes = Buffer.from("%PDF-1.4\nAta de teste\n%%EOF\n");
  const minutesId = newId("file");
  const minutesHash = createHash("sha256").update(minutes).digest("hex");
  const uploaded = await fetch(`${base}/api/v1/attachments/${minutesId}`, {
    method: "PUT",
    body: minutes,
    headers: {
      Authorization: `Bearer ${owner}`, "Content-Type": "application/pdf", "X-Client-Id": aurora, "X-Report-Id": auroraReport,
      "X-Content-SHA256": minutesHash, "X-File-Name": encodeURIComponent("Ata da semana.pdf"),
    },
  });
  if (uploaded.status !== 201) throw new Error(`uploading the attachment answered ${uploaded.status}: ${await uploaded.text()}`);
  await publish("upsert", "report", auroraReport, aurora, 1, {
    projectIds: [site], title: "Semana de 30 de novembro", cadence: "weekly", period: { from: "2026-11-30", to: "2026-12-06" }, version: 1,
    cutoffAt: "2026-12-06T21:00:00-03:00", sections: [{ heading: "Realizado", items: ["Página inicial revisada"] }],
    attachments: [{ id: minutesId, sha256: minutesHash }],
  });
  const minutesUrl = `${base}/c/clinica-aurora/relatorios/${auroraReport}/anexos/${minutesId}`;

  const alice = await invite(aurora, "alice@exemplo.test", "Alice Teste", scope([site]));
  const carol = await invite(aurora, "carol@exemplo.test", "Carol Teste", scope([app], { sections: { activities: true, schedule: false, reports: false } }));
  const bob = await invite(boreal, "bob@exemplo.test", "Bob Teste", scope([identity]));

  browser = await chromium.launch({ headless: true });

  // Invitations: opening the link is safe; accepting works once.
  {
    const context = await browser.newContext();
    const page = await context.newPage();
    const first = await visit(page, `/convite/${alice.token}`);
    const second = await visit(page, `/convite/${alice.token}`);
    check("opening an invitation twice consumes nothing", first.text.includes("Olá, Alice Teste") && second.text.includes("Olá, Alice Teste"), `${first.status}/${second.status} ${second.text.slice(0, 80).replace(/\n/g, " ")}`);
    check("the invitation masks the address it will send the code to", !second.text.includes("alice@exemplo.test"));
    await context.close();
  }

  const a = await acceptInvitation(browser, alice);
  check("Alice accepts her invitation and lands in her client's portal", a.page.url().endsWith("/c/clinica-aurora"));
  {
    const home = await mainText(a.page);
    check("Alice's home shows her project", home.includes("Site novo"));
    check("Alice's home shows nothing of the other project of her client", !home.includes("Aplicativo de agendamento") && !home.includes("Protótipo do aplicativo"));
    check("Alice's home shows nothing of the other client", !home.includes("Identidade visual") && !home.includes("Estúdio Boreal"));
    const tabs = await a.page.getByRole("navigation", { name: "Seções do portal" }).innerText();
    check("Alice's tabs are the six sections", ["Início", "Atividades", "Projetos", "Cronograma", "Relatórios", "Conta"].every((tab) => tabs.includes(tab)), tabs.replace(/\n/g, " | "));
    const headers = (await a.page.request.get(`${base}/c/clinica-aurora`)).headers();
    check("portal pages are never stored by a cache and are not indexed", /no-store/.test(headers["cache-control"] ?? "") && /noindex/.test(headers["x-robots-tag"] ?? ""));
    await a.page.keyboard.press("Tab");
    check("the first Tab reaches the skip link", (await a.page.evaluate(() => document.activeElement?.textContent)) === "Ir para o conteúdo");
  }

  {
    const schedule = await visit(a.page, "/c/clinica-aurora/cronograma");
    check("Cronograma opens for Alice", schedule.status === 200 && schedule.text.includes("Lançamento do site"), `${schedule.status} ${schedule.url}`);
    check("a fixed date and a forecast are said in words", schedule.text.includes("data combinada") && schedule.text.includes("previsão, não é compromisso"));
    check("the timeline has its legend and its table", (await a.page.locator("svg.timeline").count()) === 1 && (await a.page.getByRole("table").count()) === 1 && (await a.page.getByRole("list", { name: "Legenda" }).count()) === 1);
    check("the dependency between two visible items is drawn", (await a.page.locator("svg.timeline .edge").count()) === 1);
    check("Cronograma shows nothing of another project or client", !schedule.text.includes("Protótipo do aplicativo") && !schedule.text.includes("manual da marca"));
    await a.page.getByRole("link", { name: "Calendário" }).click();
    await a.page.waitForURL(/vista=calendario/);
    check("the calendar view shows the month grid", (await a.page.locator("table.month").count()) === 1);
    await a.page.goto(`${base}/c/clinica-aurora/cronograma?vista=calendario&mes=2026-12`);
    check("the calendar lists the month's items", (await mainText(a.page)).includes("Desenho das páginas"));
    await a.page.getByRole("link", { name: "Próximo mês" }).click();
    await a.page.waitForURL(/mes=2027-01/);
    check("the next month says when it has nothing", (await mainText(a.page)).includes("Nada publicado para"));
  }

  {
    const pages = ["/c/clinica-aurora/atividades?periodo=tudo", "/c/clinica-aurora/projetos", `/c/clinica-aurora/projetos/${site}`, "/c/clinica-aurora/relatorios", `/c/clinica-aurora/relatorios/${auroraReport}`, "/c/clinica-aurora/conta"];
    const statuses = [];
    for (const url of pages) statuses.push((await visit(a.page, url)).status);
    check("every section Alice may see opens", statuses.every((status) => status === 200), statuses.join(","));
    const activities = await visit(a.page, "/c/clinica-aurora/atividades?periodo=tudo");
    check("Atividades shows her project's work and not the other client's", activities.text.includes("Página inicial revisada") && !activities.text.includes("Paleta de cores"));
    const reportPage = await visit(a.page, `/c/clinica-aurora/relatorios/${auroraReport}`);
    check("the report lists its attachment by name", reportPage.text.includes("Ata da semana.pdf"));
    const file = await a.context.request.get(minutesUrl);
    check("Alice downloads the attachment as a file, with the same bytes, never cached",
      file.status() === 200 && Buffer.from(await file.body()).equals(minutes) && /^attachment;/.test(file.headers()["content-disposition"] ?? "") && /no-store/.test(file.headers()["cache-control"] ?? ""),
      `${file.status()} ${file.headers()["content-disposition"] ?? ""}`);
  }

  // Denials: by address, by id, across clients and across projects of the same client.
  {
    const denied = [];
    for (const url of ["/c/estudio-boreal", "/c/estudio-boreal/cronograma", `/c/clinica-aurora/projetos/${app}`, `/c/clinica-aurora/projetos/${identity}`, `/c/estudio-boreal/projetos/${identity}`]) {
      const result = await visit(a.page, url);
      denied.push(`${url.split("/").slice(2, 4).join("/")}=${result.status}`);
      if (result.status !== 404 || result.text.includes("Identidade visual") || result.text.includes("Aplicativo de agendamento")) {
        check(`Alice is denied ${url}`, false, `status ${result.status}`);
      }
    }
    check("Alice is denied by address and by id across projects and clients (404, no names)", denied.every((entry) => entry.endsWith("=404")), denied.join(" "));
  }

  const c = await acceptInvitation(browser, carol);
  {
    const tabs = await c.page.getByRole("navigation", { name: "Seções do portal" }).innerText();
    check("Carol's link has no schedule or reports: the tabs do not offer them", !tabs.includes("Cronograma") && !tabs.includes("Relatórios"), tabs.replace(/\n/g, " | "));
    check("typing the schedule address does not open it for Carol", (await visit(c.page, "/c/clinica-aurora/cronograma")).status === 404);
    check("typing a report address does not open it for Carol", (await visit(c.page, `/c/clinica-aurora/relatorios/${auroraReport}`)).status === 404);
    check("the attachment address gives Carol 404", (await c.context.request.get(minutesUrl)).status() === 404);
    const home = await visit(c.page, "/c/clinica-aurora");
    check("Carol sees her project and not Alice's", home.text.includes("Aplicativo de agendamento") && !home.text.includes("Site novo"));
  }

  const b = await acceptInvitation(browser, bob);
  {
    check("Bob lands in his own client", b.page.url().endsWith("/c/estudio-boreal"));
    const other = await visit(b.page, "/c/clinica-aurora");
    check("Bob is denied the other client", other.status === 404 && !other.text.includes("Site novo"));
    check("the other client's attachment gives Bob 404", (await b.context.request.get(minutesUrl)).status() === 404);
  }

  // Invitations are single use.
  {
    const context = await browser.newContext();
    const page = await context.newPage();
    const replay = await visit(page, `/convite/${alice.token}`);
    check("an accepted invitation cannot be used again", replay.text.includes("Este convite não está disponível"));
    await context.close();
  }

  // Phone width (390 px) with reduced motion: nothing runs wider than the screen and nothing moves.
  {
    const context = await browser.newContext({
      storageState: await a.context.storageState(), locale: "pt-BR", viewport: { width: 390, height: 844 }, reducedMotion: "reduce",
    });
    const page = await context.newPage();
    const wide = [];
    for (const section of ["", "/atividades", "/projetos", `/projetos/${site}`, "/cronograma", "/relatorios", `/relatorios/${auroraReport}`, "/conta"]) {
      const result = await visit(page, `/c/clinica-aurora${section}`);
      const fits = await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth);
      if (result.status !== 200 || !fits) wide.push(`${section || "/"}=${result.status}${fits ? "" : ":wider"}`);
    }
    check("at 390 px every section of Alice's opens and nothing runs wider than the screen", wide.length === 0, wide.join(" "));
    const tabsFit = await page.locator(".tabs a").evaluateAll((links) => links.length === 6 && links.every((link) => link.getBoundingClientRect().right <= innerWidth));
    check("at 390 px the six tabs are on screen without scrolling", tabsFit);
    const still = await page.evaluate(() => matchMedia("(prefers-reduced-motion: reduce)").matches && document.getAnimations().length === 0
      && [...document.querySelectorAll("a, button")].every((element) => getComputedStyle(element).transitionDuration.split(",").every((value) => parseFloat(value) === 0)));
    check("with reduced motion nothing animates and no link or button has a transition", still);

    // A refused update of something Alice sees is said on her pages, as text, without animation.
    const refused = await fetch(`${base}/api/v1/operations`, {
      method: "POST",
      headers: { Authorization: `Bearer ${owner}`, "Content-Type": "application/json" },
      body: JSON.stringify({ operationId: newId("operation"), type: "upsert", kind: "scheduleItem", id: design, clientId: aurora, revision: 2, policyVersion: 1,
        payload: { projectId: identity, kind: "interval", title: "Desenho das páginas", start: "2026-12-07", end: "2026-12-11", dateKind: "estimate", done: false, detail: "all" } }),
    });
    await visit(page, "/c/clinica-aurora/cronograma");
    const warning = page.locator('[data-test="sync-error"]');
    check("a refused update shows a sync error on Alice's pages", refused.status >= 400 && (await warning.count()) === 1 && (await warning.innerText()).includes("não pôde ser aplicada"), `${refused.status}`);
    const carolPage = await visit(c.page, "/c/clinica-aurora");
    check("Carol, who does not see that project, gets no sync error", carolPage.status === 200 && !carolPage.text.includes("não pôde ser aplicada"));
    await publish("upsert", "scheduleItem", design, aurora, 3, { projectId: site, kind: "interval", title: "Desenho das páginas", start: "2026-12-07", end: "2026-12-11", dateKind: "estimate", done: false, detail: "all" });
    check("the next applied update clears it", !(await visit(page, "/c/clinica-aurora/cronograma")).text.includes("não pôde ser aplicada"));
    await context.close();
  }

  // Revocation takes effect on the very next request, for that link only.
  await publish("upsert", "membership", alice.membershipId, aurora, 2, { ...alice.membership, access: "revoked" });
  {
    const after = await visit(a.page, "/c/clinica-aurora");
    check("Alice's next request after revocation is denied", after.status === 404 && !after.text.includes("Site novo"));
    check("after revocation the attachment gives Alice 404", (await a.context.request.get(minutesUrl)).status() === 404);
    const carolStill = await visit(c.page, "/c/clinica-aurora");
    check("revoking Alice leaves Carol's link working", carolStill.status === 200 && carolStill.text.includes("Aplicativo de agendamento"));
  }

  // Report e-mails: Bob picks his own choice in Conta, the server keeps it and sends by it.
  {
    await visit(b.page, "/c/estudio-boreal/conta");
    check("report e-mails start off", await b.page.getByRole("radio", { name: "Nenhum" }).isChecked());
    await b.page.getByRole("radio", { name: "Só relatórios novos" }).check();
    await b.page.getByRole("button", { name: "Salvar avisos" }).click();
    await b.page.waitForLoadState("networkidle");
    await visit(b.page, "/c/estudio-boreal/conta");
    check("Bob's choice of report e-mails is kept after reload", await b.page.getByRole("radio", { name: "Só relatórios novos" }).isChecked());
    const before = await mailsTo("bob@exemplo.test");
    const borealReport = newId("report");
    const week = { projectIds: [identity], title: "Semana", cadence: "weekly", period: { from: "2026-11-30", to: "2026-12-06" }, version: 1, cutoffAt: "2026-12-06T21:00:00-03:00", sections: [{ heading: "Realizado", items: ["Paleta"] }] };
    await publish("upsert", "report", borealReport, boreal, 1, week);
    await publish("upsert", "report", borealReport, boreal, 2, { ...week, version: 2, sections: [{ heading: "Realizado", items: ["Paleta revista"] }] });
    check("a new report mails Bob once and its correction does not", (await mailsTo("bob@exemplo.test")) === before + 1, `${(await mailsTo("bob@exemplo.test")) - before}`);
  }

  // Sign out and sign in again with a code.
  {
    await visit(b.page, "/c/estudio-boreal/conta");
    await b.page.getByRole("button", { name: "Sair deste dispositivo" }).click();
    await b.page.waitForURL(/\/entrar/);
    const out = await visit(b.page, "/c/estudio-boreal");
    check("after signing out the portal sends Bob to sign in", out.url.startsWith("/entrar"));
    await b.page.getByLabel(/e-mail/i).fill("bob@exemplo.test");
    await b.page.getByRole("button", { name: /código/i }).click();
    await b.page.waitForURL(/\/entrar\/codigo/);
    await b.page.getByLabel(/código/i).first().fill(await lastCode("bob@exemplo.test"));
    await b.page.getByRole("button", { name: /Entrar/ }).click();
    await b.page.waitForURL((url) => !url.pathname.startsWith("/entrar"));
    const back = await visit(b.page, "/c/estudio-boreal");
    check("Bob signs in again with a code and reads his portal", back.status === 200 && back.text.includes("Identidade visual"));
  }

  // An unknown address gets the same answer and no mail.
  {
    const context = await browser.newContext();
    const page = await context.newPage();
    await page.goto(`${base}/entrar`);
    await page.getByLabel(/e-mail/i).fill("ninguem@exemplo.test");
    await page.getByRole("button", { name: /código/i }).click();
    await page.waitForURL(/\/entrar\/codigo/);
    await new Promise((resolve) => setTimeout(resolve, 1500));
    check("an unknown address sees the same next step and receives no mail", (await mailsTo("ninguem@exemplo.test")) === 0);
    const anonymous = await context.request.get(`${base}/c/clinica-aurora`, { maxRedirects: 0 });
    check("without a session a client page answers 307 to sign in, before any content", anonymous.status() === 307 && (anonymous.headers().location ?? "").endsWith("/entrar"));
    const file = await context.request.get(minutesUrl, { maxRedirects: 0 });
    check("without a session the attachment answers 307 to sign in, never the file", file.status() === 307 && (file.headers().location ?? "").endsWith("/entrar"));
    await context.close();
  }
} catch (error) {
  check("the run finished", false, error instanceof Error ? error.message : String(error));
} finally {
  await browser?.close();
  server.kill("SIGTERM");
  if (failures > 0) console.log(server.log().split("\n").filter((line) => /error|Error/.test(line)).slice(-15).join("\n"));
}

console.log(`\n${count - failures} of ${count} checks passed.`);
process.exit(failures > 0 ? 1 : 0);
