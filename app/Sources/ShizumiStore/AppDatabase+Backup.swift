import Foundation
import GRDB
import ShizumiCore

/// What a backup holds, read from the backup itself before anything is replaced.
public struct BackupSummary: Equatable, Sendable {
    public var folder: URL
    public var createdAt: Date?
    /// Rows per table the person owns.
    public var tables: [String: Int]
    public var fileCount: Int

    public var total: Int { tables.values.reduce(0, +) }
}

public enum BackupError: Error, Equatable, Sendable {
    /// The folder has no database copy made by this app.
    case notABackup
    /// SQLite's integrity check failed on the copy.
    case damaged
    /// Made by a newer version of the app: restoring would lose what this one cannot read.
    case newerVersion
}

// MARK: - Backup and restore everything

extension AppDatabase {
    static let backupDatabaseName = "shizumi.sqlite"
    /// The name inside backups made before the app was called Shizumi. Restaurar still reads them,
    /// which is how the data of the old app moves into this one.
    static let legacyBackupDatabaseName = "personal-os.sqlite"

    /// The database file inside a backup folder: the current name, or the old one when only that is there.
    static func backupDatabase(in folder: URL) -> URL {
        let current = folder.appending(path: backupDatabaseName)
        let legacy = folder.appending(path: legacyBackupDatabaseName)
        if !FileManager.default.fileExists(atPath: current.path), FileManager.default.fileExists(atPath: legacy.path) {
            return legacy
        }
        return current
    }

    /// Writes a new folder inside `parent` with a copy of the database, the files the app keeps and a manifest.
    /// The folder appears only when complete: it is written under a temporary name and renamed at the end.
    @discardableResult
    public func backupEverything(into parent: URL, now: Date) throws -> URL {
        let manager = FileManager.default
        let folder = parent.appending(path: "shizumi-backup-\(Self.stamp(now))", directoryHint: .isDirectory)
        let partial = parent.appending(path: ".\(folder.lastPathComponent).partial", directoryHint: .isDirectory)
        try? manager.removeItem(at: partial)
        try manager.createDirectory(at: partial, withIntermediateDirectories: true)
        do {
            let copy = partial.appending(path: Self.backupDatabaseName)
            try backup(to: copy)
            // One self-contained file, with no -wal or -shm beside it to lose when the folder is moved.
            try DatabaseQueue(path: copy.path).writeWithoutTransaction { db in
                try db.execute(sql: "PRAGMA journal_mode = DELETE")
            }
            if manager.fileExists(atPath: filesDirectory.path) {
                try manager.copyItem(at: filesDirectory, to: partial.appending(path: "arquivos"))
            }
            let manifest: [String: Any] = [
                "createdAt": ISO8601DateFormatter().string(from: now), "tables": try ownedRowCounts(),
                "files": Self.fileCount(in: partial.appending(path: "arquivos")),
            ]
            try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
                .write(to: partial.appending(path: "manifesto.json"), options: .atomic)
            try manager.moveItem(at: partial, to: folder)
        } catch {
            try? manager.removeItem(at: partial)
            throw error
        }
        Self.log.info("backup folder written")
        return folder
    }

