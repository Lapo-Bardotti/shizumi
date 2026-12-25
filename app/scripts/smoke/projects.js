// Click-through of Projects through the macOS accessibility API.
// Run it with `make smoke`, which starts the app on an empty "smoke" data profile first.
// It expects the first launch (onboarding sheet on screen) and types into the app, so
// leave the keyboard and the mouse alone while it runs. Each line of output is one check; ERROR is a failure.
//
// Not covered: dragging files from the Finder (the button path is covered), the Clients tab
// (it appears only with the Clients module on), and the
// deliverable picker in the task inspector (covered by unit tests).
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
  // A small Markdown file to import; nothing of the person's is read.
  ObjC.import("Foundation");
  const sample = "/tmp/pos-smoke-briefing.md";
  $.NSString.alloc.initWithUTF8String("# Briefing\n\nO site recebe pedidos de agendamento pelo formulario.\n").writeToFileAtomicallyEncodingError(sample, true, $.NSUTF8StringEncoding, null);

  step("01 finish onboarding, show Projetos in the sidebar", () => {
    press(last(sheet())); delay(1.0);
    menu("Ir", "Personalizar");
    const c = of(sheet(), "AXCheckBox"); if (val(c[3]) !== "1") press(c[3]); delay(0.5);
    press(last(sheet())); delay(0.8);
    menu("Ir", "Projetos");
    return "title=" + win().title() + " empty=" + has("Nenhum projeto ainda");
  });
  step("02 new project from the empty state", () => {
    press(need("empty-new-project")); delay(0.9);
    const created = inSheet("Criar"); const disabledEmpty = created && !created.enabled();
    fill(need("project-name"), "Site da clinica"); press(inSheet("Criar")); delay(1.2);
    return "create disabled without a name=" + disabledEmpty + " sheet=" + (sheet() !== null) + " detail=" + (need("back-to-portfolio") !== undefined);
  });
  step("03 add, accept and undo a deliverable", () => {
    fill(need("new-deliverable"), "Prototipo"); press(need("add-deliverable")); delay(1.0);
    const added = need("deliverable-Prototipo") !== undefined;
    press(need("accept-Prototipo")); delay(1.0); const accepted = val(need("deliverable-Prototipo"));
    undo(); const back = val(need("deliverable-Prototipo"));
    return "added=" + added + " after accept=" + accepted + " after undo=" + back + " progress=" + texts(win()).filter(t => t.includes("entregáveis aceitos")).join(",");
  });
  step("04 deliverable menu edits it", () => {
    pick("Ações para Prototipo", "Editar"); const s = sheet(); const open = s !== null; if (s) { se.keyCode(53); delay(0.8); }
    return "sheet opened=" + open + " closed=" + (sheet() === null);
  });
  step("05 change the state and back", () => {
    pick("Ações do projeto", "Mudar para Pausado"); const paused = has("Pausado");
    pick("Ações do projeto", "Mudar para Ativo"); return "paused=" + paused + " active again=" + has("Ativo");
  });
  step("06 edit the project", () => {
    pick("Ações do projeto", "Editar projeto"); const s = sheet(); const f = of(s, "AXTextField");
    fill(f[1], "Colocar o site no ar"); press(inSheet("Salvar")); delay(1.0);
    return "sheet=" + (sheet() !== null) + " objective shown=" + has("Colocar o site no ar");
  });
  step("07 shortcuts open Activities and Schedule cut to the project", () => {
    press(need("open-in-activities")); delay(1.2); const activities = win().title();
    const projectChip = of(win(), "AXMenuButton").map(name).find(n => n.includes("Projeto")) || "";
    menu("Ir", "Projetos"); press(need("open-in-schedule")); delay(1.2); const schedule = win().title();
    menu("Ir", "Projetos"); delay(0.8);
    return "activities=" + activities + " chip=" + projectChip + " schedule=" + schedule + " back=" + win().title();
  });
  step("08 risks tab: new risk and its place in the matrix", () => {
    press(radio("Riscos")); delay(1.0);
    pick("Novo registro", "Risco"); fill(need("risk-title"), "Dominio expira"); 
    const pops = selects(sheet()); // kind, probability, impact, ...
    press(pops[1]); delay(0.6); options(pops[1])[2].click(); delay(0.5);
    press(pops[2]); delay(0.6); options(pops[2])[5].click(); delay(0.5);
    press(inSheet("Salvar")); delay(1.2);
    const cells = all(win()).filter(e => ident(e).startsWith("matrix-")).map(e => ident(e) + "=" + (val(e) || desc(e))).filter(t => !/=$|=0$/.test(t));
    return "listed=" + (need("risk-Dominio expira") !== undefined) + " cells=" + cells.join(",");
  });
  step("09 risk opens, scale opens, both cancel", () => {
    press(need("risk-Dominio expira")); delay(0.9); const risk = sheet() !== null; se.keyCode(53); delay(0.8);
    press(need("edit-scale")); delay(0.9); const scale = sheet() !== null; se.keyCode(53); delay(0.8);
    return "risk sheet=" + risk + " scale sheet=" + scale + " closed=" + (sheet() === null);
  });
  step("10 files tab: import a copy through the open panel", () => {
    press(radio("Arquivos")); delay(1.0);
    press(need("add-files")); delay(1.5);
    se.keystroke("g", { using: ["command down", "shift down"] }); delay(0.8); type(sample); enter(); delay(0.6); enter(); delay(1.5);
    const choice = inSheet("Copiar para a biblioteca"); if (choice) { press(choice); delay(1.5); }
    return "choice asked=" + (choice !== undefined) + " listed=" + (need("file-pos-smoke-briefing.md") !== undefined) + " state=" + val(need("file-pos-smoke-briefing.md"));
  });
  step("11 Quick Look opens and closes", () => {
    const before = proc.windows().length; press(need("preview-pos-smoke-briefing.md")); delay(1.5); const during = proc.windows().length;
    se.keyCode(53); delay(1.0); return "windows " + before + " -> " + during + " -> " + proc.windows().length;
  });
  step("12 search finds the file and cites where", () => {
    const f = of(win(), "AXTextField").find(e => desc(e).includes("busca")) || of(win(), "AXTextField")[0];
    fill(f, "agendamento"); delay(1.5);
    const hit = all(win()).find(e => ident(e).startsWith("search-hit-"));
    // The hit is one button: its texts, citation included, are its label, not separate static texts.
    const label = hit ? axLabel(hit) : ""; const cite = /seção|linha/.test(label) ? label : "";
    const hitId = hit ? ident(hit) : "none"; if (hit) { press(hit); delay(1.2); }
    return "hit=" + hitId + " citation=" + cite + " back on files=" + (byId("file-pos-smoke-briefing.md") !== undefined);
  });
  step("13 file menu: rename sheet, remove asks first", () => {
    pick("Ações para pos-smoke-briefing.md", "Nome, pasta"); const edit = sheet() !== null; se.keyCode(53); delay(0.8);
    pick("Ações para pos-smoke-briefing.md", "Remover"); const s = sheet(); const message = s ? texts(s).join(" ").slice(0, 80) : "NO DIALOG";
    if (s) { press(inSheet("Cancelar")); delay(0.8); }
    return "edit sheet=" + edit + " confirm=" + message + " kept=" + (byId("file-pos-smoke-briefing.md") !== undefined);
  });
  step("14 notes: write, read, save, delete", () => {
    press(radio("Notas")); delay(1.0); press(need("new-note")); delay(1.0);
    fill(need("note-title"), "Decisoes"); const body = need("note-body"); body.focused = true; delay(0.3); type("## Hospedagem\nFica no provedor atual.");
    press(need("save-note")); delay(0.8); press(radio("Ler")); delay(0.8); const reading = has("Hospedagem");
    press(radio("Escrever")); delay(0.6);
    press(need("delete-note")); delay(0.8); const deleted = !has("Decisoes");
    undo(); return "read view=" + reading + " deleted=" + deleted + " undone=" + has("Decisoes");
  });
  step("15 export sheet opens and cancels", () => {
    pick("Ações do projeto", "Exportar"); const s = sheet(); const t = s ? texts(s).slice(0, 2).join(" | ") : "NO SHEET";
    if (s) { press(inSheet("Cancelar")); delay(0.8); } return t + " closed=" + (sheet() === null);
  });
  step("16 back to the portfolio, state filter and its way back", () => {
    press(radio("Visão geral")); delay(0.6); press(need("back-to-portfolio")); delay(1.0);
    const card = need("project-card-Site da clinica") !== undefined;
    pick("Estado", "Ativo"); const hidden = need("show-all-states") !== undefined;
    press(need("show-all-states")); delay(0.9);
    return "card=" + card + " filtered out=" + hidden + " restored=" + (need("project-card-Site da clinica") !== undefined);
  });
  step("17 a project from a template starts with its deliverables", () => {
    press(need("new-project")); delay(0.9); fill(need("project-name"), "App de estudos");
    const template = selects(sheet()).pop(); press(template); delay(0.6);
    option(template, "Software").click(); delay(0.6);
    press(inSheet("Criar")); delay(1.2);
    return "deliverables=" + all(win()).filter(e => ident(e).startsWith("deliverable-")).length;
  });
  step("18 a card opens the project", () => {
    press(need("back-to-portfolio")); delay(0.9); press(need("project-card-Site da clinica")); delay(1.0);
    return "title shown=" + has("Site da clinica") + " back button=" + (byId("back-to-portfolio") !== undefined);
  });
  // Not run on the real app yet.
  step("19 rewriting the scope shows a scope change signal", () => {
    press(radio("Visão geral")); delay(0.6);
    const edit = text => {
      pick("Ações do projeto", "Editar projeto"); const s = sheet();
      const field = all(s).find(e => ident(e) === "project-scope-included");
      if (!field) { se.keyCode(53); delay(0.8); return false; }
      fill(field, text); press(inSheet("Salvar")); delay(1.0); return true;
    };
    const found = edit("Cinco paginas") && edit("Seis paginas e blog");
    return "scope field=" + found + " signal=" + has("Mudança de escopo");
  });
  // Not run on the real app yet. Nothing is fetched: the link is only kept and shown.
  step("20 a web link goes into the hub; a file address is refused", () => {
    press(radio("Arquivos")); delay(0.8);
    fill(need("new-project-link"), "example.com/guia"); press(need("add-project-link")); delay(1.0);
    const kept = has("https://example.com/guia");
    fill(need("new-project-link"), "file:///etc/hosts"); press(need("add-project-link")); delay(1.0);
    const refused = has("http ou https"); if (refused) { se.keyCode(36); delay(0.8); }
    return "kept=" + kept + " refused=" + refused;
  });
  // Not run on the real app yet. The panel is only opened and cancelled: no folder is chosen.
  step("21 the file picker also takes a Finder folder", () => {
    press(need("add-files")); delay(1.2); const panel = sheet() !== null || proc.windows().length > 1;
    se.keyCode(53); delay(0.8);
    return "picker opened=" + panel + " closed=" + (sheet() === null);
  });
  // Not run on the real app yet. With Clients on and no client linked, Share is disabled.
  step("22 the overview lists the assistant's proposals; the actions menu has Compartilhar", () => {
    press(radio("Visão geral")); delay(0.8);
    const proposals = byId("project-proposals") !== undefined;
    const b = menuButton("Ações do projeto"); press(b); delay(0.7);
    const share = b.menus[0].menuItems().find(m => (m.title() || "").startsWith("Compartilhar"));
    const state = share ? share.title() + " enabled=" + share.enabled() : "absent (Clientes off)";
    se.keyCode(53); delay(0.6);
    return "proposals block=" + proposals + " share=" + state;
  });
  return log.join("\n");
}
