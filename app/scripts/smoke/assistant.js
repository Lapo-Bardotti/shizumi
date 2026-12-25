// Click-through of the assistant panel through the macOS accessibility API.
// `make smoke` starts the app on an empty "smoke" data profile with `-assistantScript demo`, which plays a
// fixed conversation instead of a model (named "roteiro" on screen). No model is called and nothing leaves the Mac.
// It types into the app, so leave the keyboard and mouse alone while it runs. ERROR on a line is a failure.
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

  const main = () => proc.windows().find(w => !(ident(w) === "com_apple_SwiftUI_Settings_window")) || win();
  const settings = () => proc.windows().find(w => ident(w) === "com_apple_SwiftUI_Settings_window") || win();
  // The IA picker is found by its value: the language picker came before it in Geral.
  const aiPopup = () => selects(settings()).find(p => ["Desligada", "Local", "Nuvem"].includes(val(p)));
  const settingsTab = label => { const b = of(settings(), "AXButton").find(b => axLabel(b) === label); press(b); delay(1.0); };
  const toolbarButton = label => wait(() => of(main(), "AXButton").find(b => desc(b) === label));
  const draft = () => need("assistant-draft");
  const ask = text => { const f = draft(); f.focused = true; delay(0.3); type(text); press(need("assistant-send")); };
  const answered = () => { for (let i = 0; i < 40 && byId("assistant-cancel"); i++) delay(0.25); };

  // "Pular" keeps the complete sidebar, so Finance is in the "Ir" menu for step 20.
  step("01 panel with AI off", () => { press(button(sheet(), "Pular")); delay(1.0); press(toolbarButton("Assistente")); delay(1.0); return "off=" + has("IA desligada") + " pause in toolbar=" + (toolbarButton("Pausar agentes") !== undefined); });
  step("02 choose local mode in Settings", () => { se.keystroke(",", { using: "command down" }); delay(1.5); settingsTab("Geral"); const ai = aiPopup(); press(ai); delay(0.6); option(ai, "Local").click(); delay(0.8); se.keystroke("w", { using: "command down" }); delay(1.0); return "picker=" + (ai !== undefined) + " ready=" + has("Neste Mac: roteiro") + " hint=" + has("Pergunte sobre o que está no escopo"); });
  step("03 the scope menu offers global, projects and finance", () => { const b = menuButton("Escopo"); press(b); delay(0.7); const items = b.menus[0].menuItems().map(m => m.title()).filter(Boolean); se.keyCode(53); delay(0.5); return items.join(" | "); });
  step("04 leaving a source out", () => { pick("Fontes incluídas", "Documentos"); return "label=" + name(menuButton("fontes")); });
  step("05 ask: the answer streams, cites and proposes", () => { ask("Crie uma tarefa para revisar a proposta"); answered(); return "answer=" + has("Proponho uma tarefa") + " card=" + has("Criar tarefa") + " pending=" + has("Pendente") + " model=" + has("Modelo: roteiro"); });
  step("06 edit the proposal and apply it", () => { press(need("proposal-edit")); delay(1.0); const s = sheet(); const field = of(s, "AXTextField")[0]; field.focused = true; delay(0.3); se.keystroke("a", { using: "command down" }); type("Revisar a proposta editada"); press(last(s)); delay(1.2); return "sheet closed=" + (sheet() === null) + " applied=" + has("Aplicada"); });
  step("07 the task exists in Activities", () => { menu("Ir", "Atividades"); const listed = has("Revisar a proposta editada"); menu("Ir", "Início"); return "listed=" + listed; });
  step("08 ask again and reject", () => { ask("Mais uma"); answered(); press(need("proposal-reject")); delay(1.0); return "rejected=" + has("Rejeitada"); });
  step("09 new conversation", () => { pick("Conversas", "Nova conversa"); return "empty hint=" + has("Pergunte sobre o que está no escopo"); });
  step("10 pause and resume all agents from the panel", () => { press(need("assistant-pause")); delay(1.0); const paused = has("Agentes pausados"); press(button(main(), "Retomar agentes")); delay(1.2); return "paused=" + paused + " back=" + has("Pergunte sobre o que está no escopo"); });
  step("11 Settings > Assistente: memory added and forgotten", () => { se.keystroke(",", { using: "command down" }); delay(1.5); settingsTab("Assistente"); const f = wait(() => all(settings()).find(e => ident(e) === "memory-new")); f.focused = true; delay(0.3); type("Prefiro tarefas curtas"); enter(); const added = of(settings(), "AXTextField").some(e => val(e) === "Prefiro tarefas curtas"); const trash = of(settings(), "AXButton").find(b => desc(b) === "Esquecer"); if (trash) { press(trash); delay(0.8); } return "added=" + added + " forgotten=" + !of(settings(), "AXTextField").some(e => val(e) === "Prefiro tarefas curtas"); });
  step("12 the history lists what was decided", () => { const t = texts(settings()); const result = "applied edited=" + t.some(x => x.includes("aplicada com edição")) + " rejected=" + t.some(x => x.includes("Proposta rejeitada")); se.keystroke("w", { using: "command down" }); delay(1.0); return result; });
  step("13 stop an answer midway", () => { ask("Escreva devagar"); delay(0.4); const stop = byId("assistant-cancel"); if (stop) press(stop); answered(); return "stop shown=" + (stop !== undefined) + " interrupted=" + has("Interrompida"); });
  // The demo script asks for tasks and proposes one; in the finance scope both are refused, so no card appears.
  step("14 finance scope: work tools and proposals are refused", () => { pick("Escopo", "Financeiro"); ask("Quanto recebi este mês?"); answered(); return "answer=" + has("Proponho uma tarefa") + " card (expect false)=" + has("Criar tarefa"); });
  step("15 Financeiro off: the scope menu no longer offers it", () => { se.keystroke(",", { using: "command down" }); delay(1.5); settingsTab("Módulos"); const box = wait(() => of(settings(), "AXCheckBox")[0]); /* Financeiro is the first switch in Módulos */ press(box); delay(1.0); se.keystroke("w", { using: "command down" }); delay(1.0); const b = menuButton("Escopo"); press(b); delay(0.7); const items = b.menus[0].menuItems().map(m => m.title()).filter(Boolean); se.keyCode(53); delay(0.5); return "finance offered (expect false)=" + items.some(t => t.includes("Financeiro")); });
  // Not run on the real app yet.
  step("16 the paperclip opens the file panel; nothing is attached when it is cancelled", () => { pick("Conversas", "Nova conversa"); press(need("assistant-attach")); delay(1.5); const panel = win().sheets().length > 0 || proc.windows().length > 1; se.keyCode(53); delay(1.0); return "panel=" + panel + " no chip=" + !texts(win()).some(t => t.startsWith("Anexo")); });
  step("17 retry asks the last question again and replaces the answer", () => { ask("Crie uma tarefa para revisar a proposta"); answered(); const retry = need("assistant-retry"); if (!retry) return "NO RETRY"; press(retry); answered(); return "retry shown=true answers=" + texts(win()).filter(t => t.startsWith("Modelo: roteiro")).length + " (expect 1)"; });
  step("18 a cited source opens the task in its inspector", () => { const link = wait(() => of(win(), "AXLink").concat(of(win(), "AXButton")).find(b => name(b).startsWith("#"))); if (!link) return "NO CITATION"; const label = name(link); press(link); delay(1.5); return "cited=" + label + " inspector=" + inspecting(label.replace(/^#\d+ /, "")); });
  // The toolbar button toggles the panel, so it is pressed only while the panel is closed.
  step("19 search the history and open a match", () => { if (!byId("assistant-search")) { press(toolbarButton("Assistente")); delay(1.0); } press(need("assistant-search")); delay(0.8); const f = need("assistant-search-field"); f.focused = true; delay(0.3); type("proposta"); delay(1.0); const found = has("Tudo, exceto financeiro"); const hit = of(win(), "AXButton").find(b => desc(b).includes("proposta") || name(b).includes("proposta")); if (hit) { press(hit); delay(1.0); } return "results=" + found + " opened=" + !!byId("assistant-draft"); });  // Display only: the stored message keeps the amount; the panel shows "•••" while the Financeiro hides values.
  step("20 Financeiro privacy hides amounts in the conversation text", () => { se.keystroke(",", { using: "command down" }); delay(1.5); settingsTab("Módulos"); const box = wait(() => of(settings(), "AXCheckBox")[0]); /* Financeiro is the first switch in Módulos */ press(box); delay(1.0); se.keystroke("w", { using: "command down" }); delay(1.0); menu("Ir", "Financeiro"); const hide = wait(() => all(main()).find(e => ["AXCheckBox", "AXButton"].includes(role(e)) && desc(e) === "Ocultar valores")); if (!hide) return "NO PRIVACY TOGGLE"; press(hide); delay(1.0); if (!byId("assistant-draft")) { press(toolbarButton("Assistente")); delay(1.0); } ask("Paguei R$ 1.234,56 hoje"); answered(); const masked = has("Paguei ••• hoje"); const leaked = has("1.234,56"); press(hide); delay(1.0); return "masked=" + masked + " leaked (expect false)=" + leaked + " shown again=" + has("1.234,56"); });
  // Proposals only: the request names the items by id, the panel opens, and the item stays in the inbox.
  step("21 the inbox asks the assistant for a triage", () => { menu("Ir", "Início"); const f = wait(() => of(win(), "AXTextField").find(e => ident(e) !== "assistant-draft" && ident(e) !== "assistant-search-field")); f.focused = true; delay(0.4); type("Comprar cartuchos"); press(need("capture-save")); delay(1.0); const b = need("inbox-ai-triage"); if (!b) return "NO BUTTON"; press(b); delay(1.0); answered(); return "request=" + has("Proponha a triagem de") + " panel=" + !!byId("assistant-draft") + " still in inbox=" + has("Comprar cartuchos"); });

  return log.join("\n");
}