    /// Reads a backup without touching the current data: checks its integrity, refuses one made by a newer
    /// version, and counts what it holds so the person sees what will replace what.
    public static func inspectBackup(at folder: URL) throws -> BackupSummary {
        let file = backupDatabase(in: folder)
        guard FileManager.default.fileExists(atPath: file.path) else { throw BackupError.notABackup }
        // Opened for writing: a copy left in WAL mode (an export) cannot be opened read only without its -shm file.
        let copy: DatabaseQueue
        do { copy = try DatabaseQueue(path: file.path) } catch {
            throw BackupError.notABackup
        }
        let tables = try copy.read { db -> [String: Int] in
            guard try db.tableExists("grdb_migrations") else { throw BackupError.notABackup }
            guard try String.fetchOne(db, sql: "PRAGMA integrity_check") == "ok" else { throw BackupError.damaged }
            if try migrator.hasBeenSuperseded(db) { throw BackupError.newerVersion }
            return try Dictionary(
                uniqueKeysWithValues: ownedTables(db).map { table in
                    (table, try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table.quotedDatabaseIdentifier)") ?? 0)
                })
        }
        let manifest =
            (try? Data(contentsOf: folder.appending(path: "manifesto.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        return BackupSummary(
            folder: folder,
            createdAt: (manifest?["createdAt"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) },
            tables: tables, fileCount: fileCount(in: folder.appending(path: "arquivos")))
    }

    /// The two switches of a restore, reported to the test hook.
    enum RestoreStep { case filesSwitched, databaseSwitched }

    /// Staged copies and the journal marker of a restore live beside the files folder, which sits beside the
    /// database. Named after the files folder, so two databases in one folder never share them.
    private func restorePath(_ suffix: String) -> URL {
        filesDirectory.deletingLastPathComponent().appending(path: ".\(filesDirectory.lastPathComponent)-\(suffix)")
    }

    /// Replaces everything with the backup in `folder`. A copy of the current data is written into
    /// `safetyParent` first, so a wrong restore can itself be undone.
    ///
    /// Database and files are staged beside the live ones (the database already migrated), then switched:
    /// the files by renaming folders, the database by one SQLite backup, a single transaction that is the
    /// commit point. A marker written before the switch holds a token that the staged database also carries in
    /// `user_version`, so after an error or a crash `finishInterruptedRestore` knows which side won and puts the
    /// matching files in place: the old pair or the new pair, never a mix.
    /// - Returns: the safety copy.
    @discardableResult
    public func restoreEverything(from folder: URL, safetyCopyInto safetyParent: URL, now: Date) throws -> URL {
        try restoreEverything(from: folder, safetyCopyInto: safetyParent, now: now, step: { _ in })
    }

    /// - Parameter step: called after each switch; tests use it to fail there or to copy the disk as a crash
    ///   would leave it.
    func restoreEverything(
        from folder: URL, safetyCopyInto safetyParent: URL, now: Date, step: (RestoreStep) throws -> Void
    ) throws -> URL {
        _ = try Self.inspectBackup(at: folder)
        // A restore cut short earlier is settled first, so its leftovers never mix with this one.
        try finishInterruptedRestore()
        let safety = try backupEverything(into: safetyParent, now: now)
        let manager = FileManager.default
        let (stagedFiles, previousFiles) = (restorePath("restoring"), restorePath("previous"))
        let (stagedDatabase, marker) = (restorePath("restoring.sqlite"), restorePath("restore-pending"))
        let token = Int32.random(in: 1...Int32.max)
        let staged: DatabaseQueue
        do {
            try manager.createDirectory(
                at: filesDirectory.deletingLastPathComponent(), withIntermediateDirectories: true)
            let files = folder.appending(path: "arquivos")
            if manager.fileExists(atPath: files.path) {
                try manager.copyItem(at: files, to: stagedFiles)
            } else {
                try manager.createDirectory(at: stagedFiles, withIntermediateDirectories: true)
            }
            try manager.copyItem(at: Self.backupDatabase(in: folder), to: stagedDatabase)
            staged = try DatabaseQueue(path: stagedDatabase.path)
            try Self.migrator.migrate(staged)
            try staged.writeWithoutTransaction { db in try db.execute(sql: "PRAGMA user_version = \(token)") }
        } catch {
            for leftover in [stagedFiles, stagedDatabase] { try? manager.removeItem(at: leftover) }
            throw error
        }
        do {
            // Always a folder to move aside, so the switch is the same two renames every time.
            try manager.createDirectory(at: filesDirectory, withIntermediateDirectories: true)
            try Data(String(token).utf8).write(to: marker, options: .atomic)
            try manager.moveItem(at: filesDirectory, to: previousFiles)
            try manager.moveItem(at: stagedFiles, to: filesDirectory)
            try step(.filesSwitched)
            try staged.backup(to: writer)
        } catch {
            // The database did not switch, so the old files go back.
            try? finishInterruptedRestore()
            throw error
        }
        // The restore has happened; the hook only lets a test look at the disk before the cleanup.
        try? step(.databaseSwitched)
        // A cleanup that fails here runs again when the database next opens.
        try? finishInterruptedRestore()
        Self.log.info("everything restored from a backup folder")
        return safety
    }

    /// Settles a restore that an error or a crash stopped between the switch of the files and the database's.
    /// The database decides: when it holds the marker's token the new files stay, otherwise the old files go
    /// back. Does nothing when no restore is pending. Runs every time the database opens.
    func finishInterruptedRestore() throws {
        let manager = FileManager.default
        let (stagedFiles, previousFiles) = (restorePath("restoring"), restorePath("previous"))
        let (stagedDatabase, marker) = (restorePath("restoring.sqlite"), restorePath("restore-pending"))
        guard let text = try? String(contentsOf: marker, encoding: .utf8), let token = Int32(text) else {
            // Staged but never switched: nothing live was touched.
            for leftover in [stagedFiles, stagedDatabase] { try? manager.removeItem(at: leftover) }
            return
        }
        if try read({ db in try Int32.fetchOne(db, sql: "PRAGMA user_version") }) == token {
            if manager.fileExists(atPath: stagedFiles.path) {
                try? manager.removeItem(at: filesDirectory)
                try manager.moveItem(at: stagedFiles, to: filesDirectory)
            }
            if manager.fileExists(atPath: previousFiles.path) { try manager.removeItem(at: previousFiles) }
            try writer.writeWithoutTransaction { db in try db.execute(sql: "PRAGMA user_version = 0") }
            Self.log.notice("interrupted restore completed")
        } else {
            if manager.fileExists(atPath: previousFiles.path) {
                try? manager.removeItem(at: filesDirectory)
                try manager.moveItem(at: previousFiles, to: filesDirectory)
            }
            if manager.fileExists(atPath: stagedFiles.path) { try manager.removeItem(at: stagedFiles) }
            Self.log.notice("interrupted restore rolled back")
        }
        try? manager.removeItem(at: stagedDatabase)
        // Last, so a crash during this cleanup repeats it at the next open.
        try manager.removeItem(at: marker)
    }

    static func fileCount(in folder: URL) -> Int {
        FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey])?
            .compactMap { ($0 as? URL).flatMap { try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile } }
            .filter { $0 }.count ?? 0
    }
}
