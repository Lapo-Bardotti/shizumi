// Click-through of the Schedule through the macOS accessibility API.
// Run it with `make smoke`, which starts the app on an empty "smoke" data profile first.
// It expects the first launch (onboarding sheet on screen) and types into the app, so
// leave the keyboard alone while it runs. Each line of output is one check; ERROR is a failure.
//
// Dragging a bar is done with real mouse events at the end. Resizing by its edge and dropping from the
// drawer with the mouse are not covered; their menu and accessibility-action alternatives are.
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

  step("01 finish onboarding, open Cronograma", () => { press(last(sheet())); delay(1.0); menu("Ir", "Cronograma"); return "title=" + win().title() + " empty=" + has("Nada com data neste recorte") + " no capacity=" + has("Disponibilidade não informada"); });
  step("02 availability: four hours on five days", () => { pick("Planejar", "Capacidade"); const s = sheet(); const inc = of(s, "AXIncrementor"); for (const i of [1, 2, 3, 4, 5]) for (let n = 0; n < 8; n++) inc[i].actions.byName("AXIncrement").perform(); delay(0.5); const total = texts(s).filter(t => t.includes("por semana")).join(""); press(last(s)); delay(1.0); return "steppers=" + inc.length + " " + total + " sheet=" + (sheet() !== null) + " notice gone=" + !has("Disponibilidade não informada"); });
  step("03 two tasks from Activities", () => { menu("Ir", "Atividades"); for (const t of ["Primeira", "Segunda"]) { press(button(win(), "Nova tarefa")); delay(0.9); type(t); enter(); } const listed = has("Primeira") && has("Segunda"); menu("Ir", "Cronograma"); return "listed=" + listed + " title=" + win().title(); });
  step("04 the drawer lists undated tasks", () => { if (!byId("unscheduled-1")) { press(need("unscheduled-toggle")); delay(1.0); } return "rows=" + [1, 2].filter(n => byId("unscheduled-" + n)).join(",") + " actions=" + actions("unscheduled-1").filter(a => !a.startsWith("AX")).join(" | "); });
  step("05 schedule for today from the drawer", () => { act("unscheduled-1", "Agendar para hoje"); return "left drawer=" + (byId("unscheduled-1") === undefined) + " on timeline=" + (need("timeline-row-1") !== undefined); });
  step("06 extend by a day (alternative to resizing)", () => { act("timeline-row-1", "Estender 1 dia"); return "can shorten=" + actions("timeline-row-1").some(a => a.includes("Encurtar")); });
  step("07 undo", () => { const m = menuItem("Editar", "Desfazer"); const t = m.title(); m.click(); delay(1.0); return t + " -> can shorten=" + actions("timeline-row-1").some(a => a.includes("Encurtar")); });
  step("08 dates form opens and cancels", () => { act("timeline-row-1", "Editar datas"); const s = sheet(); const t = s ? texts(s).slice(0, 2).join(" | ") : "NO SHEET"; if (s) { se.keyCode(53); delay(0.8); } return t + " closed=" + (sheet() === null); });
  step("09 calendar, week", () => { press(radio("Calendário")); delay(1.2); return "all-day row=" + has("Dia inteiro") + " planned entry=" + anyId("plan-") + " radios=" + of(win(), "AXRadioButton").map(b => title(b) || desc(b)).join(","); });
  step("10 calendar, month", () => { press(radio("Mês")); delay(1.0); return "all-day row=" + has("Dia inteiro") + " planned entry=" + anyId("plan-"); });
  step("11 new commitment", () => { pick("Novo item do cronograma", "Compromisso"); const s = sheet(); of(s, "AXTextField")[0].focused = true; delay(0.3); type("Reuniao"); press(last(s)); delay(1.2); return "sheet=" + (sheet() !== null) + " on calendar=" + anyId("block-"); });
  step("12 new milestone", () => { pick("Novo item do cronograma", "Marco"); const s = sheet(); of(s, "AXTextField")[0].focused = true; delay(0.3); type("Entrega"); press(last(s)); delay(1.2); return "sheet=" + (sheet() !== null) + " on calendar=" + anyId("milestone-"); });
  step("13 timeline shows the milestone and the task", () => { press(radio("Timeline")); delay(1.2); return "milestone=" + (byId("timeline-milestone") !== undefined) + " row=" + (byId("timeline-row-1") !== undefined); });
  step("14 replanning preview opens and cancels", () => { pick("Planejar", "Replanejar"); const s = sheet(); const t = s ? texts(s).filter(Boolean).slice(0, 3).join(" | ") : "NO SHEET"; if (s) { se.keyCode(53); delay(0.8); } return t + " closed=" + (sheet() === null); });
  step("15 baseline", () => { pick("Planejar", "Guardar o plano"); const b = menuButton("Planejar"); press(b); delay(0.7); const items = b.menus[0].menuItems().map(m => m.title() || "-"); se.keyCode(53); delay(0.6); return "remove offered=" + items.some(t => t.startsWith("Remover baseline")); });
  step("16 export asks where to save", () => { pick("Planejar", "Exportar"); delay(1.2); const shown = sheet() !== null; if (shown) { se.keyCode(53); delay(1.2); } return "save panel=" + shown + " closed=" + (sheet() === null); });
  step("17 a row opens the shared inspector", () => { press(need("timeline-row-1")); delay(1.2); return "inspector=" + inspecting("Primeira"); });
  step("18 take the task off the schedule and undo", () => { act("timeline-row-1", "Tirar do cronograma"); const off = (need("unscheduled-1") !== undefined) && (byId("timeline-row-1") === undefined); menuItem("Editar", "Desfazer").click(); delay(1.0); return "back in drawer=" + off + " undone=" + (need("timeline-row-1") !== undefined); });

  // The period in words is the value of the header next to the navigation buttons.
  const period = () => val(need("period-title"));
  step("19 previous, next and today", () => { const start = period(); press(need("period-next")); delay(0.8); const next = period(); press(need("period-previous")); delay(0.6); press(need("period-previous")); delay(0.8); const previous = period(); press(need("period-today")); delay(0.8); return start + " | next=" + next + " | previous=" + previous + " | back=" + (period() === start); });
  step("20 timeline scales", () => { const seen = []; for (const scale of ["2 semanas", "6 meses", "8 semanas"]) { press(radio(scale)); delay(0.9); seen.push(period()); } return seen.join(" | "); });
  step("21 layers hide and show milestones", () => { pick("Camadas", "Marcos"); const hidden = byId("timeline-milestone") === undefined; pick("Camadas", "Marcos"); return "hidden=" + hidden + " shown again=" + (need("timeline-milestone") !== undefined); });
  step("22 a status filter and the way back", () => { pick("Status", "Concluídas"); const filtered = byId("timeline-row-1") === undefined; press(need("schedule-clear-filters")); delay(1.0); return "filtered out=" + filtered + " restored=" + (need("timeline-row-1") !== undefined); });
  step("23 save the current view", () => { pick("Visualizações", "Salvar visualização atual"); delay(0.6); type("Vista"); enter(); const b = menuButton("Visualizações"); press(b); delay(0.7); const items = b.menus[0].menuItems().map(m => m.title() || "-"); se.keyCode(53); delay(0.6); return "listed=" + items.includes("Vista") + " delete offered=" + items.some(t => t.startsWith("Excluir visualização")); });
  step("24 group collapses and expands", () => { const group = all(win()).find(e => ident(e).startsWith("timeline-group-")); press(group); delay(0.9); const collapsed = byId("timeline-row-1") === undefined; press(all(win()).find(e => ident(e).startsWith("timeline-group-"))); delay(0.9); return "collapsed=" + collapsed + " expanded=" + (need("timeline-row-1") !== undefined); });
  step("25 capacity simulation does not save", () => { pick("Planejar", "Capacidade"); let s = sheet(); of(s, "AXIncrementor")[1].actions.byName("AXDecrement").perform(); delay(0.4); const simulated = texts(s).filter(t => t.includes("por semana")).join(""); press(last(s, 1)); delay(1.0); const notice = has("Simulação de capacidade"); press(need("notice-action")); delay(0.8); const ended = !has("Simulação de capacidade"); pick("Planejar", "Capacidade"); s = sheet(); const stored = texts(s).filter(t => t.includes("por semana")).join(""); se.keyCode(53); delay(0.8); return "simulated=" + simulated.slice(0, 22) + " notice=" + notice + " ended=" + ended + " stored=" + stored.slice(0, 22); });
  step("26 edit and delete the commitment, then undo", () => { press(radio("Calendário")); delay(1.0); press(radio("Semana")); delay(1.0); const block = () => all(win()).find(e => ident(e).startsWith("block-")); press(block()); delay(1.0); const s = sheet(); const titleField = val(of(s, "AXTextField")[0]); press(last(s, 2)); delay(1.2); const gone = block() === undefined; menuItem("Editar", "Desfazer").click(); delay(1.0); const back = wait(block) !== undefined; press(radio("Timeline")); delay(1.0); return "title=" + titleField + " deleted=" + gone + " undone=" + back; });

  // A real drag: the bar is not an accessibility element, so its place is computed from the row,
  // the window and today's weekday in the two-week scale.
  step("27 the inspector closes", () => { press(need("close-inspector")); delay(1.0); return "closed=" + !inspecting("Primeira"); });
  step("28 drag a bar two days with the mouse", () => {
    ObjC.import("CoreGraphics");
    press(radio("2 semanas")); delay(0.9);
    if (byId("unscheduled-1") || byId("unscheduled-2")) { press(need("unscheduled-toggle")); delay(1.0); }
    act("timeline-row-1", "Estender 1 dia");
    const before = val(need("timeline-row-1"));
    const row = need("timeline-row-1"); const p = row.position(), size = row.size(); const w = win().position(), ws = win().size();
    const chartLeft = p[0] + size[0]; const dayWidth = (w[0] + ws[0] - chartLeft) / 14;
    // The bar is 15 pt tall, 4 pt below the top of a 36 pt row; it covers today and tomorrow.
    const from = $.CGPointMake(chartLeft + (new Date().getDay() + 1.0) * dayWidth, p[1] + size[1] / 2 - 6.5);
    const post = (type, x) => { $.CGEventPost($.kCGHIDEventTap, $.CGEventCreateMouseEvent(null, type, $.CGPointMake(x, from.y), $.kCGMouseButtonLeft)); delay(0.08); };
    post($.kCGEventMouseMoved, from.x); post($.kCGEventLeftMouseDown, from.x);
    for (let i = 1; i <= 10; i++) post($.kCGEventLeftMouseDragged, from.x + (2 * dayWidth * i) / 10);
    const preview = has("Prévia:"); post($.kCGEventLeftMouseUp, from.x + 2 * dayWidth); delay(1.2);
    const dialog = sheet() !== null; if (dialog) { press(of(sheet(), "AXButton")[0]); delay(1.0); }
    return "before=" + before + " | after=" + val(need("timeline-row-1")) + " | preview while dragging=" + preview + " confirmation=" + dialog;
  });
  step("29 keyboard: Tab reaches a row, arrows move and extend it", () => {
    const read = () => val(need("timeline-row-1")); const start = read(); let tabs = 0, moved = start;
    while (tabs < 8 && moved === start) { se.keyCode(48); tabs++; delay(0.3); se.keyCode(124); delay(0.9); moved = read(); }
    se.keyCode(124, { using: "shift down" }); delay(0.9); const extended = read();
    se.keyCode(36); delay(1.2); const opened = inspecting("Primeira");
    return "tabs=" + tabs + " start=" + start + " | right=" + moved + " | shift+right=" + extended + " | return opens=" + opened;
  });
  // Forecast, critical path and weekly review, from the Planejar menu.
  const closeSheet = () => { for (let i = 0; i < 2 && sheet(); i++) { se.keyCode(53); delay(0.8); } };
  step("30 forecast sheet: finish, deadlines, critical path, baseline and estimates", () => {
    closeSheet(); pick("Planejar", "Previsão e caminho crítico"); const s = sheet(); if (!s) return "NO SHEET";
    const t = texts(s); const sections = ["Término de todo o trabalho em vista", "Tarefas com prazo", "Caminho crítico", "Comparado à baseline", "Estimativas comparadas ao realizado"].filter(x => t.includes(x)).length;
    const noHistory = t.some(x => x.startsWith("Ainda não há tarefa concluída")); press(button(s, "Fechar")); delay(0.9);
    return "sections=" + sections + " of 5, says there is no history=" + noHistory + " closed=" + (sheet() === null);
  });
  step("31 the timeline legend names the critical path only with dependencies shown", () => {
    press(radio("Timeline")); delay(1.0); const legend = wait(() => all(win()).find(e => desc(e) === "Legenda da timeline"));
    return "legend=" + (legend !== undefined) + " critical path entry=" + (legend ? legend.entireContents().map(val).includes("Caminho crítico") : false);
  });
  step("32 weekly review opens, lists its sections and cancels without saving", () => {
    closeSheet(); pick("Planejar", "Revisão semanal"); const s = sheet(); if (!s) return "NO SHEET";
    const t = texts(s); const sections = ["O que entreguei", "O que mudou", "Bloqueios", "Previsto e realizado", "Uma melhoria para a próxima semana"].filter(x => t.includes(x)).length;
    press(button(s, "Cancelar")); delay(0.9); return "sections=" + sections + " of 5 closed=" + (sheet() === null);
  });
  step("33 weekly review saves one improvement", () => {
    closeSheet(); pick("Planejar", "Revisão semanal"); const s = sheet(); if (!s) return "NO SHEET";
    const f = of(s, "AXTextField").concat(of(s, "AXTextArea")).pop(); f.focused = true; delay(0.3); type("Limitar a dois itens em andamento");
    press(button(s, "Salvar revisão")); delay(1.2); const saved = sheet() === null;
    pick("Planejar", "Revisão semanal"); const again = sheet(); const remembered = again ? texts(again).includes("Melhoria da revisão anterior") : false; closeSheet();
    return "saved=" + saved + " next review asks about it=" + remembered;
  });
  step("34 zoom goes between the scales and a scale brings its own period back", () => {
    closeSheet(); press(radio("Timeline")); delay(0.9); press(radio("8 semanas")); delay(0.9); const start = period();
    press(need("zoom-in")); delay(0.9); const zoomed = period(); press(need("zoom-out")); delay(0.9);
    press(radio("8 semanas")); delay(0.9);
    return start + " | zoomed=" + zoomed + " | back=" + (period() === start);
  });
  step("35 the filters of Activities are on the Cronograma bar too", () => {
    const chips = ["Projeto", "Status", "Prioridade", "Prazo", "Bloqueios"].filter(c => menuButton(c) !== undefined).length;
    pick("Prazo", "Atrasadas"); const filtered = byId("timeline-row-1") === undefined;
    press(need("schedule-clear-filters")); delay(1.0);
    return "chips=" + chips + " of 5 filtered out=" + filtered + " restored=" + (need("timeline-row-1") !== undefined);
  });
  // Real mouse drags on the hour grid of the calendar's week.
  const mouse = (from, to) => {
    ObjC.import("CoreGraphics");
    const post = (type, x, y) => { $.CGEventPost($.kCGHIDEventTap, $.CGEventCreateMouseEvent(null, type, $.CGPointMake(x, y), $.kCGMouseButtonLeft)); delay(0.08); };
    post($.kCGEventMouseMoved, from[0], from[1]); post($.kCGEventLeftMouseDown, from[0], from[1]);
    for (let i = 1; i <= 10; i++) post($.kCGEventLeftMouseDragged, from[0] + (to[0] - from[0]) * i / 10, from[1] + (to[1] - from[1]) * i / 10);
    post($.kCGEventLeftMouseUp, to[0], to[1]); delay(1.2);
  };
  step("36 the hour grid shows the current time on today", () => {
    closeSheet(); press(radio("Calendário")); delay(1.0); press(radio("Semana")); delay(1.0); press(need("period-today")); delay(0.8);
    const line = need("now-line"); return "now line=" + (line !== undefined) + " label=" + (line ? desc(line) : "");
  });
  step("37 selecting a range on the grid opens a new commitment for that time", () => {
    const line = need("now-line"); const p = line.position(), size = line.size();
    // Below the line, so the drag starts on free time of today's column.
    const x = p[0] + size[0] / 2, y = p[1] + 30;
    mouse([x, y], [x, y + 66]); const s = sheet(); const t = s ? texts(s).slice(0, 1).join("") : "NO SHEET";
    closeSheet(); return "sheet=" + t + " closed=" + (sheet() === null);
  });
  step("38 dragging a commitment down an hour moves it and undo puts it back", () => {
    const block = () => all(win()).find(e => ident(e).startsWith("block-")); const b = block(); if (!b) return "NO BLOCK";
    const before = desc(b); const p = b.position(), size = b.size(); const x = p[0] + size[0] / 2, y = p[1] + 8;
    mouse([x, y], [x, y + 44]); const after = desc(block()); if (sheet()) closeSheet();
    menuItem("Editar", "Desfazer").click(); delay(1.0);
    return "before=" + before + " | after=" + after + " | undone=" + (desc(block()) === before);
  });
  // A second window keeps the Home open while this one saves a commitment.
  step("39 a commitment saved in the Cronograma shows on a Home that stays open in another window", () => {
    closeSheet(); se.keystroke("n", { using: ["command down", "shift down"] }); delay(2.0); menu("Ir", "Início"); delay(1.0);
    const home = proc.windows[0]; const line = () => { const l = all(home).find(e => ident(e) === "next-commitment"); return l ? (desc(l) || texts(l).join(" ")) : "none"; };
    const before = line();
    proc.windows[1].actions.byName("AXRaise").perform(); delay(1.0);
    const now = need("now-line"); if (!now) return "NO NOW LINE"; const p = now.position(), size = now.size();
    const x = p[0] + size[0] / 2, y = p[1] + 12; mouse([x, y], [x, y + 22]);
    if (!sheet()) return "NO SHEET";
    const field = of(sheet(), "AXTextField")[0]; field.focused = true; delay(0.3); type("Smoke agora"); se.keyCode(36); delay(1.2);
    const after = line();
    home.actions.byName("AXRaise").perform(); delay(0.6); se.keystroke("w", { using: "command down" }); delay(1.0);
    return "before=" + before + " | after (expect Smoke agora)=" + after;
  });
  return log.join("\n");
}
