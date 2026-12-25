import AppKit
import QuickLook
import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Files

/// The library of a project: logical folders, each file as a copy the app manages or a link to an original.
struct ProjectFiles: View {
    let model: ProjectsModel
    let detail: ProjectDetail
    let open: (ProjectsSheet) -> Void
    @State private var isPicking = false
    /// Files picked or dropped, waiting for the person to choose copy or link.
    @State private var pending: [URL] = []
    @State private var removing: ProjectFile?
    @State private var preview: URL?
    /// The linked original being previewed, kept readable while Quick Look shows it.
    @State private var scopedPreview: URL?
    @State private var isTargeted = false

    private var project: Project { detail.project }
    private var isEmpty: Bool { detail.files.files.isEmpty && detail.files.folders.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Spacing.s) {
                Button(L("Adicionar arquivos ou pasta…")) { isPicking = true }
                    .accessibilityIdentifier("add-files")
                    .help(
                        L("Escolher arquivos ou uma pasta do Finder. Também dá para arrastar do Finder para esta área.")
                    )
                Button(L("Reler arquivos")) { model.reindex(project.id) }
                    .accessibilityIdentifier("reindex-files")
                    .help(L("Ler de novo os arquivos, para a busca usar o texto atual dos originais"))
                    .disabled(isEmpty)
                Spacer(minLength: 0)
            }
            .controlSize(.small)
            .padding(.horizontal, Spacing.l)
            .padding(.vertical, Spacing.m)
            if !detail.unindexedFiles.isEmpty {
                InlineNotice(unindexedNotice, systemImage: "magnifyingglass")
                    .padding(.horizontal, Spacing.l)
                    .padding(.bottom, Spacing.m)
            }
            ProjectLinks(model: model, detail: detail)
                .padding(.horizontal, Spacing.l)
                .padding(.bottom, Spacing.m)
            ForEach(detail.folderLinks) { folder in
                HStack(spacing: Spacing.s) {
                    Image(systemName: "folder.badge.gearshape").foregroundStyle(.szSecondary)
                        .accessibilityHidden(true)
                    Text(L("Pasta do Finder seguida: {1}", folder.name)).font(.szBody)
                    Text(folder.originPath).font(.szMeta).foregroundStyle(.szSecondary).lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: Spacing.s)
                    Button(L("Deixar de seguir")) { model.unlinkFolder(folder.id) }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                        .help(L("Tira da biblioteca os arquivos desta pasta. A pasta e os arquivos ficam onde estão."))
                        .accessibilityLabel(L("Deixar de seguir a pasta {1}", folder.name))
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("folder-link-\(folder.name)")
                .padding(.horizontal, Spacing.l)
                .padding(.bottom, Spacing.s)
            }
            Divider()
            if isEmpty {
                ContentUnavailableView {
                    Label(L("Nenhum arquivo"), systemImage: "tray")
                } description: {
                    Text(
                        L(
                            "Arraste arquivos do Finder ou use Adicionar arquivos. Você escolhe entre copiar para a biblioteca ou vincular o original, que nunca é movido nem apagado."
                        )
                    )
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        FolderRows(folder: detail.files, depth: 0, row: row)
                    }
                    .padding(.horizontal, Spacing.l)
                    .padding(.vertical, Spacing.s)
                }
            }
        }
        // The whole area takes drops, and the controls stay at the top when the list is empty.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(isTargeted ? AnyShapeStyle(.tint.opacity(0.08)) : AnyShapeStyle(.clear))
        .motion(Motion.feedback, value: isTargeted)
        .dropDestination(for: URL.self) { urls, _ in
            pending = urls.filter(\.isFileURL)
            return !pending.isEmpty
        } isTargeted: {
            isTargeted = $0
        }
        .fileImporter(isPresented: $isPicking, allowedContentTypes: [.item, .folder], allowsMultipleSelection: true) {
            result in
            switch result {
            case .success(let urls): pending = urls
            case .failure(let error): model.errorMessage = error.localizedDescription
            }
        }
        .confirmationDialog(
            pending.count == 1
                ? L("Como adicionar este arquivo?") : L("Como adicionar estes {1} arquivos?", pending.count),
            isPresented: .constant(!pending.isEmpty)
        ) {
            Button(L("Copiar para a biblioteca")) { add(.managedCopy) }
            Button(L("Vincular ao original")) { add(.linkedOriginal) }
            Button(L("Cancelar"), role: .cancel) { pending = [] }
        } message: {
            Text(
                L(
                    "A cópia fica guardada com o app e o original não é tocado. O vínculo lê o original onde ele está; se ele for movido ou apagado, a entrada fica marcada como fora de alcance. Uma pasta é sempre vinculada: os arquivos dela entram, e os novos entram ao reler."
                )
            )
        }
        .confirmationDialog(
            L("Remover da biblioteca?"), isPresented: .constant(removing != nil), presenting: removing
        ) { file in
            Button(L("Remover"), role: .destructive) {
                model.removeFile(file.id)
                removing = nil
            }
            Button(L("Cancelar"), role: .cancel) { removing = nil }
        } message: { file in
            Text(
                file.mode == .managedCopy
                    ? L(
                        "A cópia de \"{1}\" guardada pelo app será apagada do disco. Isso não pode ser desfeito. O arquivo de onde ela veio não é tocado.",
                        file.name)
                    : L("Só o vínculo de \"{1}\" sai da biblioteca. O original fica onde está.", file.name))
        }
        .quickLookPreview($preview)
        .onChange(of: preview) { _, new in
            // Quick Look closed: the linked original no longer needs to stay readable.
            if new == nil, let url = scopedPreview {
                url.stopAccessingSecurityScopedResource()
                scopedPreview = nil
            }
        }
    }

    private var unindexedNotice: String {
        let count = detail.unindexedFiles.count
        let names = detail.unindexedFiles.prefix(3).map(\.name).joined(separator: ", ")
        return count == 1
            ? L("1 arquivo fica fora da busca: {1}.", names)
            : L(
                "{1} arquivos ficam fora da busca: {2}{3}. O motivo aparece em cada um.", count, names,
                count > 3 ? L(" e outros") : "")
    }

    private func add(_ mode: ProjectFile.Mode) {
        let urls = pending
        pending = []
        model.importFiles(urls, mode: mode, into: project.id)
    }

    private func row(_ file: ProjectFile) -> AnyView {
        AnyView(
            FileRow(
                model: model, file: file,
                preview: { show(file) },
                reveal: { model.open(file) { NSWorkspace.shared.activateFileViewerSelecting([$0]) } },
                openExternally: { model.open(file) { NSWorkspace.shared.open($0) } },
                edit: { open(.file(file)) },
                remove: { removing = file }))
    }

    private func show(_ file: ProjectFile) {
        model.open(file) { url in
            // The grant of a linked original ends with this closure; Quick Look reads after it.
            if file.mode == .linkedOriginal, url.startAccessingSecurityScopedResource() { scopedPreview = url }
            preview = url
        }
    }
}

