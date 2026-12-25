import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI

/// "No seu radar" on the Home: a few new items with source, dates and the reason they are here.
struct RadarCard: View {
    let model: RadarModel
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            HStack(alignment: .firstTextBaseline) {
                Text(L("No seu radar"))
                    .font(.szSection)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if model.isCollecting {
                    ProgressView().controlSize(.small).accessibilityLabel(L("Coletando"))
                } else if model.status != .needsSetup, model.status != .paused {
                    Button(L("Atualizar")) { Task { await model.collect() } }
                        .buttonStyle(.borderless)
                        // The borderless default measured 3.9:1 on the card in light mode.
                        .foregroundStyle(.szSecondary)
                        .accessibilityIdentifier("radar-refresh")
                }
            }
            switch model.status {
            case .needsSetup:
                Text(
                    L("Escolha temas e fontes RSS ou Atom em Configurações, na aba Radar. Nada é coletado antes disso.")
                )
                .foregroundStyle(.szSecondary)
                SettingsLink { Text(L("Abrir Configurações")) }
                    .accessibilityIdentifier("radar-setup")
            case .paused:
                Text(L("Radar pausado. Nenhuma fonte é consultada até você retomar em Configurações."))
                    .foregroundStyle(.szSecondary)
            case .noNews:
                Text(L("Sem novidades nos seus temas desde a última coleta."))
                    .foregroundStyle(.szSecondary)
            case .ready:
                VStack(spacing: Spacing.s) {
                    ForEach(model.fresh) { item in RadarRow(model: model, item: item) }
                }
                .motion(Motion.content, value: model.fresh.map(\.id))
            }
            ForEach(model.unavailable) { source in
                Label("\(source.title): \(source.lastError ?? "")", systemImage: "exclamationmark.triangle")
                    .font(.szMeta)
                    .foregroundStyle(.szSecondary)
            }
            if let last = model.lastCollection, model.status != .needsSetup {
                Text(L("Última coleta {1}", last.formatted(.relative(presentation: .named))))
                    .font(.szMeta)
                    .foregroundStyle(.szSecondary)
            }
        }
        .padding(Spacing.l)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(.quaternary.opacity(0.35), in: .rect(cornerRadius: Radius.panel))
    }
}

private struct RadarRow: View {
    let model: RadarModel
    let item: RadarItem
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Button {
                open()
            } label: {
                Text(item.title).font(.szBody).fontWeight(.medium).multilineTextAlignment(.leading)
            }
            .buttonStyle(.plain)
            .help(L("Abrir o original no navegador"))
            .accessibilityHint(L("Abre o original no navegador"))
            if !item.summary.isEmpty {
                Text(item.summary).font(.szMeta).foregroundStyle(.szSecondary).lineLimit(2)
            }
            Text(attribution).font(.szMeta).foregroundStyle(.szSecondary)
            Text(L("Combina com {1}", item.themes.joined(separator: ", ")))
                .font(.szMeta)
                .foregroundStyle(.szSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Spacing.s)
        .background(.background, in: .rect(cornerRadius: Radius.card))
        .overlay { RoundedRectangle(cornerRadius: Radius.card).strokeBorder(.separator) }
        .contextMenu { actions }
        .accessibilityElement(children: .combine)
        .accessibilityActions {
            actions
            // A submenu is not an accessibility action, so each project is one.
            ForEach(model.noteProjects) { project in
                Button(L("Criar nota em {1}", project.name)) { model.createNote(from: item, in: project) }
            }
        }
        .overlay(alignment: .topTrailing) {
            Menu {
                actions
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .padding(Spacing.xs)
            .accessibilityLabel(L("Ações para {1}", item.title))
        }
    }

    @ViewBuilder
    private var actions: some View {
        Button(L("Abrir o original")) { open() }
        Button(item.state == .saved ? L("Tirar dos salvos") : L("Salvar")) {
            model.setState(item.state == .saved ? .new : .saved, of: item)
        }
        Button(L("Marcar como lido")) { model.setState(.read, of: item) }
        Button(L("Criar tarefa")) { model.createTask(from: item) }
        Menu(L("Criar nota em")) {
            ForEach(model.noteProjects) { project in
                Button(project.name) { model.createNote(from: item, in: project) }
            }
        }
        .disabled(model.noteProjects.isEmpty)
        Button(L("Dispensar")) { model.setState(.dismissed, of: item) }
    }

