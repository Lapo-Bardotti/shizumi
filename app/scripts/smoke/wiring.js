// Click-through of the links between modules: a paid project and its
// Finance and Integrations areas, favourites in the sidebar, a task with a deliverable and a recurrence,
// the timeline grouped by deliverable, a dependency on another project, and the Home proposals block.
// Run it with `make smoke`, which starts the app on an empty "smoke" data profile first.
// It expects the first launch (onboarding sheet on screen) and types into the app, so leave the keyboard
// and the mouse alone while it runs. Each line of output is one check; ERROR is a failure.
//
// Not covered: linking an existing contract (needs a second contract), and the cross-project line
// on the timeline (unit tests cover it).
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

  const popup = (id, item) => { const p = need(id) || selects(sheet() || win())[0]; press(p); delay(0.7); option(p, item).click(); delay(0.7); };
  const inSheet = label => wait(() => sheet() && of(sheet(), "AXButton").find(b => [val(b), title(b), desc(b), axLabel(b)].some(t => t.includes(label))));
  const fill = (el, text) => { el.focused = true; delay(0.3); se.keystroke("a", { using: "command down" }); se.keystroke(text); delay(0.4); };
  const undo = () => { menuItem("Editar", "Desfazer").click(); delay(1.0); };
  // A sheet left open by a step that failed is closed before the next one.
  const check = (label, fn) => step(label, () => { for (let i = 0; i < 2 && sheet(); i++) { se.keyCode(53); delay(0.8); } return fn(); });
  const choose = (id, item) => { const p = need(id); press(p); delay(0.7); option(p, item).click(); delay(0.9); return val(need(id)); };
  const nth = (root, r, index) => of(root, r)[index];
  const fieldIn = (root, index, text) => fill(nth(root, "AXTextField", index), text);
  const settings = () => proc.windows().find(w => ident(w) === "com_apple_SwiftUI_Settings_window") || win();
  const settingsTab = label => { const b = of(settings(), "AXButton").find(b => axLabel(b) === label); press(b); delay(1.0); };
  const toolbarButton = label => wait(() => of(win(), "AXButton").find(b => desc(b) === label));

  // Activities opens in Lista; the card-N identifiers are the Kanban's.
  const kanban = () => { const r = of(win(), "AXRadioButton"); if (r.length > 1 && val(r[1]) !== "1") { press(r[1]); delay(1.0); } };
  check("01 finish onboarding, show Projetos and Financeiro", () => {
    press(last(sheet())); delay(1.0);
    menu("Ir", "Personalizar");
    const c = of(sheet(), "AXCheckBox"); if (val(c[3]) !== "1") press(c[3]); delay(0.4);
    const f = c[c.length - 1]; if (val(f) !== "1") press(f); delay(0.4);
    press(last(sheet())); delay(0.8);
    menu("Ir", "Projetos");
    return "title=" + win().title() + " empty=" + has("Nenhum projeto ainda");
  });
  check("02 a paid project opens its contract after saving", () => {
    press(need("empty-new-project")); delay(0.9);
    fill(need("project-name"), "Site da clinica");
    const paid = need("project-paid"); const offered = paid !== undefined; if (paid) { press(paid); delay(0.5); }
    const hint = has("Ao salvar, abre o contrato"); press(inSheet("Criar")); delay(1.5);
    const s = sheet(); const contract = s !== null;
    if (s) { popup(null, "Nova fonte"); fieldIn(s, 0, "Clinica Aurora"); fieldIn(s, 1, "Site"); fieldIn(s, 2, "6000"); press(last(s)); delay(1.2); }
    return "switch=" + offered + " hint=" + hint + " contract form=" + contract + " saved=" + (sheet() === null);
  });
  check("03 the Financeiro area shows only for the paid project", () => {
    const tab = radio("Financeiro"); if (!tab) return "NO TAB";
    press(tab); delay(1.0);
    return "summary=" + has("Resumo") + " due=" + has("Próximos vencimentos") + " agreement=" + anyId("project-agreement-") + " open in Financeiro=" + (byId("project-open-finance") !== undefined);
  });
  check("04 the Integrações area explains an empty project", () => {
    const tab = radio("Integrações"); if (!tab) return "NO TAB";
    press(tab); delay(1.0); return "repositories=" + has("Repositórios") + " none linked=" + has("Nenhum repositório ligado a este projeto");
  });
  check("05 a favourite appears in the sidebar and opens the project", () => {
    press(radio("Visão geral")); delay(0.6); press(need("back-to-portfolio")); delay(1.0);
    act("project-card-Site da clinica", "Adicionar aos favoritos");
    const side = wait(() => all(win()).find(e => role(e) === "AXOutline"));
    const listed = side ? side.entireContents().some(e => [name(e), axLabel(e)].includes("Site da clinica")) : false;
    const entry = side ? side.entireContents().find(e => role(e) === "AXButton" && axLabel(e).includes("Site da clinica")) : undefined;
    if (entry) { press(entry); delay(1.0); }
    return "listed=" + listed + " opens the detail=" + (byId("back-to-portfolio") !== undefined);
  });
  check("06 a deliverable for the timeline", () => {
    fill(need("new-deliverable"), "Prototipo"); press(need("add-deliverable")); delay(1.0);
    return "added=" + (need("deliverable-Prototipo") !== undefined);
  });
  check("07 a task with the project, the deliverable and a weekly recurrence", () => {
    menu("Ir", "Atividades"); press(button(win(), "Nova tarefa")); delay(0.9); type("Montar prototipo"); enter();
    kanban(); press(need("card-1")); delay(1.2);
    const project = choose("inspector-project", "Site da clinica");
    const deliverable = choose("inspector-deliverable", "Prototipo");
    const repeat = choose("inspector-recurrence", "Toda semana");
    return "project=" + project + " deliverable=" + deliverable + " repeat=" + repeat;
  });
  check("08 the timeline groups the project's tasks under the deliverable", () => {
    const close = byId("close-inspector"); if (close) { press(close); delay(0.9); }
    menu("Ir", "Cronograma"); if (!byId("unscheduled-1")) { press(need("unscheduled-toggle")); delay(1.0); }
    act("unscheduled-1", "Agendar para hoje"); press(radio("Timeline")); delay(1.2);
    const header = wait(() => all(win()).find(e => desc(e).startsWith("Entregável Prototipo")));
    return "section=" + (header ? desc(header) : "none") + " row=" + (byId("timeline-row-1") !== undefined);
  });
  check("09 finishing a recurring task creates the next one; undo removes it", () => {
    menu("Ir", "Atividades"); kanban(); press(need("card-1")); delay(1.2);
    choose("inspector-status", "Concluído"); if (sheet()) { press(of(sheet(), "AXButton")[0]); delay(1.0); }
    const close = byId("close-inspector"); if (close) { press(close); delay(0.9); }
    const next = byId("card-2") !== undefined; undo(); delay(0.6);
    return "next occurrence=" + next + " undone=" + (byId("card-2") === undefined);
  });
  check("10 a dependency on another project names that project", () => {
    pick("Projeto", "Novo projeto"); type("Outro"); enter();
    press(button(win(), "Nova tarefa")); delay(0.9); type("Revisar textos"); enter();
    const card = wait(() => all(win()).find(e => ident(e).startsWith("card-") && name(e).includes("Revisar"))) || need("card-2");
    press(card); delay(1.2); choose("inspector-project", "Outro");
    press(need("dependency-add")); delay(0.8); type("Montar"); delay(0.8);
    const candidate = wait(() => all(win()).find(e => ident(e) === "dependency-candidate-1"));
    const text = candidate ? all(candidate).map(name).filter(Boolean).join(" ") || name(candidate) : "none";
    se.keyCode(53); delay(0.8); return "candidate=" + text + " names the project=" + text.includes("Site da clinica");
  });
  check("11 a pending assistant proposal shows on the Home and can be rejected there", () => {
    se.keystroke(",", { using: "command down" }); delay(1.5); settingsTab("Geral");
    // The IA picker is found by its value: the language picker came before it in Geral.
    const ai = selects(settings()).find(p => ["Desligada", "Local", "Nuvem"].includes(val(p))); press(ai); delay(0.6); option(ai, "Local").click(); delay(0.8);
    se.keystroke("w", { using: "command down" }); delay(1.0);
    press(toolbarButton("Assistente")); delay(1.0);
    const f = need("assistant-draft"); f.focused = true; delay(0.3); type("Crie uma tarefa para revisar a proposta"); press(need("assistant-send"));
    for (let i = 0; i < 40 && byId("assistant-cancel"); i++) delay(0.25);
    press(toolbarButton("Assistente")); delay(1.0); menu("Ir", "Início");
    const block = need("home-proposals"); const shown = block !== undefined;
    // The Home reuses the assistant's proposal card, with its own reject button.
    const reject = shown ? need("proposal-reject") : undefined;
    if (reject) { press(reject); delay(1.0); }
    return "block=" + shown + " reject offered=" + (reject !== undefined) + " gone after=" + (byId("home-proposals") === undefined);
  });
  return log.join("\n");
}
