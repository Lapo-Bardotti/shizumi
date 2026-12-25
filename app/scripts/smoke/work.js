// Click-through of the Home and of Activities through the macOS accessibility API.
// Run it with `make smoke`, which starts the app on an empty "smoke" data profile first.
// It expects the first launch (onboarding sheet on screen) and types into the app, so
// leave the keyboard alone while it runs. Each line of output is one check; ERROR is a failure.
//
// The inspector is recognised by the field that holds the task title: a form section header and the
// text inside a button are not exposed as static texts.
//
// Step 52 drags with real mouse
// events, so the mouse has to stay still as well.
//
// Not covered: "Abrir link" in the inbox menu (it would open the browser on a real address), file
// capture by drag from Finder and "Abrir arquivo", dragging a row of the workflow editor (its arrow
// buttons are covered), the search field inside the dependency menu, and the notices and error alerts
// that only appear after a failure.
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
  const subrole = el => { try { return el.subrole() || ""; } catch (e) { return ""; } };
  const attr = (el, n) => { try { const v = el.attributes.byName(n).value(); return v === null || v === undefined ? "" : String(v); } catch (e) { return ""; } };
  const isText = el => /AXText(Field|Area)/.test(role(el));
  // Form controls: by identifier when it reached the AppKit control; otherwise a field by its placeholder
  // or current value, a picker by its position among the pop-up buttons and a switch by its subrole.
  // `nth` picks among fields that share a placeholder.
  const field = (id, hint, nth) => wait(() => { const e = id ? byId(id) : undefined; if (e && isText(e)) return e; return hint === undefined ? undefined : all(win()).filter(x => isText(x) && (attr(x, "AXPlaceholderValue") === hint || val(x) === hint))[nth || 0]; });
  const focus = el => { try { el.focused = true; } catch (e) {} delay(0.4); };
  const popup = (id, index) => wait(() => { const e = byId(id); return e || selects(win())[index]; });
  const toggle = id => wait(() => { const e = byId(id); return e && role(e) === "AXCheckBox" ? e : of(win(), "AXCheckBox").find(c => subrole(c) === "AXSwitch"); });
  const fill = (el, text) => { el.focused = true; delay(0.4); se.keystroke("a", { using: "command down" }); delay(0.2); type(text); enter(); };
  const choose = (p, item) => { press(p); delay(0.7); (typeof item === "number" ? options(p)[item] : option(p, item)).click(); delay(0.9); };
  // Titles of the checked items of a menu.
  const marks = label => { const b = menuButton(label); press(b); delay(0.7); const on = b.menus[0].menuItems().filter(m => attr(m, "AXMenuItemMarkChar")).map(m => m.title()); se.keyCode(53); delay(0.6); return on.join(","); };
  // Answers a confirmation dialog with the button at `index` and returns what it said.
  // A dialog's button is chosen by its words when given; the order of the buttons in the tree is not the screen's.
  const confirm = which => { const s = sheet(); if (!s) return "no dialog"; const t = texts(s).join(" | "); const b = of(s, "AXButton"); press(typeof which === "string" ? b.find(x => axLabel(x).startsWith(which)) : b[which || 0]); delay(1.0); return t; };
  const inSheet = id => wait(() => all(sheet()).find(e => ident(e) === id));
  const actionsOf = id => need(id).actions().map(a => a.name().split("\n")[0].replace("Name:", ""));
  // SwiftUI scroll views ignore AXScrollToVisible; a popover anchored below the fold does not open, so the
  // scroll bar is moved until the element is inside the window.
  const reveal = el => {
    const inside = () => { const w = win(), top = w.position()[1], y = el.position()[1]; return y > top + 60 && y < top + w.size()[1] - 30; };
    if (inside()) return el;
    for (const bar of all(win()).filter(e => role(e) === "AXScrollBar" && attr(e, "AXOrientation") === "AXVerticalOrientation")) {
      for (const v of [0.25, 0.5, 0.75, 1]) { try { bar.value = v; } catch (e) { break; } delay(0.3); if (inside()) return el; }
    }
    return el;
  };
  const mode = index => { press(of(win(), "AXRadioButton")[index]); delay(1.2); };
  const table = () => wait(() => all(win()).find(e => /AX(Outline|Table)/.test(role(e)) && desc(e) !== "Barra Lateral"));
  const rowOf = text => table().rows().find(r => r.entireContents().some(e => val(e) === text));
  const rowText = text => { const r = rowOf(text); return r ? r.entireContents().map(val).filter(Boolean).join(",") : "NO ROW"; };
  // The context menu of an element is an AXMenu under the window once AXShowMenu has run.
  // A table row may not offer the action itself; then the table shows the menu of its selection.
  // A list row answers AXShowMenu without showing its menu, so the menu is opened with a real right-click.
  const contextMenu = el => {
    const p = el.position(), s = el.size(), at = $.CGPointMake(p[0] + s[0] / 2, p[1] + s[1] / 2);
    for (const kind of [$.kCGEventMouseMoved, $.kCGEventRightMouseDown, $.kCGEventRightMouseUp]) { $.CGEventPost($.kCGHIDEventTap, $.CGEventCreateMouseEvent(null, kind, at, $.kCGMouseButtonRight)); delay(0.1); }
    delay(0.9); return wait(() => all(win()).find(e => role(e) === "AXMenu"));
  };
  const item = (m, text) => m.menuItems().find(i => (i.title() || "").startsWith(text));
  const closeInspector = () => { const b = byId("close-inspector"); if (b) { press(b); delay(1.0); } };
  const cards = () => { const ids = all(win()).map(ident); return [1, 2, 3, 4].filter(n => ids.includes("card-" + n)).join("") || "none"; };
  const last = (root, back) => { const b = of(root, "AXButton"); return b[b.length - 1 - (back || 0)]; };
  const type = text => { se.keystroke(text); delay(0.5); };
  const enter = () => { se.keyCode(36); delay(1.0); };
  const alive = () => se.processes.whose({ name: "Shizumi" })().length > 0;
  const step = (label, fn) => {
    if (!alive()) { log.push(label + ": ERROR app is not running"); return; }
    try { if (!proc.frontmost()) { proc.frontmost = true; delay(0.6); } log.push(label + ": " + fn()); } catch (e) { log.push(label + ": ERROR " + e.message + " @" + e.line); }
    delay(0.6);
  };

  step("01 finish onboarding", () => { press(last(sheet())); delay(1.0); menu("Ir", "Início"); return "title=" + win().title(); });

  // Home
  step("02 home empty state", () => texts(win()).filter(t => /Nenhuma tarefa aberta|Nada para triar/.test(t)).length + " of 2 empty messages");
  step("03 capture a note", () => { const f = of(win(), "AXTextField")[0]; f.focused = true; delay(0.4); type("Ligar para o contador"); enter(); return "item=" + has("Ligar para o contador") + " empty message gone=" + !has("Nada para triar"); });
  step("04 capture a link", () => { type("https://example.org/artigo"); enter(); return "item=" + has("https://example.org/artigo"); });
  step("05 nothing to save, button disabled", () => "enabled=" + byId("capture-save").enabled());
  step("06 turn the note into a task", () => { pick("Ações para Ligar", "Virar tarefa"); const s = sheet(); const fields = of(s, "AXTextField").map(val).join(","); press(last(s)); delay(1.0); return "title field=" + fields + " sheet=" + (sheet() !== null) + " left inbox=" + !has("Ligar para o contador") + " briefing=" + has("1 tarefa aberta"); });
  step("07 discard the link", () => { pick("Ações para https", "Descartar"); return "empty=" + has("Nada para triar"); });
  step("08 undo the discard", () => { const m = menuItem("Editar", "Desfazer"); const t = m.title(); m.click(); delay(0.9); return t + " -> item=" + has("https://example.org/artigo"); });
  step("09 choose a scenario", () => { pick("Cena ambiente", "Chuva"); return texts(win()).filter(t => t.includes("Cen")).join(" | "); });
  step("10 add the task to today", () => { const before = byId("priority-1") !== undefined; pick("Adicionar prioridade", "#1 Ligar"); return "listed before=" + before + " after=" + (byId("priority-1") !== undefined) + " way back=" + (byId("reset-today") !== undefined); });

  // Activities
  step("11 go to Activities", () => { menu("Ir", "Atividades"); return "title=" + win().title() + " task=" + has("Ligar para o contador"); });
  step("12 new task from the menu", () => { menu("Arquivo", "Nova Tarefa"); type("Segunda tarefa"); press(last(sheet())); delay(1.0); return "sheet=" + (sheet() !== null) + " listed=" + has("Segunda tarefa"); });
  // Criar tarefa turns on a moment after the title arrives; Return before that does nothing.
  step("13 new task from the toolbar", () => { press(button(win(), "Nova tarefa")); delay(0.9); type("Terceira tarefa"); delay(0.6); enter(); return "sheet=" + (sheet() !== null) + " listed=" + has("Terceira tarefa"); });
  step("14 switch to Kanban", () => { const r = of(win(), "AXRadioButton"); const names = r.map(name).join(","); press(r[1]); delay(1.2); return "modes=" + names + " cards=" + [1, 2, 3].filter(n => byId("card-" + n)).join(","); });
  const act = (number, action) => { const a = need("card-" + number).actions().find(x => x.name().includes(action)); a.perform(); delay(1.0); };
  step("15 card accessibility actions", () => need("card-2").actions().map(a => a.name().split("\n")[0].replace("Name:", "")).join(" | "));
  step("16 move two cards to Em andamento", () => { act(2, "Mover para Em andamento"); act(3, "Mover para Em andamento"); return "dialog=" + (sheet() !== null) + " wip=" + has("2 de 2"); });
  step("17 a third card meets the limit and asks", () => { act(1, "Mover para Em andamento"); const s = sheet(); const message = s ? texts(s).join(" | ") : "NO DIALOG"; if (s) { press(of(s, "AXButton")[0]); delay(1.0); } return message + " -> wip=" + has("3 de 2"); });
  step("18 undo the last move", () => { const m = menuItem("Editar", "Desfazer"); const t = m.title(); m.click(); delay(1.0); return t + " -> wip=" + has("2 de 2"); });
  step("19 open a card in the inspector", () => { press(need("card-2")); delay(1.2); return "inspector=" + inspecting("Segunda tarefa"); });
  step("20 assistant takes the panel and gives it back", () => { press(button(win(), "Assistente")); delay(1.2); const a = has("IA desligada"); press(button(win(), "Assistente")); delay(1.2); return "assistant=" + a + " inspector back=" + inspecting("Segunda tarefa"); });
  step("21 search with Cmd+K", () => { se.keystroke("k", { using: "command down" }); delay(0.8); type("Terceira"); delay(1.0); return "match=" + (byId("card-3") !== undefined) + " other hidden=" + (byId("card-2") === undefined); });
  step("22 no match offers the way back", () => { pick("Status", "Canceladas"); const empty = has("Nenhuma tarefa com esses filtros"); press(need("clear-filters")); delay(1.0); return "empty=" + empty + " restored=" + (byId("card-2") !== undefined); });
  step("23 workflow editor opens and cancels", () => { press(need("edit-workflow")); delay(1.0); const s = sheet(); const t = s ? texts(s).slice(0, 2).join(" | ") : "NO SHEET"; if (s) { press(last(s, 1)); delay(0.8); } return t + " closed=" + (sheet() === null); });
  step("24 save the current view", () => { pick("Visualizações", "Salvar visualização atual"); type("Minha"); enter(); return "menu=" + of(win(), "AXMenuButton").map(name).filter(n => n.includes("Minha")).join(","); });

  // Back on the Home, the same records
  step("25 home reflects the board", () => { menu("Ir", "Início"); return texts(win()).filter(t => /tarefas abertas|Já em andamento|Desde/.test(t)).join(" | "); });
  step("26 a priority opens in Activities", () => { press(need("priority-1")); delay(1.2); return "title=" + win().title() + " inspector=" + inspecting("Ligar para o contador"); });
  // A sheet left open by a
  // step that failed is closed before the next one, so one failure does not take the rest with it.
  const check = (label, fn) => step(label, () => { for (let i = 0; i < 2 && sheet(); i++) { se.keyCode(53); delay(0.8); } return fn(); });
  const to = (n, lane) => { const a = need("card-" + n).actions().find(x => x.name().includes("Mover para " + lane)); if (!a) return; a.perform(); delay(1.0); if (sheet()) confirm(0); };

  // Inspector, open on task #1 since step 26
  check("27 inspector: title", () => { fill(field("inspector-title", "Ligar para o contador"), "Ligar para a contadora"); return "renamed=" + inspecting("Ligar para a contadora"); });
  check("28 inspector: priority, kind and evidence", () => { const out = []; for (const [id, index] of [["inspector-priority", 2], ["inspector-kind", 3], ["inspector-evidence", 4]]) { const before = val(popup(id, index)); choose(popup(id, index), 1); out.push(before + " -> " + val(popup(id, index))); } return out.join(" | "); });
  check("29 inspector: status moves the task", () => { const before = val(popup("inspector-status", 0)); choose(popup("inspector-status", 0), 1); const dialog = sheet() ? confirm(0) : "none"; return before + " -> " + val(popup("inspector-status", 0)) + " dialog=" + dialog; });
  check("30 inspector: tags", () => { fill(field("inspector-tags", "Separadas por vírgula"), "fiscal, urgente"); return "tags filter offered=" + (menuButton("Tags") !== undefined); });
  check("31 inspector: deadline and planned days, set and removed", () => {
    press(need("due-set")); delay(0.8); const due = byId("due-remove") !== undefined;
    press(need("planned-start-set")); delay(0.8); press(need("planned-end-set")); delay(0.8); const end = byId("planned-end-remove") !== undefined;
    press(toggle("plan-fixed")); delay(0.8); const fixed = val(toggle("plan-fixed")); press(toggle("plan-fixed")); delay(0.8);
    press(need("planned-start-remove")); delay(0.8); const ids = all(win()).map(ident); const endGone = !ids.includes("planned-end-set") && !ids.includes("planned-end-remove");
    press(need("due-remove")); delay(0.8);
    return "deadline set=" + due + " end set=" + end + " fixed=" + fixed + " end leaves with the start=" + endGone + " deadline removed=" + (byId("due-set") !== undefined);
  });
  check("32 inspector: estimates and blocked reason", () => { const three = [["estimate", "Sem estimativa", 0, "90"], ["estimate-low", "Opcional", 0, "30"], ["estimate-high", "Opcional", 1, "120"]]; for (const [id, hint, nth, minutes] of three) fill(field(id, hint, nth), minutes); fill(field("blocked-reason", "Nada impede"), "Aguardando documento"); return "estimates=" + three.map(([id, hint, nth]) => val(field(id, hint, nth))).join("/") + " blocked=" + val(field("blocked-reason", "Nada impede")); });
  check("33 inspector: description", () => { const d = field("inspector-description", "Contexto, links, decisões"); d.focused = true; delay(0.4); type("Levar os recibos"); field("inspector-title", "Ligar para a contadora").focused = true; delay(0.8); return "typed=" + val(field("inspector-description", "Levar os recibos")); });
  const itemList = (prefix, hint, text) => {
    const add = field(prefix + "-add", hint); add.focused = true; delay(0.4); type(text); enter();
    const added = need(prefix + "-toggle-0") !== undefined; press(need(prefix + "-toggle-0")); delay(0.8); const ticked = val(need(prefix + "-toggle-0"));
    fill(field(null, text), text + " hoje"); const renamed = field(null, text + " hoje") !== undefined;
    press(need(prefix + "-remove-0")); delay(0.8);
    return "added=" + added + " ticked=" + ticked + " renamed=" + renamed + " removed=" + (byId(prefix + "-toggle-0") === undefined);
  };
  check("34 inspector: checklist add, tick, rename, remove", () => itemList("checklist", "Novo item", "Separar recibos"));
  check("35 inspector: acceptance criteria add, tick, rename, remove", () => itemList("criteria", "Novo critério", "Contadora confirma"));
  check("36 inspector: dependency added and removed", () => { press(reveal(need("dependency-add"))); delay(0.8); type("2"); delay(0.6); const listed = byId("dependency-candidate-2") !== undefined; enter(); delay(1.0); const added = need("dependency-remove-2") !== undefined; press(need("dependency-remove-2")); delay(0.8); return "search listed=" + listed + " added=" + added + " removed=" + (byId("dependency-remove-2") === undefined); });
  check("37 inspector: logged time added and removed", () => { const f = reveal(field("time-add", "Ex.: 45")); f.focused = true; delay(0.4); type("45"); enter(); const logged = has("45 min"); press(need("time-remove")); delay(0.8); return "logged=" + logged + " removed=" + !has("45 min"); });
  check("38 inspector closes with Escape and with its button, and kept the description", () => { field("inspector-title", "Ligar para a contadora").focused = true; delay(0.4); se.keyCode(53); delay(1.0); const byEscape = !inspecting("Ligar para a contadora"); press(need("card-1")); delay(1.2); const kept = val(field("inspector-description", "Levar os recibos")); press(need("close-inspector")); delay(1.0); return "escape=" + byEscape + " description after reopening=" + kept + " button=" + !inspecting("Ligar para a contadora"); });

  // Filters, on the board
  check("39 summary indicators filter and release", () => { press(need("summary-done")); delay(1.0); const empty = has("Nenhuma tarefa com esses filtros"); press(need("summary-done")); delay(1.0); press(need("summary-inProgress")); delay(1.0); const only = cards(); press(need("summary-inProgress")); delay(1.0); return "done shows none=" + empty + " in progress shows cards " + only + " released=" + cards(); });
  check("40 new project from the Projeto filter", () => { pick("Projeto", "Novo projeto"); delay(0.6); type("Obra"); enter(); const scoped = has("Contagem de tarefas em Obra"); const empty = has("Nenhuma tarefa com esses filtros"); press(need("clear-filters")); delay(1.0); return "scope caption=" + scoped + " no task in it=" + empty + " cleared=" + cards(); });
  check("41 filters by priority, deadline, blocked and tag", () => {
    const out = []; const clear = () => { press(need("clear-filters")); delay(1.0); };
    pick("Prioridade", "Sem prioridade"); out.push("without priority=" + cards() + " marked=" + marks("Prioridade")); clear();
    pick("Prazo", "Sem data"); out.push("without date=" + cards()); pick("Prazo", "Atrasadas"); out.push("overdue=" + cards()); clear();
    pick("Bloqueios", "Só bloqueadas"); out.push("blocked=" + cards()); pick("Bloqueios", "Só com dependências"); out.push("blocked with dependencies=" + cards()); clear();
    pick("Tags", "urgente"); out.push("tag=" + cards()); clear();
    return out.join(" | ");
  });

  // The list
  check("42 list: ordering by title, both directions", () => { mode(0); const order = () => texts(win()).filter(t => /^(Ligar para a contadora|Segunda tarefa|Terceira tarefa)$/.test(t)).map(t => t[0]).join(""); pick("Ordenar", "Título"); const up = order(); pick("Ordenar", "Decrescente"); const down = order(); const label = of(win(), "AXMenuButton").map(name).find(n => n.includes("Ordenar")); pick("Ordenar", "Ordem do quadro"); pick("Ordenar", "Crescente"); return "ascending=" + up + " descending=" + down + " label=" + label; });
  check("43 list: Return on a selected row opens it; the project picker", () => { focus(table()); rowOf("Segunda tarefa").selected = true; delay(0.5); se.keyCode(36); delay(1.2); const opened = inspecting("Segunda tarefa"); choose(popup("inspector-project", 1), "Obra"); const inProject = val(popup("inspector-project", 1)); choose(popup("inspector-project", 1), "Sem projeto"); const out = val(popup("inspector-project", 1)); closeInspector(); return "opened=" + opened + " project=" + inProject + " then=" + out; });
  check("44 list: context menu opens details and asks before deleting", () => { const m = contextMenu(rowOf("Terceira tarefa")); const names = m.menuItems().map(i => i.title() || "-").join(","); item(m, "Abrir detalhes").click(); delay(1.2); const opened = inspecting("Terceira tarefa"); closeInspector(); item(contextMenu(rowOf("Terceira tarefa")), "Excluir").click(); delay(1.0); const asked = confirm("Cancelar"); return "menu=" + names + " details=" + opened + " asked=" + asked + " kept=" + has("Terceira tarefa"); });
  check("45 list: context menu moves a task and sets a priority", () => { item(contextMenu(rowOf("Terceira tarefa")), "Mover para").menus[0].menuItems().find(i => (i.title() || "") === "Revisão").click(); delay(1.0); const dialog = sheet() ? confirm(0) : "none"; item(contextMenu(rowOf("Terceira tarefa")), "Prioridade").menus[0].menuItems().find(i => (i.title() || "") === "P2").click(); delay(1.0); return "dialog=" + dialog + " row=" + rowText("Terceira tarefa"); });
  check("46 list: two rows selected, Delete asks and can be cancelled; batch menu", () => { const t = table(); focus(t); t.rows[0].selected = true; delay(0.4); se.keyCode(125, { using: "shift down" }); delay(0.6); se.keyCode(51); delay(1.0); const asked = confirm("Cancelar"); const m = contextMenu(t.rows[0]); const names = m ? m.menuItems().map(i => i.title() || "-").join(",") : "NO MENU"; se.keyCode(53); delay(0.6); return "asked=" + asked + " batch menu=" + names + " still listed=" + has("Segunda tarefa"); });
  check("47 list: delete everything, the empty state offers a new task, undo brings all back", () => { focus(table()); se.keystroke("a", { using: "command down" }); delay(0.5); se.keyCode(51); delay(1.0); const asked = confirm(0); const empty = has("Nenhuma tarefa ainda"); press(need("empty-new-task")); delay(1.0); const offered = sheet() !== null; se.keyCode(53); delay(0.8); menuItem("Editar", "Desfazer").click(); delay(1.2); return "asked=" + asked + " empty=" + empty + " new task offered=" + offered + " restored=" + (has("Segunda tarefa") && has("Terceira tarefa")); });
  check("48 Cmd+N and every field of the new task sheet", () => { se.keystroke("n", { using: "command down" }); delay(1.0); const s = sheet(); type("Quarta tarefa"); const count = selects(s).length; choose(selects(s)[0], "Obra"); choose(selects(s)[1], 1); choose(selects(s)[2], "P1"); press(of(s, "AXCheckBox")[0]); delay(0.6); const fields = all(s).filter(isText); if (fields.length > 1) { fields[fields.length - 1].focused = true; delay(0.3); type("Com prazo e projeto"); } press(last(s)); delay(1.2); return "pickers=" + count + " text fields=" + fields.length + " sheet=" + (sheet() !== null) + " row=" + rowText("Quarta tarefa"); });
  check("49 Buscar Tarefas from the Editar menu", () => { menu("Editar", "Buscar Tarefas"); type("Quarta"); delay(1.0); const found = has("Quarta tarefa") && !has("Segunda tarefa"); press(need("clear-filters")); delay(1.0); return "narrowed=" + found + " cleared=" + has("Segunda tarefa"); });
  check("50 saved view: apply, change, update, rename, delete", () => {
    const label = () => of(win(), "AXMenuButton").map(name).find(n => /Minha|Vista|Visualizações/.test(n)) || "";
    if (!label().includes("Minha")) pick("Visualizações", "Minha"); const applied = label();
    press(need("summary-pending")); delay(1.0); const changed = label();
    pick("Minha", "Atualizar"); const updated = label();
    pick("Minha", "Renomear"); delay(0.6); se.keystroke("a", { using: "command down" }); delay(0.2); type("Vista"); enter(); const renamed = label();
    pick("Vista", "Excluir"); const deleted = label(); press(need("clear-filters")); delay(1.0);
    return "applied=" + applied + " | changed=" + changed + " | updated=" + updated + " | renamed=" + renamed + " | deleted=" + deleted;
  });

  // The board
  check("51 board: nudge down and up inside a lane", () => { mode(1); to(1, "Pronto"); to(4, "Pronto"); const y = n => need("card-" + n).position()[1]; const first = () => (y(1) < y(4) ? 1 : 4); const top = first(); act(top, "Mover para baixo"); const down = first() !== top; act(top, "Mover para cima"); return "top card=" + top + " moved down=" + down + " back up=" + (first() === top); });
  check("52 board: drag a card to another lane with the mouse", () => {
    ObjC.import("CoreGraphics");
    to(2, "Em andamento");
    const card = need("card-2"); const p = card.position(), size = card.size(); const lane = need("lane-Pronto"); const lp = lane.position(), ls = lane.size();
    const from = { x: p[0] + size[0] / 2, y: p[1] + size[1] / 2 }; const target = { x: lp[0] + ls[0] / 2, y: lp[1] + ls[1] - 80 };
    const post = (kind, x, y) => { $.CGEventPost($.kCGHIDEventTap, $.CGEventCreateMouseEvent(null, kind, $.CGPointMake(x, y), $.kCGMouseButtonLeft)); delay(0.08); };
    post($.kCGEventMouseMoved, from.x, from.y); post($.kCGEventLeftMouseDown, from.x, from.y); delay(0.3);
    for (let i = 1; i <= 16; i++) post($.kCGEventLeftMouseDragged, from.x + ((target.x - from.x) * i) / 16, from.y + ((target.y - from.y) * i) / 16);
    delay(0.4); post($.kCGEventLeftMouseUp, target.x, target.y); delay(1.2); const dialog = sheet() ? confirm(0) : "none";
    const moved = !actionsOf("card-2").some(a => a.includes("Mover para Pronto"));
    if (!moved) to(2, "Pronto");
    return "dropped in Pronto=" + moved + " dialog=" + dialog + (moved ? "" : " (moved by its accessibility action instead)");
  });
  check("53 workflow editor: rename a column, add one with every option, save", () => {
    press(need("edit-workflow")); delay(1.0); const s = sheet(); const pops = () => selects(s); const boxes = () => of(s, "AXCheckBox");
    // Tab, not Return: Return would press Salvar.
    const nameField = of(s, "AXTextField")[0]; nameField.focused = true; delay(0.4); se.keystroke("a", { using: "command down" }); delay(0.2); type("Entrada"); se.keyCode(48); delay(0.4);
    press(inSheet("column-add")); delay(0.8); choose(pops()[0], "Em andamento"); press(boxes()[0]); delay(0.4); press(boxes()[1]); delay(0.6);
    const stepper = of(s, "AXIncrementor")[0]; if (stepper) { stepper.actions.byName("AXIncrement").perform(); delay(0.4); }
    choose(pops()[1], "Azul"); choose(pops()[2], 1); press(inSheet("column-up")); delay(0.4); press(inSheet("column-down")); delay(0.4);
    const options = pops().map(val).join(",") + " switches=" + boxes().map(val).join("") + " " + (texts(s).find(t => t.startsWith("Limite")) || "no limit text");
    press(last(s)); delay(1.2); const ids = all(win()).map(ident);
    return "options=" + options + " saved=" + (sheet() === null) + " lane renamed=" + ids.includes("lane-Entrada") + " lane added=" + ids.includes("lane-Nova coluna");
  });
  check("54 workflow editor: remove columns, sending the cards of one elsewhere", () => {
    press(need("edit-workflow")); delay(1.0); const s = sheet(); const list = all(s).find(e => /AX(Outline|Table|List)/.test(role(e)));
    const remove = text => { const row = list.rows().find(r => r.entireContents().some(e => val(e) === text)); if (!row) return false; row.selected = true; delay(0.6); press(inSheet("column-remove")); delay(0.6); return true; };
    const removedNew = remove("Nova coluna"); const removedReview = remove("Revisão"); const pops = selects(s); const asksTarget = pops.length === 4; if (asksTarget) choose(pops[3], "Em andamento");
    press(last(s)); delay(1.2); const ids = all(win()).map(ident);
    return "removed=" + removedNew + "," + removedReview + " asked where the cards go=" + asksTarget + " saved=" + (sheet() === null) + " lanes gone=" + (!ids.includes("lane-Nova coluna") && !ids.includes("lane-Revisão")) + " card 3 kept=" + ids.includes("card-3");
  });
  check("55 a project gets its own workflow; a stage with two columns asks which", () => {
    pick("Projeto", "Obra"); press(need("edit-workflow")); delay(1.0); const shared = texts(sheet()).some(t => t.includes("compartilhado")); press(inSheet("notice-action")); delay(1.2); const own = !texts(sheet()).some(t => t.includes("compartilhado")); press(last(sheet(), 1)); delay(0.9);
    press(need("clear-filters")); delay(1.2); to(3, "Em andamento");
    const stages = actionsOf("card-3").filter(a => a.startsWith("Mover para")).join(",");
    need("card-3").actions().find(x => x.name().includes("Mover para Pendentes")).perform(); delay(1.0); const s = sheet(); const asked = s ? texts(s).join(" | ") : "NO DIALOG"; const choices = s ? of(s, "AXButton").length : 0; if (s) { press(of(s, "AXButton")[0]); delay(1.0); }
    return "shared notice=" + shared + " own workflow=" + own + " stage moves=" + stages + " | asked=" + asked + " choices=" + choices + " moved=" + !actionsOf("card-3").some(a => a.includes("Mover para Pendentes"));
  });

  // Back on the Home
  check("56 home: take a priority off today and go back to the suggestions", () => { menu("Ir", "Início"); let ids = all(win()).map(ident); if (!ids.some(i => i.startsWith("priority-dismiss-"))) { pick("Adicionar prioridade", "#"); ids = all(win()).map(ident); } const id = ids.find(i => i.startsWith("priority-dismiss-")); const number = id.replace("priority-dismiss-", ""); press(need(id)); delay(1.0); const gone = byId("priority-" + number) === undefined; const offered = byId("reset-today") !== undefined; press(need("reset-today")); delay(1.0); return "task #" + number + " taken off=" + gone + " way back offered=" + offered + " gone after the reset=" + (byId("reset-today") === undefined); });
  check("57 home: the blocked disclosure opens the blocked task", () => { const badge = texts(win()).filter(t => /tarefas? paradas?/.test(t)).join(""); press(of(win(), "AXDisclosureTriangle")[0]); delay(0.9); press(need("blocked-1")); delay(1.2); const opened = win().title() + "/" + inspecting("Ligar para a contadora"); closeInspector(); menu("Ir", "Início"); return "badge=" + badge + " opened=" + opened; });
  check("58 home: capture with the button; a duplicate is pointed out and can be opened", () => { const f = of(win(), "AXTextField")[0]; f.focused = true; delay(0.4); type("Segunda tarefa"); press(need("capture-save")); delay(1.0); pick("Ações para Segunda", "Virar tarefa"); const warned = sheet() ? texts(sheet()).filter(t => t.includes("Já existe")).join("") : "NO SHEET"; se.keyCode(53); delay(0.9); const kept = sheet() === null && has("Segunda tarefa"); pick("Ações para Segunda", "Virar tarefa"); press(inSheet("notice-action")); delay(1.2); const opened = win().title() + "/" + inspecting("Segunda tarefa"); closeInspector(); menu("Ir", "Início"); return "warning=" + warned + " cancel keeps the item=" + kept + " opened=" + opened; });
  check("59 home: a link becomes a task in a project", () => { pick("Ações para https", "Virar tarefa"); const s = sheet(); choose(selects(s)[0], "Obra"); press(last(s)); delay(1.2); return "sheet=" + (sheet() !== null) + " left inbox=" + !has("https://example.org/artigo"); });
  check("60 home: show all and show fewer in the inbox", () => { const f = of(win(), "AXTextField")[0]; f.focused = true; delay(0.4); for (const t of ["n1", "n2", "n3", "n4"]) { type(t); enter(); } const rows = () => of(win(), "AXMenuButton").filter(b => name(b).includes("Ações para")).length; const before = rows(); press(need("inbox-show-all")); delay(0.9); const shown = rows(); press(need("inbox-show-all")); delay(0.9); return "rows " + before + " -> " + shown + " -> " + rows(); });
  const caption = () => texts(win()).some(t => t.startsWith("Cena ambiente."));
  check("61 home: scene off, automatic, frozen and compact", () => { pick("Cena ambiente", "Desligada"); const off = !caption(); pick("Cena ambiente", "Automática"); const auto = caption(); pick("Cena ambiente", "Congelar movimento"); const frozen = marks("Cena ambiente"); pick("Cena ambiente", "Congelar movimento"); pick("Cena ambiente", "Início compacto"); const compact = !caption(); pick("Cena ambiente", "Início compacto"); return "off hides it=" + off + " automatic shows it=" + auto + " checked while frozen=" + frozen + " compact hides it=" + compact + " back=" + caption(); });
  check("62 settings: the Início options", () => {
    proc.menuBars[0].menuBarItems.byName("Shizumi").menus[0].menuItems().find(m => (m.title() || "").startsWith("Ajustes")).click(); delay(1.5);
    const settings = proc.windows().find(w => w.title() !== "Início"); const general = of(settings, "AXButton").find(b => axLabel(b) === "Geral"); if (general) { press(general); delay(0.8); }
    const scenePicker = () => selects(settings).find(p => axLabel(p) === "Cena ambiente"); choose(scenePicker(), "Desligada"); const scene = val(scenePicker());
    const boxes = () => of(settings, "AXCheckBox"); const flips = boxes().map((box, i) => { const before = val(box); press(boxes()[i]); delay(0.5); const after = val(boxes()[i]); press(boxes()[i]); delay(0.5); return before + after + val(boxes()[i]); }).join(",");
    se.keystroke("w", { using: "command down" }); delay(1.0);
    const hidden = !caption(); pick("Cena ambiente", "Automática");
    return "scene picker=" + scene + " switches before/after/back=" + flips + " home without scene=" + hidden + " restored=" + caption();
  });
  // what the Schedule says about today, and the changes since the last visit opened one by one.
  check("63 home: next commitment, today's slack and the detail of what changed", () => {
    menu("Ir", "Atividades"); delay(0.8); menu("Ir", "Início"); delay(1.0);
    const next = byId("next-commitment"); const lines = texts(win()).filter(t => /Próximo no Cronograma|Agora:|Folga de hoje|passa da capacidade/.test(t));
    const toggle = byId("changes-since-visit"); if (!toggle) return "next=" + (next !== undefined) + " lines=" + lines.join(" | ") + " no changes since the last visit";
    press(toggle); delay(0.8); const details = byId("change-details"); const shown = details ? texts(details).slice(0, 3).join(" | ") : "NO DETAILS";
    press(byId("changes-since-visit")); delay(0.6);
    return "next=" + (next !== undefined) + " lines=" + lines.join(" | ") + " details=" + shown + " hidden again=" + (byId("change-details") === undefined);
  });
  // Not run on the real app yet.
  check("64 inspector: assignees, a decision and the field history", () => {
    menu("Ir", "Atividades"); mode(0); press(need("card-1") || of(win(), "AXButton").find(b => ident(b).startsWith("card-"))); delay(1.0);
    fill(field("inspector-assignees", "Você"), "Bia"); const decision = field("decision-add", "O que foi decidido e por quê"); fill(decision, "Usar o modelo do cliente");
    const shown = has("Usar o modelo do cliente"); const line = texts(win()).find(t => t.startsWith("Responsáveis:")) || "NO LINE";
    menuItem("Editar", "Desfazer").click(); delay(1.0); const undone = !has("Usar o modelo do cliente");
    const attach = byId("attachment-add") !== undefined; closeInspector();
    return "decision shown=" + shown + " history=" + line + " undo removes it=" + undone + " attach offered=" + attach;
  });
  // Not run on the real app yet.
  check("66 home: triage with category, effort and next step; batch triage leaves duplicates", () => {
    menu("Ir", "Início");
    const capture = text => { const f = of(win(), "AXTextField")[0]; f.focused = true; delay(0.4); type(text); press(need("capture-save")); delay(1.0); };
    capture("Pedir orcamento da grafica");
    pick("Ações para Pedir", "Virar tarefa"); const s = sheet(); if (!s) return "NO SHEET";
    // No Return here: it is the sheet's default action and would create the task before the next field.
    const put = (id, text) => { const f = inSheet(id); f.focused = true; delay(0.3); type(text); };
    put("triage-estimate", "45"); put("triage-next-step", "Achar o contato");
    press(button(s, "Criar tarefa")); delay(1.2);
    capture("Lote um"); capture("Lote dois"); capture("lote um");
    press(need("inbox-batch")); delay(0.8);
    const boxes = of(win(), "AXCheckBox").filter(b => name(b).startsWith("Selecionar Lote") || name(b).startsWith("Selecionar lote"));
    boxes.forEach(b => press(b)); delay(0.6);
    press(need("inbox-batch-convert")); delay(1.2);
    return "sheet closed=" + (sheet() === null) + " chosen=" + boxes.length + " left over=" + has("lote um") + " notice=" + has("ficou");
  });
  // Not run on the real app yet.
  check("65 board: fold a lane, unfold it; an entry rule warns before a move", () => {
    menu("Ir", "Atividades"); press(need("clear-filters") || win()); mode(1);
    press(need("lane-collapse-Backlog")); delay(1.0); const folded = byId("lane-expand-Backlog") !== undefined;
    press(need("lane-expand-Backlog")); delay(1.0); const open = byId("lane-collapse-Backlog") !== undefined;
    press(need("edit-workflow")); delay(1.0); const s = sheet(); if (!s) return "folded=" + folded + " open=" + open + " NO EDITOR";
    const rows = of(s, "AXRow"); if (rows[2]) { rows[2].selected = true; delay(0.6); }
    const rules = inSheet("column-entry-rules"); press(rules); delay(0.7); rules.menus[0].menuItems().find(m => (m.title() || "").startsWith("Ter estimativa")).click(); delay(0.7);
    press(last(sheet())); delay(1.2);
    const card = all(win()).find(e => ident(e).startsWith("card-")); const moves = card.actions().map(a => a.name().split("\n")[0].replace("Name:", "")).filter(a => a.includes("Em andamento"));
    if (moves.length) { card.actions().find(a => a.name().includes("Mover para Em andamento")).perform(); delay(1.0); }
    const asked = sheet() ? texts(sheet()).filter(t => t.includes("Para entrar em")).join("") : "NO DIALOG"; if (sheet()) { se.keyCode(53); delay(0.8); }
    return "folded=" + folded + " unfolded=" + open + " warning=" + asked;
  });
  // The smoke profile starts with AI off.
  check("67 home: the AI triage button is off with its reason while AI is off", () => {
    menu("Ir", "Início");
    const b = need("inbox-ai-triage"); if (!b) return "NO BUTTON";
    let enabled = true; try { enabled = b.enabled(); } catch (e) { enabled = "?"; }
    return "enabled (expect false)=" + enabled + " reason=" + has("Triar com IA indisponível: IA desligada");
  });
  return log.join("\n");
}
