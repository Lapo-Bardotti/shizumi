import Foundation
import GRDB
import ShizumiCore
import Testing

@testable import ShizumiStore

/// Export and erase everything the person owns.
@Suite("Privacy: export and erase")
struct PrivacyStoreTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var context: ChangeContext { ChangeContext(now: now, source: "test") }

    /// A database on disk with its own files folder, removed by the caller.
    func onDisk() throws -> (AppDatabase, URL) {
        let folder = FileManager.default.temporaryDirectory.appending(path: "pos-privacy-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return (try AppDatabase.open(at: folder.appending(path: "shizumi.sqlite")), folder)
    }

    /// A task, a memory and a file the app keeps.
    func fill(_ database: AppDatabase) throws -> Workspace {
        let workspace = try database.loadOrCreateWorkspace(now: now)
        let project = try database.createProject(named: "Reforma", in: workspace.id, context: context)
        var draft = TaskDraft(title: "Orçamento da cozinha")
        draft.projectId = project.id
        _ = try database.createTask(draft, in: workspace.id, context: context)
        try database.save(
            MemoryItem(workspaceId: workspace.id, text: "Reuniões só à tarde", createdAt: now), context: context)
        try FileManager.default.createDirectory(at: database.filesDirectory, withIntermediateDirectories: true)
        try Data("comprovante".utf8).write(to: database.filesDirectory.appending(path: "recibo.pdf"))
        return workspace
    }

    @Test("owned tables leave out SQLite's own, the migration record and the search indexes")
    func ownedTables() throws {
        let tables = try AppDatabase.inMemory().ownedTables()
        #expect(tables.contains("task"))
        #expect(tables.contains("memoryItem"))
        #expect(!tables.contains { $0.hasPrefix("sqlite_") || $0.hasPrefix("grdb_") })
        #expect(!tables.contains { $0.hasPrefix("taskSearch") || $0.hasPrefix("documentChunkText") })
    }

    @Test("export writes the database copy, every table as JSON, the files, a manifest and a README")
    func export() throws {
        let (database, folder) = try onDisk()
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = try fill(database)
        let parent = folder.appending(path: "saida")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

        let export = try database.exportEverything(into: parent, now: now)

        #expect(export.tables["task"] == 1)
        #expect(export.tables["memoryItem"] == 1)
        #expect(export.fileCount == 1)
        #expect(Set(export.tables.keys) == Set(try database.ownedTables()))
        let tasks =
            try JSONSerialization.jsonObject(
                with: Data(contentsOf: export.folder.appending(path: "tabelas/task.json"))) as? [[String: Any]]
        #expect(tasks?.first?["title"] as? String == "Orçamento da cozinha")
        let copy = try DatabaseQueue(path: export.folder.appending(path: "shizumi.sqlite").path)
        #expect(try copy.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM task") } == 1)
        let readme = try String(contentsOf: export.folder.appending(path: "LEIA-ME.md"), encoding: .utf8)
        #expect(readme.contains("nunca são exportados"))
        #expect(FileManager.default.fileExists(atPath: export.folder.appending(path: "arquivos/recibo.pdf").path))
        #expect(FileManager.default.fileExists(atPath: export.folder.appending(path: "manifesto.json").path))
    }

    @Test("erase empties every owned table, the search indexes and the files; the schema stays")
    func erase() throws {
        let (database, folder) = try onDisk()
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = try fill(database)

        _ = try database.eraseEverything()

        #expect(try database.ownedRowCounts().values.allSatisfy { $0 == 0 })
        let searchable = try database.writer.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM taskSearch WHERE taskSearch MATCH 'cozinha'")
        }
        #expect(searchable == 0)
        #expect(!FileManager.default.fileExists(atPath: database.filesDirectory.path))
        // The app opens again on an empty workspace instead of failing.
        let fresh = try database.loadOrCreateWorkspace(now: now)
        #expect(try database.ownedRowCounts()["workspace"] == 1)
        #expect(fresh.onboardingCompletedAt == nil)
    }

    @Test("erase leaves no deleted text in the database file")
    func eraseLeavesNoText() throws {
        let (database, folder) = try onDisk()
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = try fill(database)

        _ = try database.eraseEverything()

        let marker = Data("Orçamento da cozinha".utf8)
        for name in ["shizumi.sqlite", "shizumi.sqlite-wal"] {
            let file = folder.appending(path: name)
            guard let bytes = try? Data(contentsOf: file) else { continue }
            #expect(bytes.range(of: marker) == nil, "\(name) still holds the deleted title")
        }
    }

    @Test("erase returns the Keychain references of GitHub connections so they can be deleted too")
    func eraseReturnsCredentialReferences() throws {
        let database = try AppDatabase.inMemory()
        let workspace = try database.loadOrCreateWorkspace(now: now)
        let access = RemoteAccess(userId: 101, login: "ana", grants: [])
        let connection = try database.saveConnection(access, method: .deviceFlow, in: workspace.id, context: context)
        #expect(try database.eraseEverything().credentialReferences == [connection.credentialRef])
    }
}