/// Web addresses of the hub. They open in the browser; the app never fetches them.
private struct ProjectLinks: View {
    let model: ProjectsModel
    let detail: ProjectDetail
    @State private var address = ""

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Text(L("Links")).font(.szSection).accessibilityAddTraits(.isHeader)
            ForEach(detail.links) { link in
                HStack(spacing: Spacing.s) {
                    Image(systemName: "link").foregroundStyle(.szSecondary).accessibilityHidden(true)
                    if let url = URL(string: link.url) {
                        Link(link.displayTitle, destination: url)
                            .help(link.url)
                            .accessibilityIdentifier("project-link-\(link.displayTitle)")
                    }
                    Text(link.url).font(.szMeta).foregroundStyle(.szSecondary).lineLimit(1)
                    Spacer(minLength: Spacing.s)
                    Button(L("Remover")) { model.removeLink(link) }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                        .accessibilityLabel(L("Remover o link {1}", link.displayTitle))
                }
            }
            HStack(spacing: Spacing.s) {
                TextField(L("Endereço, como exemplo.com/pagina"), text: $address)
                    .textFieldStyle(SZInputStyle())
                    .onSubmit(add)
                    .accessibilityIdentifier("new-project-link")
                Button(L("Adicionar link"), action: add)
                    .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityIdentifier("add-project-link")
            }
            .controlSize(.small)
        }
    }

    private func add() {
        if model.addLink(address, to: detail.project.id) { address = "" }
    }
}

/// Folders first, then the files of the folder. Folders exist only as paths on the files.
private struct FolderRows: View {
    let folder: FileFolder
    let depth: Int
    let row: (ProjectFile) -> AnyView

    var body: some View {
        ForEach(folder.folders) { child in
            FolderGroup(folder: child, depth: depth, row: row)
        }
        ForEach(folder.files) { file in
            row(file)
                .padding(.leading, CGFloat(depth) * Spacing.l)
            Divider()
        }
    }
}

