// Click-through of settings and the shell: the Privacidade and
// Calendars tabs, the radar themes and the Home radar block, quick capture from the menu bar, and saved
// sidebar profiles. Run it with `make smoke` (empty "smoke" data profile, first launch on screen).
// It types into the app, so leave the keyboard and the mouse alone while it runs.
// Each line of output is one check; ERROR is a failure.
//
// Safety: "Apagar tudo" is never pressed; no calendar is switched on, so macOS asks for no permission;
// no feed source is added, so the radar fetches nothing from the network; the export panel is cancelled.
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
  const check = (label, fn) => step(label, () => { for (let i = 0; i < 2 && sheet(); i++) { se.keyCode(53); delay(0.8); } return fn(); });
  // Settings is the window without the sidebar outline; its sections are sidebar buttons.
  // SwiftUI gives the Settings window a fixed identifier; the Navigation tab has a list, so "no outline" is not enough.
  const settings = () => proc.windows().find(w => ident(w) === "com_apple_SwiftUI_Settings_window") || win();
  const main = () => proc.windows().find(w => !(ident(w) === "com_apple_SwiftUI_Settings_window")) || win();
  const openSettings = tab => {
    se.keystroke(",", { using: "command down" }); delay(1.5);
    const b = wait(() => of(settings(), "AXButton").find(b => axLabel(b) === tab));
    if (!b) throw new Error("no " + tab + " tab"); press(b); delay(1.0); return settings();
  };
  const closeSettings = () => { se.keystroke("w", { using: "command down" }); delay(1.0); };
  const inSettings = id => wait(() => all(settings()).find(e => ident(e) === id));
  const settingsTexts = () => of(settings(), "AXStaticText").map(val).filter(Boolean);
  // The menu bar extra is an item of the app's second menu bar, named by its title.
  const statusItem = () => { try { return proc.menuBars[1].menuBarItems().find(i => [title(i), desc(i)].includes("Captura rápida")); } catch (e) { return undefined; } };

  check("01 finish onboarding", () => { press(last(sheet())); delay(1.0); menu("Ir", "Início"); return "title=" + win().title(); });
  check("02 Privacidade counts records and offers export; erase is never pressed", () => {
    const s = openSettings("Privacidade"); const t = settingsTexts();
    const exportButton = inSettings("privacy-export"); const erase = inSettings("privacy-erase");
    press(exportButton); delay(1.5); const panel = settings().sheets().length > 0 || proc.windows().length > 2;
    se.keyCode(53); delay(1.0);
    return "count shown=" + t.some(x => x.startsWith("Registros guardados")) + " export panel=" + panel + " erase offered=" + (erase !== undefined) + " erase label=" + (erase ? name(erase) : "-");
  });
  check("03 Calendários lists what can be read; nothing is switched on", () => {
    openSettings("Calendários"); const t = settingsTexts();
    const toggles = all(settings()).filter(e => ident(e).startsWith("calendar-"));
    return "sources=" + toggles.length + " states=" + toggles.map(val).join(",") + " none available=" + t.some(x => x.startsWith("Nenhuma integração de calendário"));
  });
  check("04 Radar: themes without sources fetch nothing, and the Home says what to do", () => {
    openSettings("Radar"); const f = inSettings("radar-themes"); f.focused = true; delay(0.3); type("design"); se.keyCode(48); delay(0.6);
    const sourceAdd = inSettings("radar-source-add"); const addDisabled = sourceAdd ? !sourceAdd.enabled() : "absent";
    closeSettings(); menu("Ir", "Início"); delay(1.0);
    const block = texts(main()).filter(x => /radar|Radar|Ajustes|novidades/.test(x)).join(" | ");
    return "add source disabled without an address=" + addDisabled + " | home: " + block;
  });
  check("05 quick capture from the menu bar lands in the Home inbox", () => {
    const item = statusItem(); if (!item) return "NO STATUS ITEM";
    item.click(); delay(1.2);
    const field = wait(() => { for (const w of proc.windows()) { const e = all(w).find(x => ident(x) === "menubar-capture-field"); if (e) return e; } return undefined; });
    if (!field) return "NO FIELD"; field.focused = true; delay(0.3); type("Ideia da barra de menus"); enter(); delay(0.8);
    se.keyCode(53); delay(0.8); menu("Ir", "Início");
    return "in the inbox=" + texts(main()).some(x => x.includes("Ideia da barra de menus"));
  });
  check("06 the menu bar icon can be hidden and shown again", () => {
    openSettings("Geral"); const t = inSettings("settings-menubar-capture"); if (!t) return "NO TOGGLE";
    press(t); delay(1.0); const hidden = statusItem() === undefined; press(inSettings("settings-menubar-capture")); delay(1.0);
    const back = statusItem() !== undefined; closeSettings(); return "hidden=" + hidden + " back=" + back;
  });
  check("07 save the sidebar as a profile, change it, apply the profile and undo", () => {
    menu("Ir", "Personalizar"); let s = sheet(); if (!s) return "NO SHEET";
    pick("Perfis", "Salvar como perfil"); delay(0.6);
    const alert = s.sheets().length ? s.sheets[0] : sheet(); const f = of(alert, "AXTextField")[0]; f.focused = true; delay(0.3); type("Trabalho");
    press(of(alert, "AXButton").find(b => [name(b), axLabel(b)].includes("Salvar"))); delay(1.0);
    const boxes = of(sheet(), "AXCheckBox"); const first = boxes[1]; const before = val(first); press(first); delay(0.5);
    press(last(sheet())); delay(1.0);
    const menuShown = menuButton("Perfil de navegação") !== undefined;
    pick("Perfil de navegação", "Trabalho"); delay(0.8);
    menu("Ir", "Personalizar"); const restored = val(of(sheet(), "AXCheckBox")[1]) === before; press(last(sheet())); delay(1.0);
    menuItem("Editar", "Desfazer").click(); delay(1.0);
    menu("Ir", "Personalizar"); const undone = val(of(sheet(), "AXCheckBox")[1]) !== before; press(last(sheet())); delay(1.0);
    return "sidebar menu=" + menuShown + " profile restored=" + restored + " undo goes back=" + undone;
  });
  // Not run on the real app yet.
  check("08 Configurações > Navegação hides a destination and the window follows", () => {
    const s = openSettings("Navegação"); const boxes = of(s, "AXCheckBox"); if (boxes.length < 5) return "ONLY " + boxes.length + " SWITCHES";
    const hasDone = of(s, "AXButton").some(b => name(b) === "Concluir");
    press(boxes[2]); delay(1.0); closeSettings();
    const gone = !proc.menuBars[0].menuBarItems.byName("Ir").menus[0].menuItems().some(m => (m.title() || "").startsWith("Cronograma"));
    const t = openSettings("Navegação"); press(of(t, "AXCheckBox")[2]); delay(1.0); closeSettings();
    const back = proc.menuBars[0].menuBarItems.byName("Ir").menus[0].menuItems().some(m => (m.title() || "").startsWith("Cronograma"));
    return "no Concluir in settings=" + !hasDone + " hidden=" + gone + " shown again=" + back;
  });
  check("09 Configurações > Registro lists audited changes and searches them", () => {
    const s = openSettings("Registro");
    const field = all(s).find(e => ident(e) === "timeline-search"); if (!field) { closeSettings(); return "NO SEARCH"; }
    const before = texts(s).length;
    field.value = "zzz-nada"; delay(1.0); const empty = texts(s).some(t => t === "Nada encontrado");
    field.value = ""; delay(1.0);
    const more = all(s).some(e => ident(e) === "timeline-more");
    closeSettings();
    return "lines=" + before + " empty search=" + empty + " more button=" + more;
  });
  // Not run on the real app yet.
  check("10 Geral > Idioma da saudação in English greets in English, and back", () => {
    openSettings("Perfil"); popup("settings-language", "English"); closeSettings(); menu("Ir", "Início");
    const english = texts(main()).some(t => /^Good (morning|afternoon|evening)/.test(t));
    openSettings("Perfil"); popup("settings-language", "Português"); closeSettings(); menu("Ir", "Início");
    const back = texts(main()).some(t => /^(Bom dia|Boa tarde|Boa noite)/.test(t));
    return "english=" + english + " portuguese again=" + back;
  });
  // Not run on the real app yet.
  check("11 Configurações > Privacidade offers backup and restore; restore opens a folder panel and cancels clean", () => {
    const s = openSettings("Privacidade");
    const backup = all(s).find(e => ident(e) === "privacy-backup"); const restore = all(s).find(e => ident(e) === "privacy-restore");
    if (!backup || !restore) { closeSettings(); return "NO BACKUP BUTTONS"; }
    press(restore); delay(1.5); const panel = proc.windows().length > 1 || s.sheets().length > 0;
    se.keyCode(53); delay(1.0);
    const replaced = all(s).some(e => ident(e) === "privacy-restore-confirm");
    closeSettings();
    return "buttons=true panel=" + panel + " confirmation without a folder (expect false)=" + replaced;
  });
  check("12 Configurações > Assistente: an assisted project shows its actions to allow", () => {
    const s = openSettings("Assistente");
    const popups = selects(s).filter(p => ["Consultivo", "Assistido", "Só manual"].includes(val(p) || title(p)));
    if (!popups.length) { closeSettings(); return "NO PROJECT"; }
    const p = popups[0]; press(p); delay(0.7); option(p, "Assistido").click(); delay(1.0);
    const toggles = all(s).filter(e => ident(e).startsWith("assisted-")).length;
    const summary = texts(s).some(t => t.includes("um resumo de conversa vale 30 dias"));
    press(p); delay(0.7); option(p, "Consultivo").click(); delay(1.0);
    closeSettings();
    return "toggles=" + toggles + " (expect 2) memory footer=" + summary;
  });
  // The old "activity" route picks the tab through the same binding; restoring a
  // Older window state is covered by AppModelTests, since a script cannot write the saved window state.
  check("13 Configurações opens on the tab the app picked: Registro, closed and reopened, is still showing", () => {
    openSettings("Registro"); closeSettings();
    se.keystroke(",", { using: "command down" }); delay(1.5);
    const shown = inSettings("timeline-search") !== undefined;
    closeSettings();
    return "Registro shown without pressing its tab=" + shown;
  });
  return log.join("\n");
}