/// A full backup and its restore, from Settings > Privacy.
@Suite("Privacy: backup and restore")
struct BackupStoreTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var context: ChangeContext { ChangeContext(now: now, source: "test") }
    let helper = PrivacyStoreTests()

    @Test("a backup holds the data and the files; restoring replaces both and keeps a safety copy of what was there")
    func backupAndRestore() throws {
        let (database, folder) = try helper.onDisk()
        defer { try? FileManager.default.removeItem(at: folder) }
        let workspace = try helper.fill(database)
        let backups = folder.appending(path: "copias")
        try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
        let backup = try database.backupEverything(into: backups, now: now)
        #expect(try FileManager.default.contentsOfDirectory(atPath: backups.path) == [backup.lastPathComponent])

        let summary = try AppDatabase.inspectBackup(at: backup)
        #expect(summary.tables["task"] == 1 && summary.fileCount == 1 && summary.createdAt == now)

        // After the backup: another task and another file, which the restore takes away.
        _ = try database.createTask(TaskDraft(title: "Depois da cópia"), in: workspace.id, context: context)
        try Data("novo".utf8).write(to: database.filesDirectory.appending(path: "novo.txt"))
        let safety = try database.restoreEverything(
            from: backup, safetyCopyInto: folder.appending(path: "seguranca"), now: now.addingTimeInterval(60))

        #expect(try database.ownedRowCounts()["task"] == 1)
        let files = try FileManager.default.contentsOfDirectory(atPath: database.filesDirectory.path)
        #expect(files == ["recibo.pdf"])
        #expect(try AppDatabase.inspectBackup(at: safety).tables["task"] == 2)
    }

    @Test("a backup made while the app was called Personal OS is still read and restored")
    func legacyBackup() throws {
        let (database, folder) = try helper.onDisk()
        defer { try? FileManager.default.removeItem(at: folder) }
        let workspace = try helper.fill(database)
        let backup = try database.backupEverything(into: folder, now: now)
        try FileManager.default.moveItem(
            at: backup.appending(path: AppDatabase.backupDatabaseName),
            to: backup.appending(path: AppDatabase.legacyBackupDatabaseName))

        #expect(try AppDatabase.inspectBackup(at: backup).tables["task"] == 1)
        _ = try database.createTask(TaskDraft(title: "Depois da cópia"), in: workspace.id, context: context)
        _ = try database.restoreEverything(
            from: backup, safetyCopyInto: folder.appending(path: "seguranca"), now: now.addingTimeInterval(60))
        #expect(try database.ownedRowCounts()["task"] == 1)
    }

    /// A database with one task and `recibo.pdf` backed up, then a second task and `novo.txt` added after it.
    func restorable() throws -> (AppDatabase, folder: URL, backup: URL) {
        let (database, folder) = try helper.onDisk()
        let workspace = try helper.fill(database)
        let backup = try database.backupEverything(into: folder.appending(path: "copias"), now: now)
        _ = try database.createTask(TaskDraft(title: "Depois da cópia"), in: workspace.id, context: context)
        try Data("novo".utf8).write(to: database.filesDirectory.appending(path: "novo.txt"))
        return (database, folder, backup)
    }

    /// The disk as a crash would leave it: the database, its log and the folders, without the shared memory
    /// index that SQLite rebuilds on open.
    func crashImage(of folder: URL) throws -> URL {
        let image = FileManager.default.temporaryDirectory.appending(path: "pos-crash-\(UUID())")
        try FileManager.default.createDirectory(at: image, withIntermediateDirectories: true)
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) where !name.hasSuffix("-shm") {
            try FileManager.default.copyItem(at: folder.appending(path: name), to: image.appending(path: name))
        }
        return image
    }

    func state(of database: AppDatabase, in folder: URL) throws -> (tasks: Int?, files: [String], leftovers: [String]) {
        (
            try database.ownedRowCounts()["task"],
            try FileManager.default.contentsOfDirectory(atPath: database.filesDirectory.path).sorted(),
            try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix(".Files-") }
        )
    }

    struct Injected: Error {}

    @Test("a failure between the switch of the files and of the database leaves the old pair in place and readable")
    func failureBetweenSteps() throws {
        let (database, folder, backup) = try restorable()
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(throws: Injected.self) {
            try database.restoreEverything(
                from: backup, safetyCopyInto: folder.appending(path: "seguranca"), now: now,
                step: { if $0 == .filesSwitched { throw Injected() } })
        }
        let after = try state(of: database, in: folder)
        #expect(after.tasks == 2 && after.files == ["novo.txt", "recibo.pdf"] && after.leftovers.isEmpty)

        // Opened again from disk, the same old pair.
        let reopened = try AppDatabase.open(at: folder.appending(path: "shizumi.sqlite"))
        let again = try state(of: reopened, in: folder)
        #expect(again.tasks == 2 && again.files == ["novo.txt", "recibo.pdf"])
        #expect(try reopened.read { db in try Int32.fetchOne(db, sql: "PRAGMA user_version") } == 0)
    }

    @Test("a crash between the two switches opens on the old pair; a crash after the database switch, on the new")
    func crashBetweenSteps() throws {
        let (database, folder, backup) = try restorable()
        var images: [AppDatabase.RestoreStep: URL] = [:]
        defer {
            for url in [folder] + images.values { try? FileManager.default.removeItem(at: url) }
        }
        try database.restoreEverything(
            from: backup, safetyCopyInto: folder.appending(path: "seguranca"), now: now,
            step: { images[$0] = try crashImage(of: folder) })

        let beforeDatabase = try #require(images[.filesSwitched])
        let old = try AppDatabase.open(at: beforeDatabase.appending(path: "shizumi.sqlite"))
        let oldState = try state(of: old, in: beforeDatabase)
        #expect(oldState.tasks == 2 && oldState.files == ["novo.txt", "recibo.pdf"] && oldState.leftovers.isEmpty)

        let afterDatabase = try #require(images[.databaseSwitched])
        let new = try AppDatabase.open(at: afterDatabase.appending(path: "shizumi.sqlite"))
        let newState = try state(of: new, in: afterDatabase)
        #expect(newState.tasks == 1 && newState.files == ["recibo.pdf"] && newState.leftovers.isEmpty)
        #expect(try new.read { db in try Int32.fetchOne(db, sql: "PRAGMA user_version") } == 0)

        // And the restore itself finished on the new pair.
        let live = try state(of: database, in: folder)
        #expect(live.tasks == 1 && live.files == ["recibo.pdf"] && live.leftovers.isEmpty)
    }

    @Test("a folder that is not a backup, a damaged copy and one from a newer version are refused before any change")
    func refusals() throws {
        let (database, folder) = try helper.onDisk()
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = try helper.fill(database)
        let empty = folder.appending(path: "vazia")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        #expect(throws: BackupError.notABackup) { try AppDatabase.inspectBackup(at: empty) }

        let damaged = folder.appending(path: "danificada")
        try FileManager.default.createDirectory(at: damaged, withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: 4096).write(to: damaged.appending(path: "shizumi.sqlite"))
        #expect(throws: BackupError.self) { try AppDatabase.inspectBackup(at: damaged) }

        let newer = try database.backupEverything(into: folder, now: now)
        let copy = try DatabaseQueue(path: newer.appending(path: "shizumi.sqlite").path)
        try copy.write { db in try db.execute(sql: "INSERT INTO grdb_migrations VALUES ('z99-from-the-future')") }
        #expect(throws: BackupError.newerVersion) {
            try database.restoreEverything(from: newer, safetyCopyInto: folder.appending(path: "s"), now: now)
        }
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "s").path))
        #expect(try database.ownedRowCounts()["task"] == 1)
    }
}
