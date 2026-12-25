import AppKit
import ShizumiDesign
import ShizumiLocalization
import ShizumiStore
import SwiftUI

/// Back up and restore, export everything, or erase everything, with what stays elsewhere said plainly
///.
struct PrivacySettings: View {
    /// What the folder picker is choosing a folder for. One picker per view: SwiftUI keeps only one.
    private enum Picking { case export, backup, restore }

    @Environment(AppModel.self) private var model
    @State private var counts: [String: Int] = [:]
    @State private var picking: Picking?
    @State private var exported: URL?
    @State private var backedUp: URL?
    @State private var restoring: BackupSummary?
    @State private var safetyCopy: URL?
    @State private var isConfirmingErase = false
    @State private var isErased = false

    private var total: Int { counts.values.reduce(0, +) }

    var body: some View {
        Form {
            Section {
                LabeledContent(L("Registros guardados neste Mac"), value: total.formatted())
                Button(L("Fazer cópia…")) { picking = .backup }
                    .accessibilityIdentifier("privacy-backup")
                if let backedUp {
                    LabeledContent(L("Cópia em"), value: backedUp.lastPathComponent)
                    Button(L("Mostrar no Finder")) { NSWorkspace.shared.activateFileViewerSelecting([backedUp]) }
                }
                Button(L("Restaurar de uma cópia…")) { picking = .restore }
                    .accessibilityIdentifier("privacy-restore")
            } header: {
                Text(L("Cópia de segurança"))
            } footer: {
                Group {
                    Text(
                        L(
                            "A cópia é uma pasta com o banco e os arquivos que o app guarda. Restaurar substitui tudo deste Mac pelo que está na cópia, depois de guardar uma cópia do que há agora. Chaves e tokens ficam nas Chaves do macOS e não mudam."
                        )
                    )
                }
                .foregroundStyle(.szSecondary)
            }
            Section {
                Button(L("Exportar tudo…")) { picking = .export }
                    .accessibilityIdentifier("privacy-export")
                if let exported {
                    LabeledContent(L("Exportado em"), value: exported.lastPathComponent)
                    Button(L("Mostrar no Finder")) { NSWorkspace.shared.activateFileViewerSelecting([exported]) }
                }
            } header: {
                Text(L("Exportar"))
            } footer: {
                Group {
                    Text(
                        L(
                            "Uma pasta nova com a cópia do banco, cada tabela em JSON, os arquivos que o app guarda e um LEIA-ME. Chaves e tokens nunca saem das Chaves do macOS."
                        )
                    )
                }
                .foregroundStyle(.szSecondary)
            }
            Section {
                Button(L("Apagar tudo deste Mac…"), role: .destructive) { isConfirmingErase = true }
                    .accessibilityIdentifier("privacy-erase")
            } header: {
                Text(L("Apagar"))
            } footer: {
                Group {
                    Text(
                        L(
                            "Apaga tarefas, projetos, financeiro, conversas, memória do assistente, histórico, índices de busca e arquivos guardados, e as chaves do GitHub, do portal e do modelo remoto. Não alcança cópias do Time Machine, exportações já feitas, o que foi publicado no portal (retire antes) nem o que provedores externos guardam pelas regras deles."
                        )
                    )
                }
                .foregroundStyle(.szSecondary)
            }
        }
        .szPane()
        .onAppear { counts = model.ownedRowCounts() }
        .fileImporter(
            isPresented: Binding(get: { picking != nil }, set: { if !$0 { picking = nil } }),
            allowedContentTypes: [.folder]
        ) { result in
            let purpose = picking
            picking = nil
            guard case .success(let folder) = result else { return }
            let scoped = folder.startAccessingSecurityScopedResource()
            defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
            switch purpose {
            case .export: exported = model.exportEverything(into: folder)?.folder
            case .backup: backedUp = model.backupEverything(into: folder)
            case .restore: restoring = model.inspectBackup(at: folder)
            case nil: break
            }
        }
        .szDialog(
            restoring.map(Self.restoreTitle) ?? "",
            isPresented: Binding(
                get: { restoring != nil }, set: { if !$0 { restoring = nil } })
        ) {
            // Read while the dialog is open: closing it clears the choice before the action runs.
            let summary = restoring
            SZChoice(L("Cancelar"), role: .cancel)
            SZChoice(L("Restaurar e substituir"), role: .destructive) { if let summary { restore(summary) } }
                .accessibilityIdentifier("privacy-restore-confirm")
        } message: {
            if let restoring {
                Text(
                    L(
                        "Substitui os {1} registros e os arquivos deste Mac pelos {2} registros e {3} arquivo(s) da cópia. Antes, o que está aqui é guardado em \"Cópias antes de restaurar\", ao lado do banco.",
                        total.formatted(), restoring.total.formatted(), restoring.fileCount)
                )
            }
        }
        .szDialog(
            L("Cópia restaurada"),
            isPresented: Binding(get: { safetyCopy != nil }, set: { if !$0 { safetyCopy = nil } })
        ) {
            // The portal may hold changes newer than the backup; the server is asked what it has.
            if model.clients.isPortalConfigured {
                SZChoice(L("Reconciliar servidor")) {
                    // Only queues what the server lacks; the queue is sent by the usual sync when the app opens.
                    Task {
                        await model.clients.reconcile()
                        NSApp.terminate(nil)
                    }
                }
                .accessibilityIdentifier("privacy-reconcile")
            }
            SZChoice(L("Fechar o app")) { NSApp.terminate(nil) }
        } message: {
            // The screens still hold what they read before; reopening starts from the restored data.
            Text(
                L(
                    "O que havia antes ficou em {1}. O app vai fechar; ao abrir de novo, mostra os dados restaurados.",
                    safetyCopy?.lastPathComponent ?? L("uma cópia"))
                    + (model.clients.isPortalConfigured
                        ? L(
                            " O portal pode ter recebido mudanças depois desta cópia: reconcilie para conferir o que o servidor tem."
                        )
                        : "")
            )
        }
        .szDialog(
            L("Apagar {1} registros e os arquivos deste Mac?", total.formatted()), isPresented: $isConfirmingErase
        ) {
            SZChoice(L("Cancelar"), role: .cancel)
            SZChoice(L("Apagar tudo"), role: .destructive) { isErased = model.eraseEverything() }
        } message: {
            Text(L("Não dá para desfazer. Exporte antes se quiser guardar uma cópia."))
        }
        .szDialog(L("Tudo foi apagado"), isPresented: $isErased) {
            SZChoice(L("Fechar o app")) { NSApp.terminate(nil) }
        } message: {
            // The screens still hold what they read before; reopening starts from the empty database.
            Text(L("O app vai fechar. Ao abrir de novo, começa vazio."))
        }
    }

    private func restore(_ summary: BackupSummary) {
        restoring = nil
        safetyCopy = model.restoreEverything(from: summary.folder)
        counts = model.ownedRowCounts()
    }

    private static func restoreTitle(_ summary: BackupSummary) -> String {
        guard let date = summary.createdAt else { return L("Restaurar esta cópia?") }
        return L("Restaurar a cópia de {1}?", date.formatted(date: .abbreviated, time: .shortened))
    }
}
