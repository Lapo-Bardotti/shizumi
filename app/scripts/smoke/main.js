// Click-through of the app shell through the macOS accessibility API.
//
// Run it with `make smoke SCRIPTS=main`.
//
// It expects a first launch (onboarding sheet on screen), so it is only valid against an
// empty data folder. It brings the app to the front and changes sidebar preferences.
// The terminal running it needs the Accessibility permission.
// Each line of output is one check; a line with ERROR is a failure.
function run() {
  const se = Application("System Events");
  const proc = se.processes.byName("Shizumi");
  const log = [];
  const win = () => proc.windows[0];
  const role = el => { try { return el.role(); } catch (e) { return ""; } };
  const val = el => { try { const v = el.value(); return v === null || v === undefined ? "" : String(v); } catch (e) { return ""; } };
  const desc = el => { try { return el.description() || ""; } catch (e) { return ""; } };
  const press = el => el.actions.byName("AXPress").perform();
  // The tree is rebuilt while SwiftUI animates, so a read is retried until it is stable.
  const of = (root, r) => { let last; for (let i = 0; i < 6; i++) { try { return root.entireContents().filter(e => role(e) === r); } catch (e) { last = e; delay(0.4); } } throw last; };
  const rows = () => { const o = of(win(), "AXOutline").find(e => desc(e) === "Barra Lateral"); return o ? of(o, "AXStaticText").map(val) : []; };
  const texts = root => of(root, "AXStaticText").map(val);
  const sheet = () => { const s = win().sheets(); return s.length ? win().sheets[0] : null; };
  const step = (name, fn) => { try { if (!proc.frontmost()) { proc.frontmost = true; delay(0.6); } log.push(name + ": " + fn()); } catch (e) { log.push(name + ": ERROR " + e.message + " @" + e.line); } delay(0.8); };

  step("01 onboarding sheet shown", () => sheet() !== null);
  step("02 press Começar (preset Essencial)", () => { const b = of(sheet(), "AXButton"); press(b[b.length - 1]); delay(0.8); return "sheet=" + (sheet() !== null) + " rows=" + rows().join(","); });
  step("03 select Atividades", () => { const o = of(win(), "AXOutline").find(e => desc(e) === "Barra Lateral"); o.rows[1].selected = true; delay(0.5); return "title=" + win().title() + " modes=" + of(win(), "AXRadioButton").length; });
  step("04 open Personalizar sidebar", () => { const b = of(win(), "AXButton"); press(b[1]); delay(0.8); const s = sheet(); return s ? "roles=" + [...new Set(s.entireContents().map(role))].join(",") + " texts=" + texts(s).join("|") : "NO SHEET"; });
  step("05 show Projetos (4th switch)", () => { const c = of(sheet(), "AXCheckBox"); const before = c.map(val).join(""); press(c[3]); delay(0.6); return "switches " + before + " -> " + of(sheet(), "AXCheckBox").map(val).join("") + " rows=" + rows().join(","); });
  step("06 move Projetos up (keyboard path button)", () => { const b = of(sheet(), "AXButton"); press(b[6]); delay(0.6); return "sheet order=" + texts(sheet()).slice(2).join(",") + " rows=" + rows().join(","); });
  step("07 Desfazer", () => { const b = of(sheet(), "AXButton"); press(b[b.length - 2]); delay(0.6); return "rows=" + rows().join(","); });
  step("08 Restaurar padrão", () => { const b = of(sheet(), "AXButton"); press(b[b.length - 3]); delay(0.6); return "rows=" + rows().join(","); });
  step("09 hide the active destination", () => { const order = texts(sheet()).slice(2); const i = order.indexOf("Atividades"); press(of(sheet(), "AXCheckBox")[i]); delay(0.7); return "title=" + win().title() + " rows=" + rows().join(","); });
  step("10 Concluir", () => { const b = of(sheet(), "AXButton"); press(b[b.length - 1]); delay(0.8); return "sheet=" + (sheet() !== null); });
  step("11 open assistant panel", () => { const b = of(win(), "AXButton").find(e => desc(e) === "Assistente"); press(b); delay(0.9); return texts(win()).filter(t => t.includes("IA")).join(" | "); });
  step("12 close assistant panel", () => { const b = of(win(), "AXButton").find(e => desc(e) === "Assistente"); press(b); delay(0.9); return "IA text visible=" + texts(win()).some(t => t.includes("IA desligada")); });
  step("13 menu bar", () => proc.menuBars[0].menuBarItems().map(m => m.title()).join(" | "));
  step("14 Ir menu items", () => proc.menuBars[0].menuBarItems.byName("Ir").menus[0].menuItems().map(m => m.title() + (m.enabled() ? "" : "[off]")).join(" | "));
  step("15 Ir > Projetos", () => { proc.menuBars[0].menuBarItems.byName("Ir").menus[0].menuItems.byName("Projetos").click(); delay(0.6); return "title=" + win().title(); });
  step("16 app menu items", () => proc.menuBars[0].menuBarItems[1].menus[0].menuItems().map(m => m.title()).filter(Boolean).join(" | "));
  step("17 footer Configurações opens Settings", () => { const m = proc.windows().find(w => of(w, "AXOutline").length > 0); press(of(m, "AXButton")[0]); delay(1.5); return proc.windows().map(w => w.title()).join(" | "); });
  step("18 settings content", () => { const w = proc.windows().find(w => of(w, "AXOutline").length === 0) || proc.windows[0]; return "title=" + w.title() + " roles=" + [...new Set(w.entireContents().map(role))].join(",") + " texts=" + texts(w).join("|"); });
  const settings = () => proc.windows().find(w => of(w, "AXOutline").length === 0);
  const main = () => proc.windows().find(w => of(w, "AXOutline").length > 0);
  step("19 settings sections", () => of(settings(), "AXButton").map(b => { try { return b.attributes.byName("AXIdentifier").value() || desc(b); } catch (e) { return "?"; } }).join(" | "));
  step("20 open Módulos", () => { const b = of(settings(), "AXButton").find(b => b.attributes.byName("AXIdentifier").value() === "settings-modules"); press(b); delay(1.0); const w = settings(); return "title=" + w.title() + " texts=" + texts(w).join("|") + " switches=" + of(w, "AXCheckBox").map(val).join(""); });
  step("21 disable Financeiro", () => { const w = settings(); press(of(w, "AXCheckBox")[0]); delay(0.8); const o = of(main(), "AXOutline").find(e => desc(e) === "Barra Lateral"); return "switches=" + of(settings(), "AXCheckBox").map(val).join("") + " rows=" + of(o, "AXStaticText").map(val).join(","); });
  step("22 Ir menu after disabling", () => proc.menuBars[0].menuBarItems.byName("Ir").menus[0].menuItems().map(m => m.title()).join(" | "));
  step("23 enable Financeiro again", () => { press(of(settings(), "AXCheckBox")[0]); delay(0.8); const o = of(main(), "AXOutline").find(e => desc(e) === "Barra Lateral"); return "rows=" + of(o, "AXStaticText").map(val).join(","); });
  return log.join("\n");
}
