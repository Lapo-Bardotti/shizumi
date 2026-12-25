import Foundation
import ShizumiCore
import Testing

@testable import ShizumiStore

@Suite("AppDatabase foundation")
struct AppDatabaseTests {
    let registry = ModuleRegistry.standard
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("the workspace is created once and reused")
    func workspaceBootstrap() throws {
        let db = try AppDatabase.inMemory()
        let first = try db.loadOrCreateWorkspace(now: now)
        let second = try db.loadOrCreateWorkspace(now: now.addingTimeInterval(60))
        #expect(first.id == second.id)
        #expect(first.aiMode == .off)
        #expect(first.languageCode == "pt-BR")
    }

    @Test("workspace preferences survive a save")
    func workspaceRoundTrip() throws {
        let db = try AppDatabase.inMemory()
        var workspace = try db.loadOrCreateWorkspace(now: now)
        workspace.treatmentName = "Lia"
        workspace.appearance = .dark
        workspace.languageCode = "en"
        workspace.onboardingCompletedAt = now
        try db.save(workspace)
        #expect(try db.loadOrCreateWorkspace(now: now) == workspace)
    }

    @Test("a layout keeps order, visibility, explicit choices and unknown IDs")
    func navigationRoundTrip() throws {
        let db = try AppDatabase.inMemory()
        let workspace = try db.loadOrCreateWorkspace(now: now)

        var layout = NavigationLayout(
            registry: registry, stored: [NavigationItem(moduleID: "future-module", isVisible: true)]
        )
        layout.setVisible(.finance, false)
        layout.move(.schedule, to: 0, in: registry)
        try db.save(layout, for: workspace.id)

        let loaded = try db.navigationLayout(for: workspace.id, registry: registry)
        #expect(loaded == layout)
        #expect(loaded.visibleModules(in: registry).first == .schedule)
    }

    @Test("a sidebar stored by an older version opens migrated, and nothing else is touched")
    func legacyNavigation() throws {
        let db = try AppDatabase.inMemory()
        let workspace = try db.loadOrCreateWorkspace(now: now)
        try db.write("test.legacy") { db in
            for (rank, id) in ["inbox", "agenda", "chat", "activity", "projects"].enumerated() {
                try NavigationPreferenceRecord(
                    workspaceId: workspace.id, moduleId: ModuleID(rawValue: id), visible: id != "agenda", rank: rank,
                    explicitChoice: true, schemaVersion: 1
                ).insert(db)
            }
        }
        let task = try db.createTask(
            TaskDraft(title: "Antes da migração"), in: workspace.id, context: .init(now: now, source: "test"))

        let loaded = try db.navigationLayout(for: workspace.id, registry: registry)
        #expect(
            loaded.knownItems(in: registry).map(\.moduleID) == [
                .home, .schedule, .projects, .activities, .finance, .clients, .focus,
            ])
        #expect(loaded.visibleModules(in: registry) == [.home, .projects, .activities, .focus])
        try db.save(loaded, for: workspace.id)
        #expect(try db.navigationLayout(for: workspace.id, registry: registry) == loaded)
        #expect(try db.taskDetail(task.id)?.task == task)
    }

    @Test("saving a layout twice does not duplicate rows")
    func navigationSaveIsIdempotent() throws {
        let db = try AppDatabase.inMemory()
        let workspace = try db.loadOrCreateWorkspace(now: now)
        let layout = NavigationLayout(registry: registry)
        try db.save(layout, for: workspace.id)
        try db.save(layout, for: workspace.id)
        #expect(try db.navigationLayout(for: workspace.id, registry: registry).items.count == 7)
    }

    @Test("changing a module state is stored and audited")
    func moduleState() throws {
        let db = try AppDatabase.inMemory()
        let workspace = try db.loadOrCreateWorkspace(now: now)
        try db.setModuleState(.disabled, for: .finance, in: workspace.id, now: now)

        #expect(try db.moduleStates(for: workspace.id) == [.finance: .disabled])
        let log = try db.actionLog(entityType: "module", entityId: "finance")
        #expect(log.map(\.action) == ["module.disabled"])
    }

    @Test("an action with a repeated idempotency key is recorded once")
    func actionLogIdempotency() throws {
        let db = try AppDatabase.inMemory()
        let workspace = try db.loadOrCreateWorkspace(now: now)
        func entry() -> ActionLogEntry {
            ActionLogEntry(
                workspaceId: workspace.id, occurredAt: now, actor: .automation, source: "test",
                entityType: "task", entityId: "t1", action: "task.moved", idempotencyKey: "op-1"
            )
        }
        #expect(try db.record(entry()))
        #expect(try !db.record(entry()))
        #expect(try db.actionLog(entityType: "task", entityId: "t1").count == 1)
    }

    @Test("backup and restore bring back the same data")
    func backupRestore() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let db = try AppDatabase.open(at: folder.appending(path: "live.sqlite"))
        var workspace = try db.loadOrCreateWorkspace(now: now)
        workspace.treatmentName = "Before"
        try db.save(workspace)

        let backupURL = folder.appending(path: "backup.sqlite")
        try db.backup(to: backupURL)

        workspace.treatmentName = "After"
        try db.save(workspace)
        try db.restore(from: backupURL)

        #expect(try db.loadOrCreateWorkspace(now: now).treatmentName == "Before")
    }

    @Test("the timeline classifies in SQL as in Swift, searches, filters, hides finance and pages")
    func timeline() throws {
        let db = try AppDatabase.inMemory()
        let workspace = try db.loadOrCreateWorkspace(now: now)
        let context = ChangeContext(now: now, source: "test")
        let task = try db.createTask(TaskDraft(title: "Contrato da clínica"), in: workspace.id, context: context)
        let samples: [(String, ActionLogEntry.Actor, String)] = [
            ("github.evidence.link", .automation, "github"), ("finance.payment.register", .user, "payment"),
            ("proposal.applied", .user, "proposal"), ("calendar.sync", .user, "calendar"),
        ]
        for (offset, sample) in samples.enumerated() {
            try db.record(
                ActionLogEntry(
                    workspaceId: workspace.id, occurredAt: now + Double(offset + 1), actor: sample.1, source: "test",
                    entityType: sample.2, entityId: task.id.description, action: sample.0, reason: "por causa de X"))
        }
        var query = TimelineQuery(workspaceID: workspace.id)
        let all = try db.timeline(query)
        #expect(all.count == 5)
        #expect(all.allSatisfy { $0.category == TimelineRules.category(of: $0.entry) })
        #expect(all.first?.entry.action == "calendar.sync")
        #expect(all.last?.subject == "#1 Contrato da clínica")

        query.categories = [.github, .finance]
        #expect(try db.timeline(query).map(\.category) == [.finance, .github])
        query.includesFinance = false
        #expect(try db.timeline(query).map(\.category) == [.github])

        query = TimelineQuery(workspaceID: workspace.id)
        query.text = "clínica"
        #expect(try db.timeline(query).map(\.entry.action) == ["task.create"])
        query.text = "50%"
        #expect(try db.timeline(query).isEmpty)
        query.text = ""
        query.limit = 2
        #expect(try db.timeline(query).count == 2)
    }

}

@Test func namedProfileUsesItsOwnFolder() {
    #expect(AppDatabase.url(profile: nil) == AppDatabase.defaultURL)
    #expect(AppDatabase.url(profile: "smoke").path.hasSuffix("Shizumi-smoke/shizumi.sqlite"))
    // A profile name can never climb out of Application Support.
    #expect(AppDatabase.url(profile: "../x").path.hasSuffix("Shizumi-x/shizumi.sqlite"))
}
