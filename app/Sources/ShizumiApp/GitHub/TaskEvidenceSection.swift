import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI

/// GitHub in the task inspector: proposals to decide and the evidence behind them, each with its
/// authorship and where that classification comes from. Hidden when the task has neither.
struct TaskEvidenceSection: View {
    let model: GitHubModel
    let task: TaskItem
    @Environment(\.openURL) private var openURL

    private var taskID: TaskItem.ID { task.id }

    /// Evidence of the project's repositories that cites no task, offered for a link by hand.
    private var linkable: [Evidence] {
        guard let project = task.projectId else { return [] }
        let bound = Set(model.bindings(of: project).map(\.repositoryId))
        return Array(model.snapshot.unlinkedEvidence.filter { bound.contains($0.repositoryId) }.prefix(20))
    }

    var body: some View {
        let proposals = model.snapshot.proposals.filter {
            $0.taskId == taskID && ($0.state == .pending || $0.state == .applied)
        }
        let evidence = model.snapshot.evidence(for: taskID)
        let linkable = linkable
        if !proposals.isEmpty || !evidence.isEmpty || !linkable.isEmpty {
            Section {
                ForEach(proposals) { proposal in
                    ProposalRow(model: model, proposal: proposal, showsTask: false)
                }
                ForEach(evidence) { item in
                    row(item)
                }
                if !linkable.isEmpty {
                    Menu(L("Vincular evidência sem tarefa")) {
                        ForEach(linkable) { item in
                            Button(item.line) { model.link(item.id, to: taskID) }
                        }
                    }
                    .accessibilityIdentifier("link-evidence")
                }
            } header: {
                Text("GitHub")
            } footer: {
                Group {
                    Text(
                        L(
                            "Evidência é o que foi lido no GitHub ou num repositório local. Ela não muda a tarefa sozinha."
                        ))

                }
                .foregroundStyle(.szSecondary)
            }
        }
    }

    private func row(_ item: Evidence) -> some View {
        HStack(alignment: .top, spacing: Spacing.s) {
            Image(systemName: item.kind.systemImage).foregroundStyle(.szSecondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.line).lineLimit(2)
                Text(
                    L("{1}, por {2}", item.attribution.title, item.attributionBasis.title)
                        + (model.snapshot.repository(item.repositoryId)?.isLocal == true
                            ? L(" · repositório local") : "")
                )
                .font(.szMeta)
                .foregroundStyle(.szSecondary)
            }
            Spacer(minLength: 0)
            Menu {
                if let url = URL(string: item.url), url.scheme == "https" {
                    Button(L("Abrir no GitHub")) { openURL(url) }
                }
                Menu(L("Corrigir atribuição")) {
                    ForEach(Attribution.allCases, id: \.self) { attribution in
                        Button(attribution.title) { model.correct(item.id, to: attribution) }
                    }
                }
                Button(L("Desvincular desta tarefa")) { model.unlink(item.id, from: taskID) }
            } label: {
                Label(L("Ações da evidência"), systemImage: "ellipsis.circle")
            }
            .labelStyle(.iconOnly)
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .accessibilityElement(children: .combine)
    }
}
