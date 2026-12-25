import Foundation
import Testing

@testable import ShizumiCore

@Suite("Work log drafts from the calendar")
struct WorklogDraftsTests {
    let workspace = Workspace.ID()
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func block(
        _ title: String, endedHoursAgo: Double, kind: TimeBlock.Kind = .commitment, task: TaskItem.ID? = nil
    ) -> TimeBlock {
        let end = now.addingTimeInterval(-endedHoursAgo * 3600)
        return TimeBlock.timed(
            workspaceId: workspace, kind: kind, taskId: task, title: title, from: end.addingTimeInterval(-3600),
            to: end, timeZoneIdentifier: "America/Sao_Paulo", createdAt: now)
    }

    @Test("an ended commitment becomes a planned draft linked to it; the rest are not offered")
    func drafts() {
        let meeting = block("Reunião com a clínica", endedHoursAgo: 2)
        let blocks = [
            meeting, block("Ainda acontecendo", endedHoursAgo: -1), block("Antigo", endedHoursAgo: 24 * 8),
            block("Foco na tarefa", endedHoursAgo: 1, kind: .execution),
        ]
        let drafts = WorklogDrafts.fromCalendar(blocks: blocks, activities: [], workspace: workspace, now: now)
        #expect(drafts.map(\.title) == ["Reunião com a clínica"])
        let draft = drafts[0]
        #expect(draft.state == .planned && draft.origin == .calendar && draft.kind == .meeting)
        #expect(draft.durationMinutes == nil && draft.occurredAt == meeting.startsAt)
        #expect(draft.timeBlockId == meeting.id && draft.projectId == nil)

        // Once drafted, the same commitment is not offered again, even renamed after the draft was saved.
        #expect(
            WorklogDrafts.fromCalendar(blocks: blocks, activities: [draft], workspace: workspace, now: now).isEmpty)
        var renamed = draft
        renamed.title = "Alinhamento com a clínica"
        #expect(
            WorklogDrafts.fromCalendar(blocks: blocks, activities: [renamed], workspace: workspace, now: now).isEmpty)
    }

    @Test("from an event: title, the project of a linked task and the length to confirm; all-day has no draft")
    func fromEvent() {
        let project = Project.ID()
        let task = TaskItem(
            workspaceId: workspace, number: 7, projectId: project, columnId: WorkflowColumn.ID(),
            title: "Migrar o cadastro",
            createdAt: now)
        let reserved = block("", endedHoursAgo: -2, kind: .execution, task: task.id)
        let linked = WorklogDrafts.fromEvent(reserved, task: task, workspace: workspace, now: now)
        #expect(linked?.title == "Migrar o cadastro" && linked?.projectId == project && linked?.taskIds == [task.id])
        #expect(linked?.durationMinutes == nil && linked?.timeBlockId == reserved.id && linked?.state == .planned)

        // A task that is not the block's own is ignored, and an outside event keeps its own title.
        let busy = block("Ocupado · Trabalho", endedHoursAgo: 0, kind: .external)
        let outside = WorklogDrafts.fromEvent(busy, task: task, workspace: workspace, now: now)
        #expect(outside?.title == "Ocupado · Trabalho" && outside?.projectId == nil && outside?.taskIds == [])

        let allDay = TimeBlock.allDay(
            workspaceId: workspace, kind: .commitment, title: "Feriado", from: Day(iso: "2027-01-01")!,
            through: Day(iso: "2027-01-01")!, timeZoneIdentifier: "America/Sao_Paulo", createdAt: now)
        #expect(WorklogDrafts.fromEvent(allDay, task: nil, workspace: workspace, now: now) == nil)
    }
}
