import Foundation
import GRDB
import ShizumiCore
import Testing

@testable import ShizumiStore

/// Answers git from fixture text and remembers what it was asked. No test starts git.
final class FakeGitRunner: GitRunner, @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [[String]] = []
    var branch: String? = "main"
    var log = ""

    var asked: [[String]] { lock.withLock { calls } }

    func run(_ arguments: [String], in directory: URL) async throws -> String {
        lock.withLock { calls.append(arguments) }
        if arguments.contains("symbolic-ref") {
            guard let branch else { throw LocalGitError.failed(128) }
            return branch + "\n"
        }
        return lock.withLock { log }
    }
}

@Suite("Local Git repositories in the store (O4)")
struct LocalGitStoreTests {
    let database: AppDatabase
    let workspace: Workspace
    let folder: URL
    let runner = FakeGitRunner()
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var context: ChangeContext { ChangeContext(now: now, source: "test") }

    init() throws {
        database = try AppDatabase.inMemory()
        workspace = try database.loadOrCreateWorkspace(now: now)
        folder = FileManager.default.temporaryDirectory.appending(path: "repo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    static func record(_ sha: String, _ message: String, files: [String] = [], at seconds: Int = 1_800_000_100)
        -> String
    {
        "\u{1e}\(sha)\u{1f}\(seconds)\u{1f}ana@example.com\u{1f}\(message)\n\u{1f}\n\n"
            + files.joined(separator: "\n") + "\n"
    }

    func sha(_ seed: Character) -> String { String(repeating: seed, count: 40) }

    func setUp() throws -> (Project, TaskItem) {
        let project = try database.createProject(named: "Site", in: workspace.id, context: context)
        var draft = TaskDraft(title: "Login")
        draft.projectId = project.id
        return (project, try database.createTask(draft, in: workspace.id, context: context))
    }

    func sync(at seconds: TimeInterval = 0) async throws -> IngestResult {
        var total = IngestResult()
        for target in try database.localSyncTargets(in: workspace.id) {
            let batch = try await database.readLocal(target, runner: runner, now: now + seconds)
            let result = try database.ingest(batch, into: target.repository.id, now: now + seconds)
            total.new += result.new
            total.unchanged += result.unchanged
        }
        return total
    }

    @Test("a linked folder is read as evidence of the project, linked by task and proposing, marked local")
    func linkAndRead() async throws {
        let (project, task) = try setUp()
        runner.log =
            Self.record(sha("a"), "TASK-\(task.number) login", files: ["Sources/Login.swift"])
            + Self.record(sha("b"), "TASK-\(task.number) notas", files: ["docs/login.md"])
        let repository = try await database.linkLocalRepository(
            at: folder, to: project.id, runner: runner, context: context)
        #expect(repository.isLocal && repository.externalId < 0 && repository.defaultBranch == "main")
        #expect(repository.bookmark != nil && repository.fullName == folder.lastPathComponent)

        var binding = try #require(try database.github(for: workspace.id).bindings.first)
        binding.excludePaths = ["docs"]
        try database.saveBinding(binding, context: context)
        #expect(try await sync().new == 1)

        let snapshot = try database.github(for: workspace.id)
        // The commit that only touches an excluded path is not stored; the other one is, local, without a URL.
        #expect(snapshot.evidence.map(\.externalId) == [sha("a")])
        #expect(snapshot.evidence.first?.url == "" && snapshot.evidence.first?.authorEmail == "ana@example.com")
        #expect(snapshot.links.map(\.taskId) == [task.id])
        #expect(snapshot.proposals.map(\.kind) == [.start])

        // Only reading commands were run, the second read from the cursor of the first.
        #expect(runner.asked.allSatisfy { $0.contains("log") || $0.contains("symbolic-ref") })
        #expect(try await sync(at: 60).new == 0)
        #expect(runner.asked.last?.contains { $0.hasPrefix("--since=") } == true)
    }

    @Test("a folder that is not a Git repository links nothing")
    func notARepository() async throws {
        let (project, _) = try setUp()
        runner.branch = nil
        await #expect(throws: GitHubError.notAGitRepository) {
            try await database.linkLocalRepository(at: folder, to: project.id, runner: runner, context: context)
        }
        #expect(try database.github(for: workspace.id).repositories.isEmpty)
    }

    @Test("the same commit on GitHub and in the local clone is one piece of evidence, kept by GitHub")
    func deduplicatesWithGitHub() async throws {
        let (project, task) = try setUp()
        runner.log = Self.record(sha("c"), "TASK-\(task.number) login")
        try await database.linkLocalRepository(at: folder, to: project.id, runner: runner, context: context)
        _ = try await sync()
        let local = try #require(try database.github(for: workspace.id).evidence.first)

        let access = RemoteAccess(
            userId: 101, login: "ana",
            grants: [
                RemoteAccess.Grant(
                    installationId: 9500, ownerAccountId: 500, ownerLogin: "clinica", ownerType: .organization,
                    permissions: ["contents": "read"],
                    repositories: [
                        RemoteAccess.Repository(
                            externalId: 9001, fullName: "clinica/site", ownerAccountId: 500, isPrivate: true,
                            defaultBranch: "main")
                    ])
            ])
        try database.saveConnection(access, method: .deviceFlow, in: workspace.id, context: context)
        let github = try #require(try database.github(for: workspace.id).repositories.first { !$0.isLocal })
        try database.saveBinding(
            RepositoryBinding(repositoryId: github.id, projectId: project.id, createdAt: now), context: context)
        let commit = RemoteCommit(
            sha: sha("c"), message: "TASK-\(task.number) login", authoredAt: local.occurredAt,
            author: RemoteActor(id: 101), url: "https://github.com/clinica/site/commit/\(sha("c"))", branch: "main")
        try database.ingest(RemoteBatch(commits: [commit], readAt: now + 30), into: github.id, now: now + 30)

        var snapshot = try database.github(for: workspace.id)
        #expect(snapshot.evidence.count == 1)
        let kept = try #require(snapshot.evidence.first)
        #expect(kept.id == local.id && kept.repositoryId == github.id && kept.attribution == .own)
        #expect(snapshot.links.map(\.evidenceId) == [local.id])
        #expect(snapshot.proposals.count == 1)

        // Reading the clone again does not bring the copy back.
        try database.write("test") { db in
            try db.execute(sql: "UPDATE externalRepository SET syncCursor = NULL WHERE host = 'local'")
        }
        #expect(try await sync(at: 60).unchanged == 1)
        snapshot = try database.github(for: workspace.id)
        #expect(snapshot.evidence.count == 1)

        // Ending the GitHub connection leaves the local repository readable.
        let connection = try #require(snapshot.connections.first)
        try database.disconnect(connection.id, context: context)
        #expect(try database.github(for: workspace.id).repositories.first { $0.isLocal }?.isAccessible == true)
        #expect(try database.localSyncTargets(in: workspace.id).count == 1)
    }

    @Test("an evidence ID of a connected delivery never lands in a local repository")
    func connectedSkipsLocal() async throws {
        let (project, _) = try setUp()
        let repository = try await database.linkLocalRepository(
            at: folder, to: project.id, runner: runner, context: context)
        let item = ConnectedEvidence(
            cursor: 1, installationId: 9500, repositoryId: repository.externalId, kind: .commit, externalId: sha("d"),
            sourceUpdatedAt: now, fields: .object(["message": .string("x"), "branch": .string("main")]))
        #expect(try database.ingestConnected([item], in: workspace.id, now: now) == IngestResult())
    }

    @Test("the git of this Mac runs with a time limit and reports a failed exit")
    func processRunner() async throws {
        let echo = ProcessGitRunner(executable: URL(filePath: "/bin/echo"))
        #expect(try await echo.run(["log", "--x"], in: folder) == "log --x\n")
        let slow = ProcessGitRunner(executable: URL(filePath: "/bin/sleep"), timeout: 0.2)
        await #expect(throws: LocalGitError.timedOut) { try await slow.run(["5"], in: folder) }
        let failing = ProcessGitRunner(executable: URL(filePath: "/usr/bin/false"))
        await #expect(throws: LocalGitError.failed(1)) { try await failing.run([], in: folder) }
        await #expect(throws: LocalGitError.gitNotFound) {
            try await ProcessGitRunner(executable: nil).run([], in: folder)
        }
    }
}
