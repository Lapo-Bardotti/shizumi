import Foundation
import GRDB
import OSLog
import ShizumiCore

/// The single entry point to local storage. SQLite is the source of truth in local mode.
public struct AppDatabase: Sendable {
    let writer: any DatabaseWriter
    /// Where copies of captured files are kept, next to the database.
    public let filesDirectory: URL

    static let log = Logger(subsystem: "app.shizumi.mac", category: "store")
    static let signposter = OSSignposter(subsystem: "app.shizumi.mac", category: "store")

    /// Wraps a connection and brings its schema up to date.
    public init(
        _ writer: any DatabaseWriter,
        filesDirectory: URL = FileManager.default.temporaryDirectory.appending(path: "Shizumi-files")
    ) throws {
        self.writer = writer
        self.filesDirectory = filesDirectory
        try Self.migrator.migrate(writer)
    }

    /// Fresh database that disappears with the process. Used by tests. Each one gets its own files folder, so
    /// erasing everything in one test never deletes the files another test is writing.
    public static func inMemory() throws -> AppDatabase {
        try AppDatabase(
            DatabaseQueue(),
            filesDirectory: FileManager.default.temporaryDirectory.appending(
                path: "Shizumi-files-\(UUID().uuidString)"))
    }

    /// Opens the on-disk database in WAL mode, creating the folder when missing.
    public static func open(at url: URL) throws -> AppDatabase {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        var configuration = Configuration()
        // WAL is durable against a killed process with any setting; FULL also syncs the log on every commit,
        // so a confirmed edit survives a crash of the whole system too ("Operações").
        configuration.prepareDatabase { db in try db.execute(sql: "PRAGMA synchronous = FULL") }
        let database = try AppDatabase(
            DatabasePool(path: url.path, configuration: configuration),
            filesDirectory: url.deletingLastPathComponent().appending(path: "Files", directoryHint: .isDirectory))
        // A restore stopped by a crash leaves a marker; the old or the new pair is settled before any read.
        try database.finishInterruptedRestore()
        log.info("database opened at \(url.lastPathComponent, privacy: .public)")
        return database
    }

    public static var defaultURL: URL { url(profile: nil) }

    /// Where the database lives. A named profile gets its own folder, so development and
    /// click-through runs never open the real data.
    public static func url(profile: String?) -> URL {
        let suffix = (profile ?? "").filter { $0.isLetter || $0.isNumber }
        return URL.applicationSupportDirectory
            .appending(path: suffix.isEmpty ? "Shizumi" : "Shizumi-\(suffix)", directoryHint: .isDirectory)
            .appending(path: "shizumi.sqlite")
    }

    /// Runs a write transaction inside a signpost interval so slow writes show up in profiling.
    func write<T: Sendable>(_ name: StaticString, _ updates: @Sendable (Database) throws -> T) throws -> T {
        let state = Self.signposter.beginInterval(name)
        defer { Self.signposter.endInterval(name, state) }
        return try writer.write(updates)
    }

    func read<T: Sendable>(_ value: @Sendable (Database) throws -> T) throws -> T {
        try writer.read(value)
    }
}

// MARK: - Backup

extension AppDatabase {
    /// Copies the whole database to `url` using SQLite's online backup, safe while the app is in use.
    public func backup(to url: URL) throws {
        try? FileManager.default.removeItem(at: url)
        let destination = try DatabaseQueue(path: url.path)
        try writer.backup(to: destination)
        Self.log.info("backup written to \(url.lastPathComponent, privacy: .public)")
    }

    /// Replaces the current content with the backup at `url`, then applies any newer migration.
    public func restore(from url: URL) throws {
        let source = try DatabaseQueue(path: url.path)
        try source.backup(to: writer)
        try Self.migrator.migrate(writer)
        Self.log.info("database restored from \(url.lastPathComponent, privacy: .public)")
    }
}