    /// Source, its kind, publication date and when it was collected.
    private var attribution: String {
        let source = model.source(of: item)
        var parts = [source?.title ?? L("Fonte removida")]
        if item.isOpinion || source?.kind == .opinion {
            parts.append(L("Opinião"))
        } else if let kind = source?.kind {
            parts.append(kind == .primary ? L("Fonte primária") : L("Fonte secundária"))
        }
        if let published = item.publishedAt {
            parts.append(L("publicado em {1}", published.formatted(date: .abbreviated, time: .omitted)))
        }
        parts.append(L("coletado em {1}", item.collectedAt.formatted(date: .abbreviated, time: .omitted)))
        return parts.joined(separator: " · ")
    }

    private func open() {
        guard let url = URL(string: item.url), ["http", "https"].contains(url.scheme) else { return }
        openURL(url)
        if item.state == .new { model.setState(.read, of: item) }
    }
}

/// Settings > Radar: themes, excluded words, frequency, pause, sources and history.
struct RadarSettings: View {
    let model: RadarModel
    @State private var newTitle = ""
    @State private var newURL = ""
    @State private var themes = ""
    @State private var excluded = ""
    @State private var isConfirmingClear = false

    var body: some View {
        Form {
            Section {
                SZField(L("Temas"), text: $themes, prompt: L("IA local, design, engenharia de software"))
                    .onSubmit { commitWords() }
                    .accessibilityIdentifier("radar-themes")
                SZField(L("Palavras excluídas"), text: $excluded, prompt: L("Opcional"))
                    .onSubmit { commitWords() }
                    .accessibilityIdentifier("radar-excluded")
                SZSelect(
                    L("Coleta"), selection: binding(\.frequencyHours),
                    value: Self.frequencies.first { $0.hours == model.preferences.frequencyHours }?.name
                        ?? L("A cada {1} horas", model.preferences.frequencyHours)
                ) {
                    ForEach(Self.frequencies, id: \.hours) { Text($0.name).tag($0.hours) }
                }
                SZStepper(
                    L("Itens por tema"), value: binding(\.perTheme), in: 1...10,
                    shown: "\(model.preferences.perTheme)")
                LabeledContent(L("Idiomas")) {
                    HStack(spacing: Spacing.l) {
                        ForEach(Self.languages, id: \.code) { language in
                            Toggle(language.name, isOn: languageBinding(language.code))
                        }
                    }
                    .toggleStyle(SZCheckboxStyle())
                }
                Toggle(L("Pausar o radar"), isOn: binding(\.isPaused))
            } header: {
                Text(L("Interesses"))
            } footer: {
                Group {
                    Text(
                        L(
                            "Separe temas e palavras por vírgula. Sem temas, o radar não mostra nada. Sem idioma marcado, vale qualquer um; item de idioma desconhecido sempre entra."
                        )
                    )
                }
                .foregroundStyle(.szSecondary)
            }

            Section {
                ForEach(model.sources) { source in
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        HStack {
                            Text(source.title).fontWeight(.medium)
                            Spacer()
                            Button {
                                model.remove(source)
                            } label: {
                                Label(L("Remover {1}", source.title), systemImage: "minus.circle")
                            }
                            .buttonStyle(SZIconButtonStyle())
                            .help(L("Remove a fonte e o que foi coletado dela"))
                        }
                        Text(source.url).font(.szMeta).foregroundStyle(.szSecondary).lineLimit(1)
                        if let error = source.lastError {
                            Text(error).font(.szMeta).foregroundStyle(.szSecondary)
                        }
                        HStack(spacing: Spacing.l) {
                            Toggle(L("Preferida"), isOn: sourceBinding(source, \.isPreferred))
                                .accessibilityLabel(L("{1}, preferida", source.title))
                            Toggle(L("Pausada"), isOn: sourceBinding(source, \.isPaused))
                                .accessibilityLabel(L("{1}, pausada", source.title))
                        }
                        .toggleStyle(SZCheckboxStyle())
                        SZSelect(
                            L("Tipo"), selection: sourceBinding(source, \.kind), value: Self.title(of: source.kind)
                        ) {
                            ForEach([nil, .primary, .secondary, .opinion] as [FeedSource.Kind?], id: \.self) {
                                Text(Self.title(of: $0)).tag($0)
                            }
                        }
                        .accessibilityLabel(L("{1}, tipo", source.title))
                    }
                }
                SZField(L("Nome"), text: $newTitle, prompt: L("Opcional"))
                SZField(L("Endereço do feed"), text: $newURL, prompt: "https://exemplo.com/feed.xml")
                    .accessibilityIdentifier("radar-source-url")
                Button(L("Adicionar fonte")) {
                    if model.addSource(title: newTitle, url: newURL) {
                        newTitle = ""
                        newURL = ""
                    }
                }
                .disabled(newURL.trimmingCharacters(in: .whitespaces).isEmpty)
                .accessibilityIdentifier("radar-source-add")
            } header: {
                Text(L("Fontes"))
            } footer: {
                Group {
                    Text(
                        (model.errorMessage.map { $0 + "\n" } ?? "")
                            + L(
                                "Prefira fontes oficiais e primárias. Cada coleta faz uma requisição por fonte e guarda só título, link e um trecho curto."
                            )
                    )
                }
                .foregroundStyle(.szSecondary)
            }

            Section {
                Button(L("Apagar histórico do radar"), role: .destructive) { isConfirmingClear = true }
            } footer: {
                Group { Text(L("Remove todos os itens coletados, inclusive os salvos. Fontes e temas ficam.")) }
                    .foregroundStyle(.szSecondary)
            }
        }
        .szPane()
        .onAppear {
            themes = model.preferences.themes.joined(separator: ", ")
            excluded = model.preferences.excludedWords.joined(separator: ", ")
        }
        .onDisappear { commitWords() }
        .szDialog(L("Apagar o histórico do radar?"), isPresented: $isConfirmingClear) {
            SZChoice(L("Cancelar"), role: .cancel)
            SZChoice(L("Apagar"), role: .destructive) { model.clearHistory() }
        } message: {
            Text(L("Remove todos os itens coletados, inclusive os salvos. Fontes e temas ficam."))
        }
    }

    private func commitWords() {
        var preferences = model.preferences
        preferences.themes = Self.words(themes)
        preferences.excludedWords = Self.words(excluded)
        model.preferences = preferences
    }

    private static let frequencies = [
        (hours: 12, name: L("A cada 12 horas")), (hours: 24, name: L("Diária")), (hours: 48, name: L("A cada 2 dias")),
        (hours: 168, name: L("Semanal")),
    ]

    private static func title(of kind: FeedSource.Kind?) -> String {
        switch kind {
        case nil: L("Não informado")
        case .primary: L("Primária")
        case .secondary: L("Secundária")
        case .opinion: L("Opinião")
        }
    }

    /// Offered languages.
    static let languages = [
        (code: "pt", name: L("Português")), (code: "en", name: L("Inglês")), (code: "es", name: L("Espanhol")),
    ]

    private func languageBinding(_ code: String) -> Binding<Bool> {
        Binding(
            get: { model.preferences.languages.contains(code) },
            set: { isOn in
                var languages = model.preferences.languages.filter { $0 != code }
                if isOn { languages.append(code) }
                model.preferences.languages = languages
            })
    }

    static func words(_ text: String) -> [String] {
        text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private func binding<T>(_ keyPath: WritableKeyPath<RadarPreferences, T>) -> Binding<T> {
        Binding(get: { model.preferences[keyPath: keyPath] }, set: { model.preferences[keyPath: keyPath] = $0 })
    }

    private func sourceBinding<T>(_ source: FeedSource, _ keyPath: WritableKeyPath<FeedSource, T>) -> Binding<T> {
        Binding(
            get: { source[keyPath: keyPath] },
            set: { value in
                var changed = source
                changed[keyPath: keyPath] = value
                model.update(changed)
            })
    }
}
