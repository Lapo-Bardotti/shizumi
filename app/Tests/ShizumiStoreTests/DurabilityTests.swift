import Foundation
import GRDB
import ShizumiCore
import Testing

@testable import ShizumiStore

private final class BundleMarker {}

/// A confirmed edit is never lost when the app is killed ("Operações").
@Suite("Durability", .serialized)
struct DurabilityTests {
    static func temporaryDatabase() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "pos-durability-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: "shizumi.sqlite")
    }

    /// The probe is built next to the test bundle by `swift build` and `swift test`.
    static var probe: URL? {
        let url = Bundle(for: BundleMarker.self).bundleURL.deletingLastPathComponent().appending(path: "ShizumiProbe")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    @Test("the database on disk is in WAL mode with a full sync on every commit")
    func configuration() throws {
        let url = try Self.temporaryDatabase()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let database = try AppDatabase.open(at: url)
        let (mode, sync) = try database.writer.read { db in
            (try String.fetchOne(db, sql: "PRAGMA journal_mode"), try Int.fetchOne(db, sql: "PRAGMA synchronous"))
        }
        #expect(mode == "wal")
        #expect(sync == 2)
    }

    @Test("a write that returned survives SIGKILL right after it, five times in a row")
    func killedAfterConfirmedWrite() throws {
        let probe = try #require(Self.probe, "ShizumiProbe was not built next to the tests")
        for round in 1...5 {
            let url = try Self.temporaryDatabase()
            defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
            let process = Process()
            let output = Pipe()
            process.executableURL = probe
            process.arguments = [url.path, "Escrita confirmada \(round)"]
            process.standardOutput = output
            try process.run()
            var line = ""
            while !line.contains("\n") {
                let data = output.fileHandleForReading.availableData
                if data.isEmpty { break }
                line += String(decoding: data, as: UTF8.self)
            }
            // Killed the moment the write is confirmed: no chance to checkpoint or close.
            kill(process.processIdentifier, SIGKILL)
            process.waitUntilExit()
            #expect(line.hasPrefix("confirmed "))
            #expect(process.terminationReason == .uncaughtSignal)

            let reopened = try AppDatabase.open(at: url)
            let titles = try reopened.writer.read { db in try String.fetchAll(db, sql: "SELECT title FROM task") }
            #expect(titles == ["Escrita confirmada \(round)"])
        }
    }
}
