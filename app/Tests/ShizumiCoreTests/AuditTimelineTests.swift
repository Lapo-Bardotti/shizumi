import Foundation
import Testing

@testable import ShizumiCore

@Suite("Activity timeline rules")
struct AuditTimelineTests {
    let workspace = Workspace.ID()
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func entry(_ action: String, actor: ActionLogEntry.Actor = .user, type: String = "task", source: String = "x")
        -> ActionLogEntry
    {
        ActionLogEntry(
            workspaceId: workspace, occurredAt: now, actor: actor, source: source, entityType: type, entityId: "1",
            action: action)
    }

    @Test("entries are classified by origin; GitHub wins over the actor, unknown is manual")
    func categories() {
        #expect(TimelineRules.category(of: entry("github.evidence.link", actor: .automation)) == .github)
        #expect(TimelineRules.category(of: entry("task.update", actor: .agent)) == .assistant)
        #expect(TimelineRules.category(of: entry("proposal.applied", type: "proposal")) == .assistant)
        #expect(TimelineRules.category(of: entry("task.move", actor: .automation)) == .automation)
        #expect(TimelineRules.category(of: entry("finance.payment.register", type: "payment")) == .finance)
        #expect(TimelineRules.category(of: entry("risk.create", type: "project")) == .risk)
        #expect(TimelineRules.category(of: entry("activity.update", type: "workActivity")) == .worklog)
        #expect(TimelineRules.category(of: entry("report.publish", type: "client")) == .publication)
        #expect(TimelineRules.category(of: entry("calendar.sync", type: "calendar")) == .integration)
        #expect(TimelineRules.category(of: entry("task.create")) == .manual)
    }

    @Test("only pending proposals without warnings that close nothing and move no dates go in a batch")
    func batchSafety() {
        func proposal(_ payload: ProposalPayload, warnings: [String] = []) -> AgentProposal {
            AgentProposal(workspaceId: workspace, payload: payload, reason: "", warnings: warnings, createdAt: now)
        }
        let task = ProposalPayload.task(.init(title: "Nova"))
        let close = ProposalPayload.statusChange(
            .init(taskId: TaskItem.ID(), expectedVersion: 1, status: .finished, criteria: [:]))
        #expect(proposal(task).isBatchSafe)
        #expect(!proposal(task, warnings: ["duplicada"]).isBatchSafe)
        #expect(!proposal(close).isBatchSafe)
        let money = ProposalPayload.payment(
            .init(receivableId: Receivable.ID(), amountMinor: 40_000, receivedDay: Day(iso: "2026-12-07")!))
        #expect(!proposal(money).isBatchSafe)
        var decided = proposal(task)
        decided.status = .applied
        #expect(!decided.isBatchSafe)
    }
}
