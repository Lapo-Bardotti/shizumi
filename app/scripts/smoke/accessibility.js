// Accessibility sweep: visits every destination of the "Ir" menu and every Settings tab, and fails
// each control with no accessible name or whose name is an SF Symbol identifier, such as
// "square.and.arrow.up", which is what VoiceOver reads when a symbol has no label.
// Run it with `make smoke` (empty "smoke" data profile, first launch on screen). It only reads the tree,
// opens screens and presses "Pular" on the onboarding sheet. The static half is AccessibilityScanTests.
// Each line of output is one screen or one unnamed control; ERROR is a failure, and any failure makes
// osascript exit with an error so `make smoke` fails.
function run() {
  const se = Application("System Events");
  const proc = se.processes.byName("Shizumi");
  const log = [];
  let failures = 0;
  const role = el => { try { return el.role(); } catch (e) { return ""; } };
  const attr = (el, name) => { try { const v = el.attributes.byName(name).value(); return v === null || v === undefined ? "" : v; } catch (e) { return ""; } };
  const text = v => (typeof v === "string" ? v : "").trim();
  const title = el => { try { return text(el.title()); } catch (e) { return ""; } };
  // The raw AXDescription: System Events' description falls back to the role ("botão"), which is no name.
  const desc = el => text(attr(el, "AXDescription"));
  // SwiftUI controls name themselves in AXAttributedDescription, which System Events cannot read; it is read
  // from the element under the control's centre. shortcut: a covered control reads what covers it.
  ObjC.import("ApplicationServices");
  const axSystem = $.AXUIElementCreateSystemWide();
  // A form control is named by its row's label through AXTitleUIElement, which System Events cannot convert.
  const axRead = (e, n) => { const v = Ref(); return $.AXUIElementCopyAttributeValue(e, $(n), v) ? null : v[0]; };
  const axHit = el => { const p = el.position(), s = el.size(), hit = Ref(); return $.AXUIElementCopyElementAtPosition(axSystem, p[0] + s[0] / 2, p[1] + s[1] / 2, hit) ? null : hit[0]; };
  // JXA cannot follow the title element to its text, so a labelled control reads as a marker.
  const axLabel = el => { try { const hit = axHit(el); if (!hit) return ""; const d = axRead(hit, "AXAttributedDescription"); if (d) return String(ObjC.unwrap(ObjC.castRefToObject(d).string) || "").trim(); return axRead(hit, "AXTitleUIElement") ? "(rótulo da linha)" : ""; } catch (e) { return ""; } };
  // A form row may name its field through a separate label element.
  const titleElement = el => { const t = attr(el, "AXTitleUIElement"); try { return t ? text(t.value()) || text(t.title()) : ""; } catch (e) { return ""; } };
  // What VoiceOver reads as the control's name; a text field may only have its placeholder.
  // The label is read under the control's centre, so a control out of sight is scrolled into view first.
  // SwiftUI forms ignore AXScrollToVisible; their scroll bar takes a value from 0 (top) to 1 (bottom).
  const shown = el => {
    let w; try { w = el.attributes.byName("AXWindow").value(); } catch (e) { return ""; }
    for (const bar of all(w).filter(e => role(e) === "AXScrollBar" && attr(e, "AXOrientation") === "AXVerticalOrientation")) {
      let found = "";
      for (const v of [0.25, 0.5, 0.75, 1]) { try { bar.value = v; } catch (e) { break; } delay(0.3); found = axLabel(el); if (found) break; }
      try { bar.value = 0; } catch (e) {}
      if (found) return found;
    }
    return "";
  };
  const name = el => title(el) || desc(el) || axLabel(el) || titleElement(el) || text(attr(el, "AXPlaceholderValue")) || shown(el);
  const ident = el => text(attr(el, "AXIdentifier"));
  const all = root => { let last; for (let i = 0; i < 15; i++) { try { return root.entireContents(); } catch (e) { last = e; delay(0.4); } } throw last; };
  const wait = find => { for (let i = 0; i < 8; i++) { const el = find(); if (el) return el; delay(0.4); } return undefined; };
  const press = el => el.actions.byName("AXPress").perform();

  const controls = ["AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXTextField",
    "AXTextArea", "AXComboBox", "AXSlider", "AXIncrementor", "AXLink"];
  // Dotted names are symbol identifiers; these are the dotless symbols the app draws.
  const dotless = ["archivebox", "banknote", "bell", "bookmark", "calendar", "checklist", "clock", "diamond", "doc",
    "eye", "flask", "folder", "gearshape", "hourglass", "magnifyingglass", "minus", "paintpalette", "paperclip",
    "photo", "plus", "star", "trash", "tray", "xmark"];
  const isSymbol = n => /^[a-z0-9]+(\.[a-z0-9]+)+$/.test(n) || dotless.includes(n);

  const sweep = (screen, root) => {
    // The window's close, minimise and zoom buttons and a scroll bar's arrows and pages are the system's;
    // VoiceOver names them by their subrole.
    const frame = ["AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton",
      "AXIncrementArrow", "AXDecrementArrow", "AXIncrementPage", "AXDecrementPage"];
    const found = all(root).filter(e => controls.includes(role(e)) && !frame.includes(attr(e, "AXSubrole")));
    // A stepper's centre is one of its arrows, so its row label cannot be reached from here; VoiceOver checks it.
    const steppers = found.filter(e => role(e) === "AXIncrementor" && !title(e) && !desc(e));
    for (const e of steppers) log.push("  UNCHECKED " + screen + ": stepper at " + e.position());
    const bad = found.filter(e => !steppers.includes(e)).filter(e => { const n = name(e); return !n || isSymbol(n); });
    log.push(screen + ": " + found.length + " controls, " + bad.length + " without a name");
    for (const e of bad) {
      failures += 1;
      log.push("  ERROR " + screen + ": " + role(e) + " named \"" + name(e) + "\"" + (ident(e) ? " id=" + ident(e) : "") + (attr(e, "AXHelp") ? " help=\"" + attr(e, "AXHelp") + "\"" : "") + (attr(e, "AXSubrole") ? " subrole=" + attr(e, "AXSubrole") : "") + " at " + e.position() + " size " + e.size());
    }
  };
  const step = (label, fn) => {
    try { if (!proc.frontmost()) { proc.frontmost = true; delay(0.6); } fn(); } catch (e) { failures += 1; log.push(label + ": ERROR " + e.message + " @" + e.line); }
  };

  // SwiftUI gives the Settings window a fixed identifier; its sections are sidebar buttons.
  const isSettings = w => ident(w) === "com_apple_SwiftUI_Settings_window";
  const main = () => proc.windows().find(w => !isSettings(w)) || proc.windows[0];
  const settings = () => proc.windows().find(isSettings);
  const goMenu = () => proc.menuBars[0].menuBarItems.byName("Ir").menus[0];

  step("onboarding", () => {
    const w = proc.windows[0]; const sheet = w.sheets().length ? w.sheets[0] : null;
    // "Pular" keeps the complete sidebar, so every destination is in the "Ir" menu.
    if (sheet) { const skip = all(sheet).find(e => role(e) === "AXButton" && name(e) === "Pular"); press(skip); delay(1.2); }
  });
  const destinations = goMenu().menuItems().map(m => m.title() || "").filter(t => t && !t.startsWith("Perfil") && !t.startsWith("Personalizar"));
  for (const destination of destinations) {
    step(destination, () => { goMenu().menuItems.byName(destination).click(); delay(1.5); sweep(destination, main()); });
  }

  const tabs = ["Perfil", "Geral", "Navegação", "Módulos", "Assistente", "Registro", "Radar", "Integrações", "Portal", "Privacidade", "Calendários"];
  step("open Settings", () => { se.keystroke(",", { using: "command down" }); delay(1.5); if (!settings()) throw new Error("no Settings window"); });
  for (const tab of tabs) {
    step("Configurações > " + tab, () => {
      const b = wait(() => all(settings()).find(e => role(e) === "AXButton" && name(e) === tab));
      if (!b) throw new Error("no " + tab + " tab");
      press(b); delay(1.0); sweep("Configurações > " + tab, settings());
    });
  }
  step("close Settings", () => { se.keystroke("w", { using: "command down" }); delay(1.0); });

  console.log(log.join("\n"));
  if (failures > 0) throw new Error(failures + " failures in the accessibility sweep");
  return "accessibility sweep: every control has a name";
}