private struct FolderGroup: View {
    let folder: FileFolder
    let depth: Int
    let row: (ProjectFile) -> AnyView
    @State private var isExpanded = true

    var body: some View {
        Button {
            isExpanded.toggle()
        } label: {
            HStack(spacing: Spacing.xs) {
                Image(systemName: "chevron.right")
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.szSecondary)
                Label(folder.name, systemImage: "folder").font(.szBody.weight(.medium))
                Spacer(minLength: 0)
            }
            .padding(.vertical, Spacing.xs)
            .padding(.leading, CGFloat(depth) * Spacing.l)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("folder-\(folder.path)")
        .accessibilityLabel(L("Pasta {1}", folder.name))
        .accessibilityValue(isExpanded ? "expandida" : "recolhida")
        .motion(Motion.content, value: isExpanded)
        Divider()
        if isExpanded {
            // Recursion goes through a type-erased child so the view type stays finite.
            AnyView(FolderRows(folder: folder, depth: depth + 1, row: row))
        }
    }
}

private struct FileRow: View {
    let model: ProjectsModel
    let file: ProjectFile
    let preview: () -> Void
    let reveal: () -> Void
    let openExternally: () -> Void
    let edit: () -> Void
    let remove: () -> Void

    var body: some View {
        HStack(spacing: Spacing.s) {
            Image(systemName: file.format.systemImage)
                .foregroundStyle(.szSecondary)
                .frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(file.name).font(.szBody).lineLimit(1)
                Text(caption).font(.szMeta).foregroundStyle(.szSecondary).lineLimit(2)
            }
            Spacer(minLength: Spacing.s)
            if file.indexStatus == .unavailable {
                // The caption says it in words; the icon only draws the eye to the row.
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .help(file.indexStatus.title)
                    .accessibilityHidden(true)
            }
            Button(L("Pré-visualizar"), action: preview)
                .controlSize(.small)
                .accessibilityIdentifier("preview-\(file.name)")
            Menu {
                actions
            } label: {
                Label(L("Ações para {1}", file.name), systemImage: "ellipsis.circle")
            }
            .labelStyle(.iconOnly)
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(L("Ações para {1}", file.name))
        }
        .padding(.vertical, Spacing.xs)
        .contextMenu { actions }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("file-\(file.name)")
        .accessibilityValue(caption)
    }

    /// Mode, size, whether search can cite it, and where it came from.
    private var caption: String {
        var parts = [file.mode.title]
        if let size = file.byteSize {
            parts.append(Int64(size).formatted(.byteCount(style: .file)))
        }
        parts.append(
            file.indexStatus == .indexed
                ? L("na busca, leitura {1}", file.revision) : file.indexStatus.title.lowercased())
        if !file.tags.isEmpty { parts.append(L("tags: {1}", file.tags.joined(separator: ", "))) }
        if file.mode == .linkedOriginal { parts.append(L("origem: {1}", file.originPath)) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var actions: some View {
        Button(L("Pré-visualizar"), action: preview)
        Button(L("Abrir no app padrão"), action: openExternally)
        Button(L("Mostrar no Finder"), action: reveal)
        Divider()
        Button(L("Nome, pasta e tags…"), action: edit)
        Button(L("Remover da biblioteca…"), action: remove)
    }
}

// MARK: - Notes

/// Markdown notes of the project: a list, and the note open for writing or reading.
struct ProjectNotes: View {
    let model: ProjectsModel
    let detail: ProjectDetail
    @State private var selection: ProjectNote.ID?
    @State private var draft: ProjectNote?
    @State private var isReading = false

    private var stored: ProjectNote? { detail.notes.first { $0.id == draft?.id } }
    private var isDirty: Bool { draft.map { $0.title != stored?.title || $0.body != stored?.body } ?? false }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Button(L("Nova nota"), action: create)
                    .controlSize(.small)
                    .accessibilityIdentifier("new-note")
                    .padding(Spacing.m)
                Divider()
                if detail.notes.isEmpty {
                    Text(L("Nenhuma nota neste projeto."))
                        .font(.szMeta)
                        .foregroundStyle(.szSecondary)
                        .padding(Spacing.m)
                    Spacer(minLength: 0)
                } else {
                    List(detail.notes, selection: $selection) { note in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(note.title.isEmpty ? L("Sem título") : note.title).font(.szBody).lineLimit(1)
                            Text(note.updatedAt, format: .dateTime.day().month(.abbreviated).hour().minute())
                                .font(.szMeta)
                                .foregroundStyle(.szSecondary)
                        }
                        .tag(note.id)
                    }
                    .listStyle(.plain)
                }
            }
            .frame(width: 220)
            Divider()
            editor
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { if selection == nil { selection = detail.notes.first?.id } }
        .onChange(of: selection) { old, new in
            // Leaving a note with changes saves them; nothing typed is dropped.
            if old != new { saveIfDirty() }
            draft = detail.notes.first { $0.id == new }
        }
        .onChange(of: detail.notes) {
            // Undo or a change elsewhere: show the stored text unless the person has unsaved changes.
            if !isDirty { draft = detail.notes.first { $0.id == selection } }
        }
        .onDisappear(perform: saveIfDirty)
    }

    @ViewBuilder
    private var editor: some View {
        if let shown = draft {
            // Not Binding($draft): Excluir sets draft to nil while the focused editor still reads the binding,
            // and the unwrapping binding traps on nil. This one keeps the last note and never revives a deleted one.
            let note = Binding(get: { draft ?? shown }, set: { new in if draft != nil { draft = new } })
            VStack(alignment: .leading, spacing: Spacing.s) {
                HStack(spacing: Spacing.s) {
                    TextField(L("Título da nota"), text: note.title)
                        .textFieldStyle(.plain)
                        .font(.szSection)
                        .accessibilityIdentifier("note-title")
                    SZSegments(L("Modo"), values: [false, true], selection: $isReading) {
                        $0 ? L("Ler") : L("Escrever")
                    }
                    .labelsHidden()
                    .fixedSize()
                    Button(L("Salvar"), action: saveIfDirty)
                        .keyboardShortcut("s")
                        .disabled(!isDirty)
                        .accessibilityIdentifier("save-note")
                    Button(L("Excluir")) {
                        guard let id = draft?.id else { return }
                        draft = nil
                        selection = nil
                        model.deleteNote(id)
                    }
                    .accessibilityIdentifier("delete-note")
                    .help(L("Excluir a nota. Dá para desfazer com ⌘Z."))
                }
                .controlSize(.small)
                if isReading {
                    ScrollView {
                        MarkdownText(text: note.wrappedValue.body)
                            .frame(maxWidth: 680, alignment: .leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    TextEditor(text: note.body)
                        .font(.system(size: 14, design: .monospaced))
                        .scrollContentBackground(.hidden)
                        .accessibilityLabel(L("Texto da nota em Markdown"))
                        .accessibilityIdentifier("note-body")
                }
                Text(
                    isDirty
                        ? L("Alterações não salvas. Elas são salvas ao trocar de nota ou sair desta área.")
                        : L("Markdown. Notas entram na busca com a seção onde o texto está.")
                )
                .font(.szMeta)
                .foregroundStyle(.szSecondary)
            }
            .padding(Spacing.l)
        } else {
            ContentUnavailableView {
                Label(detail.notes.isEmpty ? L("Sem notas") : L("Escolha uma nota"), systemImage: "note.text")
            } description: {
                Text(L("Notas guardam objetivo, decisões e contexto do projeto em Markdown."))
            } actions: {
                if detail.notes.isEmpty { Button(L("Nova nota"), action: create) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func create() {
        saveIfDirty()
        var note = model.draftNote(for: detail.project.id)
        note.title = L("Nova nota")
        if model.save(note) {
            selection = note.id
            isReading = false
        }
    }

    private func saveIfDirty() {
        guard isDirty, var note = draft, let stored else { return }
        // Only title and text are this editor's; the version is the stored one.
        note.version = stored.version
        model.save(note)
    }
}

/// Headings, list items and paragraphs of a note, drawn for reading. Inline marks use the system parser.
private struct MarkdownText: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            let blocks = MarkdownBlock.blocks(of: text)
            if blocks.isEmpty {
                Text(L("Nota vazia.")).font(.szBody).foregroundStyle(.szSecondary)
            }
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .heading(let level, let text):
                    Text(inline(text))
                        .font(level == 1 ? .szPageTitle : level == 2 ? .szSection : .szBody.weight(.semibold))
                        .padding(.top, level == 1 ? Spacing.s : 0)
                        .accessibilityAddTraits(.isHeader)
                case .bullet(let text):
                    HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
                        Text(verbatim: "•").accessibilityHidden(true)
                        Text(inline(text))
                    }
                    .font(.szBody)
                case .paragraph(let text):
                    Text(inline(text)).font(.szBody)
                }
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func inline(_ text: String) -> AttributedString {
        (try? AttributedString(
            markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }
}
