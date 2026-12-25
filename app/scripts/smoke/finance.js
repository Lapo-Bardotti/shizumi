// Click-through of Finance through the macOS accessibility API.
// Run it with `make smoke`, which starts the app on an empty "smoke" data profile first.
// It expects the first launch (onboarding sheet on screen) and types into the app, so
// leave the keyboard alone while it runs. Each line of output is one check; ERROR is a failure.
//
// Not covered: Quick Look of a receipt, dropping a file from the
// Finder, and the module-off state (it is switched in the Settings window).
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

  // An amount is read from the accessibility value of the element that shows it.
  const value = id => val(need(id));
  // A row's words are often in its value (a list row), not in a static text.
  const shows = text => has(text) || all(win()).some(e => val(e).includes(text));
  const popup = (root, index, item) => { const p = selects(root)[index]; press(p); delay(0.6); option(p, item).click(); delay(0.6); };
  const fill = (root, index, text) => { const f = of(root, "AXTextField")[index]; f.focused = true; delay(0.3); se.keystroke("a", { using: "command down" }); delay(0.2); type(text); };
  const save = () => { press(last(sheet())); delay(1.2); return sheet() === null; };
  const toggle = label => wait(() => all(win()).find(e => ["AXCheckBox", "AXButton"].includes(role(e)) && desc(e) === label));

  step("01 finish onboarding, show Financeiro in the sidebar", () => { press(last(sheet())); delay(1.0); menu("Ir", "Personalizar"); const s = sheet(); const boxes = of(s, "AXCheckBox"); press(boxes[boxes.length - 1]); delay(0.6); press(last(s)); delay(1.0); menu("Ir", "Financeiro"); return "title=" + win().title() + " empty=" + has("Nada registrado ainda"); });
  step("02 register an income with a new source", () => { press(need("empty-income")); delay(0.9); const s = sheet(); fill(s, 0, "Oficina Vertice"); fill(s, 1, "Consultoria"); fill(s, 2, "1200"); const closed = save(); return "closed=" + closed + " received=" + value("indicator-received"); });
  step("03 the definition of an indicator opens", () => { press(need("definition-received")); delay(0.8); const shown = has("Dinheiro que entrou no período"); se.keyCode(53); delay(0.6); return "shown=" + shown; });
  step("04 undo and redo the income", () => { menuItem("Editar", "Desfazer").click(); delay(1.0); const undone = has("Nada registrado ainda"); menuItem("Editar", "Refazer").click(); delay(1.0); return "undone=" + undone + " redone=" + (byId("indicator-received") !== undefined); });
  step("05 contract in two equal parts, with the schedule shown first", () => { pick("Novo lançamento", "Novo contrato"); const s = sheet(); popup(s, 0, "Nova fonte"); fill(s, 0, "Atelier Prisma"); fill(s, 1, "Identidade visual"); fill(s, 2, "9000"); popup(s, 2, "Parcelas iguais"); const preview = texts(s).filter(t => t.startsWith("Parcela")).length; const closed = save(); return "preview lines=" + preview + " closed=" + closed + " receivable=" + value("indicator-receivable"); });
  step("06 Receitas lists the charges, grouped", () => { press(radio("Receitas")); delay(1.0); return "first=" + value("charge-Parcela 1 de 2") + " | actions=" + actions("charge-Parcela 1 de 2").filter(a => !a.startsWith("AX")).join(" | "); });
  step("07 partial payment leaves the rest open", () => { act("charge-Parcela 1 de 2", "Registrar pagamento"); const s = sheet(); fill(s, 0, "1500"); const closed = save(); return "closed=" + closed + " row=" + value("charge-Parcela 1 de 2"); });
  step("08 the detail opens in the right panel and registers the rest with credit", () => { act("charge-Parcela 1 de 2", "Abrir detalhes"); delay(1.0); press(need("register-payment")); delay(0.9); const s = sheet(); fill(s, 0, "3500"); const asks = has("O valor passa do saldo"); const boxes = of(s, "AXCheckBox"); if (boxes.length) { press(boxes[boxes.length - 1]); delay(0.4); } const closed = save(); return "asks about the excess=" + asks + " closed=" + closed + " row=" + value("charge-Parcela 1 de 2"); });
  // The second part falls due next month, outside the default "Este mês"; the period goes back afterwards.
  step("09 the credit settles part of the next charge", () => { popup(win(), 0, "Todo o período"); act("charge-Parcela 2 de 2", "Abrir detalhes"); delay(1.0); const b = button(win(), "de crédito não alocado"); const offered = b !== undefined; if (b) { press(b); delay(1.0); } const row = value("charge-Parcela 2 de 2"); popup(win(), 0, "Este mês"); return "offered=" + offered + " row=" + row; });
  step("10 close the detail", () => { press(need("close-charge")); delay(0.9); return "closed=" + (byId("close-charge") === undefined); });
  step("11 a status filter and the way back", () => { pick("Estado", "A vencer"); const filtered = byId("charge-Parcela 1 de 2") === undefined; press(need("income-clear-filters")); delay(1.0); return "filtered=" + filtered + " restored=" + (need("charge-Parcela 1 de 2") !== undefined); });
  step("12 a search with no match offers the whole period", () => { const f = of(win(), "AXTextField").find(e => desc(e) === "Buscar em receitas") || of(win(), "AXTextField")[0]; f.focused = true; delay(0.3); type("zzz"); delay(1.0); const empty = has("Nenhuma cobrança com esses filtros"); press(need("income-all-period")); delay(0.6); se.keystroke("a", { using: "command down" }); se.keyCode(51); delay(1.0); return "empty=" + empty + " restored=" + (need("charge-Parcela 1 de 2") !== undefined); });
  step("13 a monthly fee generates its charges", () => { pick("Novo lançamento", "Nova mensalidade"); const s = sheet(); popup(s, 0, "Nova fonte"); fill(s, 0, "Estudio Norte"); fill(s, 1, "Manutencao"); fill(s, 2, "1500"); const closed = save(); press(radio("Recorrências")); delay(1.0); return "closed=" + closed + " card=" + (need("recurrence-Manutencao") !== undefined) + " active=" + has("Ativa"); });
  step("14 raise the price with a preview", () => { pick("Ações para Manutencao", "Reajustar"); const s = sheet(); const preview = texts(s).some(t => t.includes("vence")); fill(s, 0, "1800"); const closed = save(); return "lists affected charges=" + preview + " closed=" + closed + " new value=" + shows("R$ 1.800,00"); });
  step("15 pause and resume", () => { pick("Ações para Manutencao", "Pausar"); const closed = save(); const paused = has("Pausada"); pick("Ações para Manutencao", "Retomar hoje"); return "closed=" + closed + " paused=" + paused + " active again=" + has("Ativa"); });
  step("16 net worth: an item and a position", () => { press(radio("Patrimônio")); delay(1.0); press(need("empty-net-worth-item")); delay(0.9); fill(sheet(), 0, "Conta corrente"); const added = save(); press(need("update-net-worth")); delay(0.9); fill(sheet(), 0, "5000"); const saved = save(); return "item=" + added + " position=" + saved + " net=" + val(need("net-worth-value")); });
  step("17 undo the position", () => { menuItem("Editar", "Desfazer").click(); delay(1.0); return "no position=" + has("Nenhuma posição informada ainda"); });
  step("18 privacy mode hides every amount", () => { press(radio("Visão geral")); delay(1.0); press(toggle("Ocultar valores")); delay(1.0); const hidden = value("indicator-received"); press(toggle("Ocultar valores")); delay(1.0); return "hidden=" + hidden + " | shown again=" + value("indicator-received"); });
  step("19 an indicator opens its records", () => { press(need("indicator-receivable")); delay(1.0); const there = byId("charge-Parcela 2 de 2") !== undefined; press(radio("Visão geral")); delay(0.8); return "on Receitas=" + there; });
  step("20 customise: one more indicator, then back to the default", () => { pick("Opções do Financeiro", "Personalizar"); let s = sheet(); press(of(s, "AXCheckBox")[13]); delay(0.6); press(last(s)); delay(1.0); const added = byId("indicator-contracted") !== undefined; pick("Opções do Financeiro", "Personalizar"); press(need("restore-dashboard")); delay(0.6); press(last(sheet())); delay(1.0); return "added=" + added + " restored=" + (byId("indicator-contracted") === undefined); });
  step("21 reminders show a count and no amount", () => { pick("Opções do Financeiro", "Personalizar"); press(need("reminders-toggle")); delay(0.6); press(last(sheet())); delay(1.0); const reminder = texts(win()).find(t => t.includes("previsto")) || ""; return "reminder=" + reminder + " | has amount=" + reminder.includes("R$"); });
  step("22 the table behind the chart", () => { const d = wait(() => all(win()).find(e => ident(e).startsWith("chart-table-"))); press(d); delay(0.8); return "rows=" + texts(win()).filter(t => / de 20\d\d$/.test(t)).length; });
  step("23 export asks where to save", () => { pick("Opções do Financeiro", "Exportar CSV: Cobranças"); delay(1.2); const shown = sheet() !== null; if (shown) { se.keyCode(53); delay(1.2); } return "save panel=" + shown + " closed=" + (sheet() === null); });
  // The charge detail: correction, refund, attachment, cancel and reopen, renegotiation.
  // An indicator opened earlier may have left a filter on the list.
  const detail = label => { press(radio("Receitas")); delay(1.0); const clear = byId("income-clear-filters"); if (clear) { press(clear); delay(0.8); } act("charge-" + label, "Abrir detalhes"); delay(1.0); };
  step("25 correct a payment, with a reason", () => { detail("Parcela 1 de 2"); press(need("correct-payment")); delay(0.9); const s = sheet(); const fields = of(s, "AXTextField").length; fill(s, fields - 1, "Valor digitado errado"); const closed = save(); return "fields=" + fields + " closed=" + closed + " row=" + value("charge-Parcela 1 de 2"); });
  step("26 refund part of a payment", () => { press(need("refund-payment")); delay(0.9); const s = sheet(); fill(s, 0, "100"); const closed = save(); return "closed=" + closed + " row=" + value("charge-Parcela 1 de 2"); });
  step("27 attaching a receipt opens the file panel", () => { press(need("attach-receipt")); delay(1.2); const shown = sheet() !== null; if (shown) { se.keyCode(53); delay(1.0); } return "open panel=" + shown + " closed=" + (sheet() === null); });
  step("28 cancel a charge with a reason, then reopen it", () => { detail("Parcela 2 de 2"); press(need("cancel-charge")); delay(0.9); const s = sheet(); fill(s, 0, "Cliente desistiu"); const closed = save(); const canceled = value("charge-Parcela 2 de 2"); press(need("reopen-charge")); delay(1.0); return "closed=" + closed + " canceled=" + canceled + " | reopened=" + value("charge-Parcela 2 de 2"); });
  step("29 renegotiation keeps what was paid", () => { press(need("renegotiate")); delay(1.0); const s = sheet(); const t = s ? texts(s).filter(Boolean).slice(0, 4).join(" | ") : "NO SHEET"; if (s) { se.keyCode(53); delay(0.9); } press(need("close-charge")); delay(0.8); return t + " closed=" + (sheet() === null); });
  step("30 group the list by source and by month", () => { press(radio("Receitas")); delay(1.0); const index = selects(win()).findIndex(p => val(p).startsWith("Por ")); popup(win(), index, "Por fonte"); delay(0.9); const bySource = has("Estudio Norte") || has("Estúdio Norte"); popup(win(), index, "Por mês"); delay(0.9); return "by source shows the source=" + bySource; });
  step("31 end a recurrence", () => { press(radio("Recorrências")); delay(1.0); pick("Ações para Manutencao", "Encerrar"); const closed = save(); return "closed=" + closed + " ended=" + shows("Encerrada"); });
  step("32 keyboard: Escape closes a form without saving", () => { pick("Novo lançamento", "Adicionar cobrança"); const open = sheet() !== null; se.keyCode(53); delay(0.9); return "opened=" + open + " closed=" + (sheet() === null); });
  // Movements, statement import, scenario, exchange rates, the Home summary and the
  // client filter. A sheet left open by a failed step is closed first.
  const check = (label, fn) => step(label, () => { for (let i = 0; i < 2 && sheet(); i++) { se.keyCode(53); delay(0.8); } return fn(); });
  const typeInto = (id, text) => { const f = need(id); f.focused = true; delay(0.3); se.keystroke("a", { using: "command down" }); type(text); };
  check("33 Movimentos: an expense is listed apart from income", () => {
    press(radio("Movimentos")); delay(1.0); const empty = has("Nenhum movimento"); press(need("new-movement")); delay(0.9);
    typeInto("movement-label", "Aluguel do escritorio"); typeInto("movement-amount", "800"); const closed = save();
    const listed = has("Aluguel do escritorio"); press(radio("Visão geral")); delay(1.0);
    return "empty first=" + empty + " closed=" + closed + " listed=" + listed + " received unchanged=" + value("indicator-received");
  });
  check("34 statement import asks for a file and cancels", () => {
    press(radio("Movimentos")); delay(1.0); press(need("import-statement")); delay(1.2); const shown = sheet() !== null;
    if (shown) { se.keyCode(53); delay(1.0); } return "open panel=" + shown + " closed=" + (sheet() === null);
  });
  check("35 scenario: next three months, nothing saved", () => {
    pick("Opções do Financeiro", "Simular cenário"); const s = sheet(); if (!s) return "NO SHEET";
    const shown = texts(s).includes("Próximos três meses"); fill(s, 0, "500"); delay(0.8); const changed = texts(s).filter(t => t.startsWith("R$")).length;
    press(button(s, "Fechar")); delay(0.9); return "three months=" + shown + " amounts=" + changed + " closed=" + (sheet() === null);
  });
  check("36 exchange rates: nothing to convert says so", () => {
    pick("Opções do Financeiro", "Câmbio"); const s = sheet(); if (!s) return "NO SHEET";
    const none = texts(s).some(t => t.startsWith("Todos os valores em outra moeda")); press(button(s, "Fechar")); delay(0.9);
    return "nothing to convert=" + none + " closed=" + (sheet() === null);
  });
  check("37 the Home finance summary is opt-in and opens the Financeiro", () => {
    menu("Ir", "Início"); const before = byId("home-finance") !== undefined; menu("Ir", "Financeiro");
    pick("Opções do Financeiro", "Personalizar"); press(need("home-summary-toggle")); delay(0.6); press(last(sheet())); delay(1.0);
    menu("Ir", "Início"); const after = need("home-finance") !== undefined; const t = after ? val(need("home-finance")) || texts(win()).filter(x => x.includes("recebimentos")).join(",") : "";
    if (after) { press(need("home-open-finance")); delay(1.0); }
    return "hidden by default=" + !before + " shown when on=" + after + " | " + t + " | opened=" + win().title();
  });
  check("38 the Cliente filter appears only when a client exists", () => {
    press(radio("Receitas")); delay(1.0); return "filter without clients=" + (byId("income-client-filter") !== undefined) + " (expected false; the clients script covers it with a client)";
  });
  // The charts in the overview, grouping and per-section colour and font.
  const tables = () => all(win()).filter(e => ident(e).startsWith("chart-table-")).map(e => ident(e).slice(12));
  check("39 customise: the four new charts turn on and each has its table", () => {
    press(radio("Visão geral")); delay(1.0); const before = tables().length; pick("Opções do Financeiro", "Personalizar");
    for (const id of ["sourceTrend", "recurring", "expected", "composition"]) { press(need("section-" + id)); delay(0.4); }
    press(last(sheet())); delay(1.2); const after = tables();
    return "tables before=" + before + " after=" + after.length + " | " + after.join(" | ");
  });
  check("40 grouping by week and by year changes the trend's periods", () => {
    pick("Opções do Financeiro", "Personalizar"); let s = sheet(); const index = selects(s).findIndex(p => /^(Mensal|Semanal|Anual)$/.test(val(p)));
    popup(s, index, "Semanal"); press(last(s)); delay(1.2); const weeks = texts(win()).some(t => t.startsWith("semana de")) || texts(win()).some(t => t.includes("semanas"));
    pick("Opções do Financeiro", "Personalizar"); s = sheet(); popup(s, index, "Anual"); press(last(s)); delay(1.2); const years = texts(win()).some(t => /^Recebido em \d+ anos?:/.test(t));
    pick("Opções do Financeiro", "Personalizar"); s = sheet(); popup(s, index, "Mensal"); press(last(s)); delay(1.0);
    return "weekly=" + weeks + " yearly=" + years;
  });
  check("41 a section takes its own colour and font", () => {
    pick("Opções do Financeiro", "Personalizar"); const m = need("section-style-trend"); press(m); delay(0.6);
    const items = m.menus.length ? m.menus[0].menuItems().map(i => i.title()).filter(Boolean) : []; se.keyCode(53); delay(0.5);
    press(last(sheet())); delay(0.9); return "menu=" + items.join(",");
  });
  check("42 a source in the stacked chart's legend opens its receipts", () => {
    const b = all(win()).find(e => ident(e).startsWith("source-trend-")); if (!b) return "NO LEGEND";
    const name = ident(b).slice(13); press(b); delay(1.2);
    const on = radio("Receitas").value() == 1; press(radio("Visão geral")); delay(0.9); return "source=" + name + " on Receitas=" + on;
  });
  check("43 privacy mode hides the new charts' amounts too", () => {
    press(toggle("Ocultar valores")); delay(1.0); const leaked = texts(win()).filter(t => t.includes("R$")).length;
    press(toggle("Ocultar valores")); delay(0.8); pick("Opções do Financeiro", "Personalizar"); press(need("restore-dashboard")); delay(0.6); press(last(sheet())); delay(1.0);
    return "amounts visible while hidden=" + leaked + " restored=" + (tables().length <= 1);
  });
  return log.join("\n");
}
