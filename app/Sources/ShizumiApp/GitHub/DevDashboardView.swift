import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI

/// Activities > Desenvolvimento: commits, pull requests and reviews of the repositories already
/// read, filtered by account, client, project, repository, branch, author and period. It shows events and
/// the tasks they touch; it never ranks people or turns events into time worked.
struct DevDashboardView: View {
    let model: GitHubModel
    /// Opens a task in the shared inspector.
    let openTask: (TaskItem.ID) -> Void
    @State private var filter = DevDashboardFilter()
    @State private var showsHeatmap = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let dashboard = model.dashboard(filter)
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(L("Desenvolvimento")).font(.szSection)
                Spacer()
                Button(L("Fechar")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("close-dev-dashboard")
            }
            .padding(Spacing.l)
            filters
                .padding(.horizontal, Spacing.l)
                .padding(.bottom, Spacing.m)
            Divider()
            if model.snapshot.repositories.isEmpty {
                ContentUnavailableView(
                    L("Nenhum repositório lido"), systemImage: "point.3.connected.trianglepath.dotted",
                    description: Text(L("Conecte uma conta do GitHub em Configurações > Integrações.")))
            } else {
                Form {
                    if showsHeatmap { heatmap(dashboard) }
                    failures(dashboard)
                    tasks(dashboard)
                    timeline(dashboard)
                }
                .szForm()
            }
        }
        .frame(minWidth: 720, minHeight: 560)
    }

    // MARK: Filters

    private var filters: some View {
        let snapshot = model.snapshot
        let owners = Set(snapshot.repositories.map(DevDashboard.owner(of:))).sorted()
        let clients = snapshot.clientNames.sorted { $0.value.localizedCompare($1.value) == .orderedAscending }
        let branches = Set(snapshot.evidence.flatMap { [$0.branch, $0.baseBranch].compactMap { $0 } }).sorted()
        let authors = Set(snapshot.evidence.compactMap(\.authorLogin)).sorted()
        return FlowLayout(spacing: Spacing.s) {
            picker(L("Conta"), $filter.owner, owners.map { ($0, $0) })
            picker(L("Cliente"), $filter.client, clients.map { ($0.key, $0.value) })
            picker(L("Projeto"), $filter.project, snapshot.projects.map { ($0.id, $0.name) })
            picker(L("Repositório"), $filter.repository, snapshot.repositories.map { ($0.id, $0.fullName) })
            picker(L("Branch"), $filter.branch, branches.map { ($0, $0) })
            picker(L("Autor"), $filter.author, authors.map { ($0, $0) })
            Picker(L("Período"), selection: $filter.days) {
                ForEach(DevDashboardFilter.periods, id: \.self) { Text(L("{1} dias", $0)).tag($0) }
            }
            .fixedSize()
            Toggle(L("Mapa de atividade"), isOn: $showsHeatmap)
                .toggleStyle(.checkbox)
                .accessibilityIdentifier("dev-heatmap")
            if filter != DevDashboardFilter(days: filter.days) {
                Button(L("Limpar filtros")) { filter = DevDashboardFilter(days: filter.days) }
            }
        }
    }

    private func picker<Value: Hashable>(_ title: String, _ selection: Binding<Value?>, _ options: [(Value, String)])
        -> some View
    {
        Picker(title, selection: selection) {
            Text(L("Todos")).tag(Value?.none)
            ForEach(options, id: \.0) { option in Text(verbatim: option.1).tag(Value?.some(option.0)) }
        }
        .fixedSize()
    }

    // MARK: Sections

    private func heatmap(_ dashboard: DevDashboard) -> some View {
        let most = max(dashboard.activity.map(\.count).max() ?? 0, 1)
        return Section {
            HStack(spacing: 3) {
                ForEach(dashboard.activity, id: \.day) { entry in
                    HeatCell(day: entry.day, count: entry.count, most: most)
                }
            }
        } header: {
            Text(L("Eventos por dia"))
        } footer: {
            Text(L("Conta commits, PRs e revisões. Não mede tempo, esforço nem produtividade."))
                .foregroundStyle(.szSecondary)
        }
    }

    private func failures(_ dashboard: DevDashboard) -> some View {
        Section {
            if dashboard.failures.isEmpty {
                Text(L("Nenhuma falha de verificação no período.")).foregroundStyle(.szSecondary)
            }
            ForEach(dashboard.failures) { item in
                EvidenceLine(model: model, evidence: item)
            }
        } header: {
            Text(L("Verificações com falha"))
        }
    }

    private func tasks(_ dashboard: DevDashboard) -> some View {
        Section {
            if dashboard.affectedTasks.isEmpty {
                Text(L("Nenhuma tarefa citada no período.")).foregroundStyle(.szSecondary)
            }
            ForEach(dashboard.affectedTasks) { task in
                Button {
                    openTask(task.id)
                    dismiss()
                } label: {
                    Text(verbatim: "#\(task.number) \(task.title)").frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .accessibilityHint(L("Abre a tarefa no painel de detalhes"))
            }
        } header: {
            Text(L("Tarefas afetadas"))
        }
    }

    @ViewBuilder
    private func timeline(_ dashboard: DevDashboard) -> some View {
        if dashboard.timeline.isEmpty {
            Section {
                Text(L("Nenhum commit, PR ou revisão com estes filtros.")).foregroundStyle(.szSecondary)
            } header: {
                Text(L("Linha do tempo"))
            }
        }
        ForEach(dashboard.timeline) { group in
            Section {
                ForEach(group.items) { item in EvidenceLine(model: model, evidence: item) }
            } header: {
                Text(group.day.formatted(date: .complete, time: .omitted))
            }
        }
    }
}

/// A day of the optional heatmap: darker with more events, read aloud as date and count.
private struct HeatCell: View {
    let day: Date
    let count: Int
    let most: Int

    var body: some View {
        let date = day.formatted(date: .abbreviated, time: .omitted)
        let events = count == 1 ? L("1 evento") : L("{1} eventos", count)
        let opacity = count == 0 ? 0.08 : 0.25 + 0.75 * Double(count) / Double(most)
        RoundedRectangle(cornerRadius: 2)
            .fill(Color.accentColor.opacity(opacity))
            .frame(maxWidth: 14, minHeight: 14, maxHeight: 14)
            .help(L("{1} em {2}", events, date))
            .accessibilityElement()
            .accessibilityLabel(date)
            .accessibilityValue(events)
    }
}

/// One event: what it is, where, by whom and when. Times are those of GitHub, shown in local time.
private struct EvidenceLine: View {
    let model: GitHubModel
    let evidence: Evidence

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: evidence.line).lineLimit(2)
            Text(verbatim: details).font(.szMeta).foregroundStyle(.szSecondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var details: String {
        let repository = model.snapshot.repository(evidence.repositoryId)
        var parts = [repository?.fullName ?? "", repository?.isLocal == true ? "local" : ""]
        if let branch = evidence.branch { parts.append(branch) }
        if let author = evidence.authorLogin { parts.append(author) }
        parts.append(evidence.occurredAt.formatted(date: .omitted, time: .shortened))
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
