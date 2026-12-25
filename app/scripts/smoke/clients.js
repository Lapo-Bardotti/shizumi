// Click-through of the Clients tab through the macOS accessibility API.
// Run it with `make smoke`, which starts the app on an empty "smoke" data profile first.
// It expects the first launch (onboarding sheet on screen) and types into the app, so
// leave the keyboard and the mouse alone while it runs. Each line is one check; ERROR is a failure.
//
// The Clients tab of Projects exists only with the Clients module on, so step 01 turns it on in
// Settings > Modules first. Nothing is sent anywhere: no portal address or key is ever saved, so the outbox
// only queues.
function run() {
  const se = Application("System Events");
  const proc = se.processes.byName("Shizumi");
  const log = [];
  const win = () => proc.windows[0];
  const role = el => { try { return el.role(); } catch (e) { return ""; } };
  // SwiftUI's accessibilityValue on a group arrives as AXValueDescription, not AXValue.
  const val = el => { try { const v = el.value(); if (v !== null && v !== undefined && v !== "") return String(v); } catch (e) {} try { return el.attributes.byName("AXValueDescription").value() || ""; } catch (e) { return ""; } };
  const desc = el => { try { return el.description() || ""; } catch (e) { return ""; } };
  const title = el => { try { return el.title() || ""; } catch (e) { return ""; } };
  const ident = el => { try { return el.attributes.byName("AXIdentifier").value() || ""; } catch (e) { return ""; } };
  // Static texts carry their words in the value; AppKit and toolbar controls in title or description.
  // Plain SwiftUI buttons expose neither, so the app gives the ones used here an identifier.
  const name = el => val(el) || title(el) || desc(el);
  // SwiftUI buttons name themselves only in AXAttributedDescription, which System Events cannot read; System Events'
  // description falls back to the role ("botão"). The name is read from the element under the button's centre.
  // shortcut: a button covered by a sheet reads the sheet's label; the scripts look in the sheet while one is open.
  ObjC.import("ApplicationServices");
  const axSystem = $.AXUIElementCreateSystemWide();
  // A form control is named by its row's label through AXTitleUIElement, which System Events cannot convert.
  const axRead = (e, n) => { const v = Ref(); return $.AXUIElementCopyAttributeValue(e, $(n), v) ? null : v[0]; };
  const axHit = el => { const p = el.position(), s = el.size(), hit = Ref(); return $.AXUIElementCopyElementAtPosition(axSystem, p[0] + s[0] / 2, p[1] + s[1] / 2, hit) ? null : hit[0]; };
  // JXA cannot follow the title element to its text, so a labelled control reads as a marker.
  const axLabel = el => { try { const hit = axHit(el); if (!hit) return ""; const d = axRead(hit, "AXAttributedDescription"); if (d) return String(ObjC.unwrap(ObjC.castRefToObject(d).string) || "").trim(); return axRead(hit, "AXTitleUIElement") ? "(rótulo da linha)" : ""; } catch (e) { return ""; } };
  // The tree is rebuilt while SwiftUI animates (a sheet, a dialog, the right panel), so a read is retried
  // until it is stable, and an element about to be used is looked for again until it is there.
  const all = root => { let last; for (let i = 0; i < 15; i++) { try { return root.entireContents(); } catch (e) { last = e; delay(0.4); } } throw last; };
  const wait = find => { for (let i = 0; i < 8; i++) { const el = find(); if (el) return el; delay(0.4); } return undefined; };
  const press = el => el.actions.byName("AXPress").perform();
  const of = (root, r) => all(root).filter(e => role(e) === r);
  // The app's dropdowns are buttons with a value that open a popover; the native ones are pop-up buttons.
  const selects = root => all(root).filter(e => role(e) === "AXPopUpButton" || (role(e) === "AXButton" && val(e) !== ""));
  const options = p => { if (p.menus.length) return p.menus[0].menuItems(); const list = wait(() => proc.windows().flatMap(all).find(e => role(e) === "AXPopover")); return of(list, "AXButton"); };
  const option = (p, text) => options(p).find(m => (title(m) || axLabel(m)).startsWith(text));
  // A Text marked as a header is an AXHeading whose words are only in its label.
  const texts = root => all(root).map(e => { const r = role(e); return r === "AXStaticText" ? val(e) : r === "AXHeading" ? axLabel(e) : ""; }).filter(Boolean);
  const has = text => texts(win()).some(t => t.includes(text));
  const byId = id => all(win()).find(e => ident(e) === id);
  const sheet = () => { const s = win().sheets(); return s.length ? win().sheets[0] : null; };
  const menuItem = (bar, prefix) => proc.menuBars[0].menuBarItems.byName(bar).menus[0].menuItems().find(m => (m.title() || "").startsWith(prefix));
  const menu = (bar, prefix) => { menuItem(bar, prefix).click(); delay(0.9); };
  const menuButton = label => wait(() => of(win(), "AXMenuButton").find(b => name(b).includes(label) || axLabel(b).includes(label)));
  // A menu that did not open (focus moved, animation) is closed with Escape and opened again.
  const pick = (label, item) => { let last; for (let i = 0; i < 3; i++) { try { const b = menuButton(label); press(b); delay(0.7); b.menus[0].menuItems().find(m => (m.title() || "").startsWith(item)).click(); delay(0.9); return; } catch (e) { last = e; se.keyCode(53); delay(0.6); } } throw last; };
  const button = (root, label) => wait(() => of(root, "AXButton").find(b => [val(b), title(b), desc(b), axLabel(b)].some(t => t.includes(label))));
  const need = id => wait(() => byId(id));
  const inspecting = taskTitle => of(win(), "AXTextField").some(f => val(f) === taskTitle);
  const last = (root, back) => { const b = of(root, "AXButton"); return b[b.length - 1 - (back || 0)]; };
  const type = text => { se.keystroke(text); delay(0.5); };
  const enter = () => { se.keyCode(36); delay(1.0); };
  const alive = () => se.processes.whose({ name: "Shizumi" })().length > 0;
  const step = (label, fn) => {
    if (!alive()) { log.push(label + ": ERROR app is not running"); return; }
    try { if (!proc.frontmost()) { proc.frontmost = true; delay(0.6); } log.push(label + ": " + fn()); } catch (e) { log.push(label + ": ERROR " + e.message + " @" + e.line); }
    delay(0.6);
  };

  const radio = label => wait(() => of(win(), "AXRadioButton").find(b => [title(b), desc(b)].includes(label)));
  const anyId = prefix => all(win()).some(e => ident(e).startsWith(prefix));
  const actions = id => need(id).actions().map(a => a.name().split("\n")[0].replace("Name:", ""));
  const act = (id, action) => { need(id).actions().find(a => a.name().includes(action)).perform(); delay(1.0); };

  const byPrefix = prefix => wait(() => all(win()).find(e => ident(e).startsWith(prefix)));
  const inSheet = label => button(sheet(), label);
  // Projects > Clients. The tab may be a segment or a radio button, depending on how Projects draws it.
  // Settings > Modules > Clients on, then the Settings window is closed. The second switch is Clients.
  const enableClients = () => {
    se.keystroke(",", { using: "command down" }); delay(1.5);
    // Looked up each time: System Events names a window by its title, which follows the tab.
    const settings = () => proc.windows().find(w => ident(w) === "com_apple_SwiftUI_Settings_window");
    if (!wait(settings)) throw new Error("no Settings window");
    const tab = wait(() => of(settings(), "AXButton").find(b => axLabel(b) === "Módulos"));
    if (tab) { press(tab); delay(1.0); }
    const switches = of(settings(), "AXCheckBox");
    if (switches.length < 2) throw new Error("no Clientes switch");
    if (val(switches[1]) !== "1") { press(switches[1]); delay(0.8); }
    se.keystroke("w", { using: "command down" }); delay(1.0);
    proc.frontmost = true; delay(0.6);
  };
  const openClients = () => { enableClients(); menu("Ir", "Projetos"); const tab = radio("Clientes") || button(win(), "Clientes"); if (!tab) throw new Error("no Clientes tab in Projetos"); press(tab); delay(1.0); };
  const section = label => { const r = radio(label); if (r) { press(r); } else { pick("Seção", label); } delay(1.0); };

  // "Pular" keeps the complete sidebar, so Projects is in the "Ir" menu.
  step("01 finish onboarding, open Clientes", () => { press(button(sheet(), "Pular")); delay(1.0); openClients(); return "empty=" + has("Nenhum cliente") + " new=" + (byId("client-new-empty") !== undefined); });
  step("02 create a client", () => { press(need("client-new-empty")); delay(0.8); type("Clinica Teste"); enter(); return "title=" + has("Clinica Teste") + " empty gone=" + !has("Nenhum cliente"); });
  step("03 add a contact", () => { press(need("contact-add")); delay(0.9); const s = sheet(); of(s, "AXTextField")[0].focused = true; type("Marta"); press(inSheet("Salvar")); delay(1.0); return "sheet=" + (sheet() !== null) + " listed=" + has("Marta"); });
  step("04 remove the contact and undo", () => { press(button(win(), "Remover Marta")); delay(0.9); const gone = !has("Marta"); menuItem("Editar", "Desfazer").click(); delay(1.0); return "removed=" + gone + " back=" + has("Marta"); });
  step("05 a project from Activities, linked here", () => {
    menu("Ir", "Atividades"); pick("Projeto", "Novo projeto"); type("Site Teste"); enter(); openClients();
    pick("Ligar projeto", "Site Teste"); return "linked=" + has("Site Teste") + " queue=" + texts(win()).filter(t => /operaç|Nada a enviar/.test(t)).join(",");
  });
  // The address and the key live in Settings > Portal; the client only points there.
  step("06 without a portal, the client points to Settings and sends nothing", () => "pointer=" + has("Configurações > Portal") + " send enabled=" + need("portal-deliver").enabled());
  // An activity row is one combined element: its words are its label, its editorial state its value, and the
  // menu's items are its accessibility actions, which is how VoiceOver reaches them.
  const activityRow = title => wait(() => of(win(), "AXButton").find(b => axLabel(b).startsWith(title)));
  const rowAction = (title, action) => { activityRow(title).actions().find(a => a.name().includes(action)).perform(); delay(1.0); };
  step("07 register an activity", () => { section("Atividades"); const f = need("activity-title"); f.focused = true; type("Ajuste do rodape"); const m = need("activity-minutes"); m.focused = true; type("30"); press(need("activity-save")); delay(1.0); const row = activityRow("Ajuste do rodape"); return "listed=" + (row !== undefined) + " private=" + (row !== undefined && val(row) === "Privado") + " field cleared=" + (val(need("activity-title")) === ""); });
  step("08 editorial: draft, then approved", () => { rowAction("Ajuste do rodape", "Marcar como rascunho"); const draft = val(activityRow("Ajuste do rodape")); rowAction("Ajuste do rodape", "Marcar como aprovado"); return "draft=" + draft + " approved=" + val(activityRow("Ajuste do rodape")); });
  step("09 sharing: allow status and activities", () => {
    section("Compartilhamento"); const sw = label => wait(() => all(win()).find(e => role(e) === "AXCheckBox" && name(e).includes(label)));
    for (const label of ["Situação do projeto", "Atividades aprovadas"]) { const s = sw(label); if (s) press(s); delay(0.6); }
    return "publish enabled=" + byPrefix("publish-").enabled();
  });
  step("10 preview as client, with the bytes", () => { press(byPrefix("preview-")); delay(1.2); const s = sheet(); const t = s ? texts(s) : []; if (s) { press(need("preview-bytes")); delay(0.6); } const bytes = s ? texts(s).some(x => x.startsWith("{")) : false; if (s) { press(inSheet("Fechar")); delay(0.8); } return "title=" + t.includes("Como o cliente veria") + " activity=" + t.some(x => x.includes("Ajuste do rodape")) + " bytes=" + bytes + " closed=" + (sheet() === null); });
  step("11 publish queues and says so", () => { press(byPrefix("publish-")); delay(1.0); return "queued=" + has("Na fila para o portal"); });
  step("12 new access, invite, revoke offline", () => {
    section("Acessos"); press(need("access-new")); delay(0.9); const s = sheet(); const f = of(s, "AXTextField"); f[0].focused = true; type("Ana"); f[1].focused = true; type("ana@exemplo.com.br");
    const toggle = all(s).find(e => role(e) === "AXCheckBox"); if (toggle) press(toggle); press(inSheet("Salvar")); delay(1.0);
    press(button(win(), "Convidar")); delay(1.0); const invited = has("Convidado");
    // The row's buttons have no title, so System Events confuses them; the app gives Revogar an identifier.
    press(wait(() => all(win()).find(e => ident(e).startsWith("access-revoke-")))); delay(0.9); const d = sheet(); if (d) { press(inSheet("Revogar")); delay(1.0); }
    return "invited=" + invited + " revoked=" + has("Revogado") + " pending=" + has("Revogação pendente");
  });
  step("13 a report with nothing allowed explains why", () => {
    section("Relatórios"); const f = need("report-title"); f.focused = true; type("Resumo"); press(need("report-draft")); delay(1.0);
    const d = sheet(); const t = d ? texts(d).join(" | ") : "NO ALERT"; if (d) { press(of(d, "AXButton")[0]); delay(0.8); } return t;
  });
  step("14 reconcile with no server says what was queued", () => { section("Visão geral"); press(need("portal-reconcile")); delay(1.0); return texts(win()).filter(t => /reconciliar|de acordo/.test(t)).join(" | "); });
  // A scheduled report.
  step("15 schedule a monthly report for review, then delete it", () => {
    for (let i = 0; i < 2 && sheet(); i++) { se.keyCode(53); delay(0.8); }
    section("Relatórios"); const b = need("report-schedule-new"); if (!b) return "NO BUTTON"; const enabled = b.enabled(); press(b); delay(0.9);
    const s = sheet(); if (!s) return "enabled=" + enabled + " NO SHEET";
    const pop = selects(s); press(pop[0]); delay(0.6); option(pop[0], "Mensal").click(); delay(0.6);
    const delivery = val(need("report-schedule-delivery")); press(inSheet("Salvar")); delay(1.2);
    const listed = has("Mensal · Para revisão"); const del = button(win(), "Apagar"); if (del) { press(del); delay(1.0); }
    return "enabled=" + enabled + " delivery default=" + delivery + " listed=" + listed + " deleted=" + !has("Mensal · Para revisão");
  });
  // Nothing here reaches a server: no portal is configured.
  step("16 a person's policy narrows; tasks are chosen in a sheet", () => {
    for (let i = 0; i < 2 && sheet(); i++) { se.keyCode(53); delay(0.8); }
    section("Compartilhamento"); const audience = need("policy-audience"); if (!audience) return "NO AUDIENCE";
    press(audience); delay(0.6); const item = audience.menus[0].menuItems().find(m => !(m.title() || "").startsWith("Todos")); if (item) item.click(); delay(0.8);
    const own = has("Segue a política de todos") || has("Política própria");
    const choose = byPrefix("choose-tasks-"); if (choose) { press(choose); delay(0.9); }
    const s = sheet(); const toggles = s ? of(s, "AXCheckBox").length : -1; if (s) { se.keyCode(53); delay(0.8); }
    press(audience); delay(0.6); audience.menus[0].menuItems().find(m => (m.title() || "").startsWith("Todos")).click(); delay(0.6);
    return "person=" + !!item + " says=" + own + " sheet toggles=" + toggles;
  });
  step("17 forecast notes open from the policy when notes are allowed", () => {
    const notes = byPrefix("forecast-notes-"); if (!notes) return "notes field off (expected unless allowed)";
    press(notes); delay(0.9); const s = sheet(); const t = s ? texts(s) : []; if (s) { press(inSheet("Cancelar")); delay(0.8); }
    return "title=" + t.includes("Notas de mudança de previsão");
  });
  step("18 access tab: query portal, preview as person, load the log, all without a portal", () => {
    section("Acessos"); press(need("access-refresh")); delay(0.8); const said = has("não está configurado");
    const preview = byPrefix("access-preview-"); if (preview) { press(preview); delay(0.8); }
    press(need("log-load")); delay(0.8);
    return "notice=" + said + " preview button=" + !!preview + " person filter=" + !!need("log-person") + " project filter=" + !!need("log-project");
  });
  step("19 logo row offers an image and nothing is chosen", () => {
    section("Visão geral"); const choose = need("logo-choose"); return "choose=" + !!choose + " remove=" + !!byPrefix("logo-remove");
  });
  step("20 a report can ask the assistant for wording; with AI off it says so", () => {
    section("Relatórios"); const menu = button(win(), "Ações"); if (!menu) return "no report";
    press(menu); delay(0.6); const item = menu.menus[0].menuItems().find(m => m.title() === "Pedir redação ao assistente");
    if (!item) { se.keyCode(53); return "NO ITEM"; } const enabled = item.enabled(); item.click(); delay(1.2);
    return "enabled=" + enabled + " says=" + (has("Ligue a IA") || has("rascunho"));
  });
  // Not run on the real app yet.
  step("21 Registrar atividade from the toolbar, with author and evidence", () => {
    menu("Ir", "Início");
    const tool = all(win()).find(e => role(e) === "AXButton" && desc(e) === "Registrar atividade");
    if (!tool) return "NO TOOLBAR BUTTON";
    press(tool); delay(1.0); const s = sheet(); if (!s) return "NO SHEET";
    const field = id => all(s).find(e => ident(e) === id);
    const put = (id, text) => { const f = field(id); f.focused = true; delay(0.3); type(text); };
    put("log-title", "Treinamento da recepcao"); put("log-author", "Bia"); put("log-evidence", "ata.pdf");
    const fromCalendar = field("log-from-calendar") !== undefined;
    const save = field("log-save"); const enabled = save.enabled();
    if (!enabled) { se.keyCode(53); delay(0.8); return "save disabled (no project or client chosen) calendar=" + fromCalendar; }
    press(save); delay(1.2);
    return "closed=" + (sheet() === null) + " calendar picker=" + fromCalendar;
  });
  // Needs a commitment on this week's calendar; nothing is written to
  // the macOS calendar, and the sheet is cancelled, so no activity is saved.
  step("22 a commitment's detail lists its logged work and opens Registrar atividade filled from it", () => {
    menu("Ir", "Cronograma"); press(radio("Calendário")); delay(1.0); press(radio("Semana")); delay(1.0);
    const block = byPrefix("block-"); if (!block) return "NO COMMITMENT this week";
    press(block); delay(1.2); const detail = sheet(); if (!detail) return "NO DETAIL";
    const listed = texts(detail).some(t => t === "Atividades registradas");
    const open = all(detail).find(e => ident(e) === "block-log-activity"); if (!open) { se.keyCode(53); return "NO BUTTON listed=" + listed; }
    press(open); delay(1.2);
    const form = detail.sheets().length ? detail.sheets[0] : null; if (!form) { se.keyCode(53); return "NO FORM"; }
    const value = id => { const f = all(form).find(e => ident(e) === id); return f ? val(f) : "-"; };
    const filled = "title=" + value("log-title") + " minutes=" + value("log-minutes") + " state=" + value("log-state");
    se.keyCode(53); delay(0.8); se.keyCode(53); delay(0.8);
    return "section=" + listed + " " + filled + " closed=" + (sheet() === null);
  });
  return log.join("\n");
}
