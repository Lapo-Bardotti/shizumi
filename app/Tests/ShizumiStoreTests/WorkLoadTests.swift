import Foundation
import GRDB
import ShizumiCore
import Testing

@testable import ShizumiStore

/// Reference data set: 10 thousand tasks in 100 projects.
/// Times are from a debug build with an in-memory database, so they are an upper bound, not the benchmark.
@Suite("Work store under load")
struct WorkLoadTests {
    @Test("list, filter, text search and opening each screen stay within the targets with 10 thousand tasks")
    func tenThousandTasks() throws {
        let database = try AppDatabase.inMemory()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let workspace = try database.loadOrCreateWorkspace(now: now)
        let context = ChangeContext(now: now, source: "test")
        let words = ["relatório", "contrato", "layout", "revisão", "orçamento", "reunião", "entrega", "pesquisa"]

        let projects = try (0..<100).map {
            try database.createProject(named: "Projeto \($0)", in: workspace.id, context: context)
        }
        let columns = try database.writer.read { db in
            try WorkflowColumn.order(Column("position")).fetchAll(db)
        }
        try database.writer.write { db in
            for index in 0..<10_000 {
                var task = TaskItem(
                    workspaceId: workspace.id, number: index + 1, projectId: projects[index % 100].id,
                    columnId: columns[index % columns.count].id,
                    title: "\(words[index % words.count]) \(index)", details: words[(index / 8) % words.count],
                    priority: TaskItem.Priority(rawValue: index % 5), tags: index % 3 == 0 ? ["cliente"] : [],
                    rank: Double(index), createdAt: now)
                task.dueDate = index % 4 == 0 ? Day(iso: "2026-12-0\(1 + index % 9)") : nil
                try task.insert(db)
                if index % 10 == 0 {
                    try ChecklistItem(taskId: task.id, text: "item", position: 0).insert(db)
                }
            }
        }

        func p95(_ label: String, _ filter: TaskFilter, expectedRows: Int? = nil) throws -> Duration {
            let query = ActivitiesQuery(
                workspaceID: workspace.id, filter: filter, sort: TaskSort(), today: Day(iso: "2026-12-03")!,
                endOfWeek: Day(iso: "2026-12-05")!)
            var times: [Duration] = []
            var rows = 0
            for _ in 0..<20 {
                let clock = ContinuousClock()
                let start = clock.now
                rows = try database.activities(query).rows.count
                times.append(clock.now - start)
            }
            if let expectedRows { #expect(rows == expectedRows, "rows for \(label)") }
            let result = times.sorted()[18]
            print("load: \(label): \(rows) rows, p95 \(result)")
            return result
        }

        // Every task at once is the worst case the list can ask for.
        #expect(try p95("all tasks", TaskFilter(), expectedRows: 10_000) < .milliseconds(500))

        var scoped = TaskFilter()
        scoped.projectIDs = [projects[5].id]
        scoped.buckets = [.pending]
        #expect(try p95("one project, pending", scoped, expectedRows: 100) < .milliseconds(150))

        var search = TaskFilter()
        search.text = "orcamento 44"
        #expect(try p95("text search", search) < .milliseconds(200))

        var blocked = TaskFilter()
        blocked.due = .overdue
        blocked.tags = ["cliente"]
        #expect(try p95("overdue with tag", blocked) < .milliseconds(200))

        // Navigation (p95 up to 150 ms of first response): what each screen reads when it opens.
        func p95(_ label: String, _ read: () throws -> Void) throws -> Duration {
            var times: [Duration] = []
            for _ in 0..<20 {
                let clock = ContinuousClock()
                let start = clock.now
                try read()
                times.append(clock.now - start)
            }
            let result = times.sorted()[18]
            print("load: open \(label): p95 \(result)")
            return result
        }
        let week = ActivitiesQuery(
            workspaceID: workspace.id, filter: TaskFilter(), sort: TaskSort(), today: Day(iso: "2026-12-03")!,
            endOfWeek: Day(iso: "2026-12-05")!)
        // Both still read every task (portfolio risk and capacity need them): about 115 ms idle in a debug build,
        // after task rows were decoded by hand and the schedule stopped reading list-only counts.
        #expect(try p95("Projetos") { _ = try database.projects(for: workspace.id) } < .milliseconds(150))
        #expect(try p95("Cronograma") { _ = try database.schedule(week) } < .milliseconds(150))
        #expect(try p95("Início, entrada") { _ = try database.inbox(for: workspace.id) } < .milliseconds(150))
        #expect(try p95("Financeiro") { _ = try database.finance(for: workspace.id) } < .milliseconds(150))
    }

    /// Decodes through GRDB's Codable path, to compare with the hand-written `TaskItem.init(row:)`.
    private struct CodableTask: Decodable, FetchableRecord {
        var task: TaskItem
        init(from decoder: any Decoder) throws { task = try TaskItem(from: decoder) }
    }

    @Test("a task read by hand equals the Codable reading, field by field, and every column is read")
    func taskReadsEveryColumn() throws {
        let database = try AppDatabase.inMemory()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let workspace = try database.loadOrCreateWorkspace(now: now)
        let context = ChangeContext(now: now, source: "test")
        let project = try database.createProject(named: "Site", in: workspace.id, context: context)
        let column = try database.writer.read { db in try #require(try WorkflowColumn.fetchOne(db)) }
        let full = TaskItem(
            workspaceId: workspace.id, number: 7, projectId: project.id, columnId: column.id, title: "Título",
            details: "Notas", priority: .p2, kind: .bug, tags: ["a", "b"], assignees: ["Bia"], estimateMinutes: 60,
            estimateLowMinutes: 30, estimateHighMinutes: 90, plannedDate: Day(iso: "2026-12-01"),
            plannedEndDate: Day(iso: "2026-12-03"), isPlanFixed: true, dueDate: Day(iso: "2026-12-04"), rank: 2.5,
            evidenceState: .partial, origin: .github, blockedReason: "espera", version: 3, createdAt: now,
            updatedAt: now + 60, startedAt: now + 120, finishedAt: now + 180, cycle: 2, originalEstimateMinutes: 45,
            recurrence: TaskRecurrence(cadence: .weeks(2)))
        let bare = TaskItem(workspaceId: workspace.id, number: 8, columnId: column.id, title: "Mínima", createdAt: now)
        try database.writer.write { db in
            try full.insert(db)
            try bare.insert(db)
        }
        let (byHand, byCodable, columns) = try database.writer.read { db in
            (
                try TaskItem.order(Column("number")).fetchAll(db),
                try CodableTask.fetchAll(db, sql: "SELECT * FROM task ORDER BY number").map(\.task),
                try db.columns(in: "task").count
            )
        }
        #expect(byHand == [full, bare])
        #expect(byHand == byCodable)
        // A new column must be read in `TaskItem.init(row:)` too; this count is the reminder.
        #expect(Mirror(reflecting: full).children.count == columns)
    }

    @Test("the benchmark seed fills a new database through the app's write path and skips onboarding")
    func benchmarkSeed() throws {
        let probe = try #require(DurabilityTests.probe, "ShizumiProbe was not built next to the tests")
        let url = try DurabilityTests.temporaryDatabase()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let process = Process()
        process.executableURL = probe
        process.arguments = ["seed", url.path, "30", "3"]
        process.standardOutput = Pipe()
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)

        let database = try AppDatabase.open(at: url)
        let workspace = try database.loadOrCreateWorkspace(now: .now)
        #expect(workspace.onboardingCompletedAt != nil)
        #expect(try database.ownedRowCounts()["task"] == 30)
        #expect(try database.projects(for: workspace.id).projects.count == 3)
    }
}
