// Click-through of the GitHub integration through the macOS accessibility API.
// Run it with `make smoke`, which starts the app on an empty "smoke" data profile first.
// It expects the first launch (onboarding sheet on screen) and types into the app, so
// leave the keyboard alone while it runs. Each line of output is one check; ERROR is a failure.
//
// Nothing here talks to GitHub: no token is sent and the device flow is not started, so connecting,
// reading, proposals and rules are covered by the model and store tests with fixtures, not here.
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

  // Settings opens as the front window; Integrations is a button in its sidebar.
  const field = (root, id) => wait(() => all(root).find(e => ident(e) === id));

  step("01 finish onboarding", () => { press(last(sheet())); delay(1.0); return "title=" + win().title(); });
  step("02 Settings has an Integrações tab", () => {
    proc.menuBars[0].menuBarItems.byName("Shizumi").menus[0].menuItems().find(m => (m.title() || "").startsWith("Ajustes")).click(); delay(1.2);
    const s = proc.windows[0];
    const tab = all(s).find(e => role(e) === "AXButton" && axLabel(e) === "Integrações");
    if (tab) { press(tab); delay(1.0); }
    return "tab=" + (tab !== undefined) + " title=" + title(proc.windows[0]);
  });
  step("03 empty state says what to do", () => "empty=" + texts(proc.windows[0]).some(t => t.includes("Nenhuma conta conectada")) + " read-only note=" + texts(proc.windows[0]).some(t => t.includes("Somente leitura")));
  step("04 connect is disabled until a token is typed", () => {
    const s = proc.windows[0];
    const connect = field(s, "github-connect-token"); const before = connect.enabled();
    const token = field(s, "github-token"); token.focused = true; delay(0.3); type("nada");
    const after = field(s, "github-connect-token").enabled();
    // Cleared without pressing connect: no request leaves the Mac.
    for (let i = 0; i < 4; i++) se.keyCode(51); delay(0.4);
    return "before=" + before + " after typing=" + after + " cleared=" + !field(s, "github-connect-token").enabled();
  });
  step("05 the browser sign-in needs a client ID", () => {
    const s = proc.windows[0];
    const before = field(s, "github-device-start").enabled();
    const id = field(s, "github-client-id"); id.focused = true; delay(0.3); type("Iv1.teste");
    const after = field(s, "github-device-start").enabled();
    for (let i = 0; i < 9; i++) se.keyCode(51); delay(0.4);
    return "before=" + before + " with id=" + after;
  });
  step("06 close Settings", () => { se.keystroke("w", { using: "command down" }); delay(0.8); return "windows=" + proc.windows().length; });
  // The Desenvolvimento panel in Activities. Without an account it explains, counts nothing.
  step("07 Desenvolvimento panel without an account", () => {
    proc.menuBars[0].menuBarItems.byName("Ir").menus[0].menuItems().find(m => (m.title() || "").startsWith("Atividades")).click(); delay(1.0);
    const open = field(proc.windows[0], "open-dev-dashboard"); if (!open) return "NO BUTTON";
    press(open); delay(1.0); const t = texts(proc.windows[0]); const empty = t.some(x => x.includes("Conecte uma conta do GitHub"));
    const close = field(proc.windows[0], "close-dev-dashboard"); if (close) { press(close); delay(0.9); }
    return "empty explains=" + empty + " closed=" + (field(proc.windows[0], "close-dev-dashboard") === undefined);
  });
  const radio = label => wait(() => of(win(), "AXRadioButton").find(b => [title(b), desc(b)].includes(label)));
  const inSheet = label => wait(() => sheet() && of(sheet(), "AXButton").find(b => [val(b), title(b), desc(b), axLabel(b)].some(t => t.includes(label))));
  const fill = (el, text) => { el.focused = true; delay(0.3); se.keystroke("a", { using: "command down" }); se.keystroke(text); delay(0.4); };
  const inSheetId = id => wait(() => sheet() && all(sheet()).find(e => ident(e) === id));
  step("08 a project to hold GitHub rules", () => {
    menu("Ir", "Personalizar");
    const c = of(sheet(), "AXCheckBox"); if (val(c[3]) !== "1") press(c[3]); delay(0.4);
    press(last(sheet())); delay(0.8);
    menu("Ir", "Projetos");
    press(need("empty-new-project")); delay(0.9);
    fill(need("project-name"), "Site da clinica"); press(inSheet("Criar")); delay(1.5);
    const tab = radio("Integrações"); if (tab) { press(tab); delay(1.0); }
    return "integrations=" + (tab !== undefined) + " new rule=" + (need("new-rule") !== undefined);
  });
  step("09 the rule editor filters by task state", () => {
    press(need("new-rule")); delay(1.0);
    const states = ["pending", "inProgress", "inReview"].map(s => inSheetId("rule-state-" + s));
    const found = states.filter(Boolean).length;
    const before = states[1] ? val(states[1]) : "";
    if (states[1]) { press(states[1]); delay(0.5); }
    const after = states[1] ? val(inSheetId("rule-state-inProgress")) : "";
    const note = texts(sheet()).some(t => t.includes("Nenhum marcado aceita qualquer estado"));
    press(inSheet("Cancelar")); delay(0.8);
    return "toggles=" + found + " in progress " + before + "->" + after + " note=" + note + " closed=" + (sheet() === null);
  });
  // Excluded paths need a linked repository, so they are covered by the model and store tests, not here.
  step("10 without a portal the connected mode stays off and offers no authorisation", () => {
    proc.menuBars[0].menuBarItems.byName("Shizumi").menus[0].menuItems().find(m => (m.title() || "").startsWith("Ajustes")).click(); delay(1.2);
    const s = proc.windows[0];
    const tab = all(s).find(e => role(e) === "AXButton" && axLabel(e) === "Integrações");
    if (tab) { press(tab); delay(1.0); }
    const toggle = field(proc.windows[0], "github-connected-mode");
    const authorize = all(proc.windows[0]).find(e => ident(e) === "github-connected-authorize");
    se.keystroke("w", { using: "command down" }); delay(0.8);
    return "toggle enabled=" + (toggle ? toggle.enabled() : "missing") + " authorize shown=" + (authorize !== undefined);
  });
  return log.join("\n");
}
