import Foundation
import GRDB
import ShizumiCore

/// Runs git with a fixed argument list in a folder and returns what it printed. Tests answer from fixtures.
public protocol GitRunner: Sendable {
    func run(_ arguments: [String], in directory: URL) async throws -> String
}

public enum LocalGitError: Error, Equatable, Sendable {
    /// The folder of the repository can no longer be reached (moved, deleted or without access).
    case unreachable
    case gitNotFound
    case failed(Int32)
    case timedOut
}

/// The git of this Mac, started directly: no shell, a minimal environment and a time limit.
public struct ProcessGitRunner: GitRunner {
    // The /usr/bin/git shim goes through xcrun, which refuses to run inside the App Sandbox.
    public static var installed: URL? {
        [
            "/Library/Developer/CommandLineTools/usr/bin/git", "/Applications/Xcode.app/Contents/Developer/usr/bin/git",
            "/opt/homebrew/bin/git", "/usr/local/bin/git", "/usr/bin/git",
        ]
        .first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(filePath: $0) }
    }

    public var executable: URL?
    public var timeout: TimeInterval

    public init(
        executable: URL? = installed,
        timeout: TimeInterval = 15
    ) {
        self.executable = executable
        self.timeout = timeout
    }

    public func run(_ arguments: [String], in directory: URL) async throws -> String {
        guard let executable else { throw LocalGitError.gitNotFound }
        let timeout = timeout
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(
                    with: Result { try Self.run(executable, arguments, in: directory, timeout: timeout) })
            }
        }
    }

    static func run(_ executable: URL, _ arguments: [String], in directory: URL, timeout: TimeInterval) throws
        -> String
    {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = directory
        // Nothing inherited: no GIT_DIR from outside, no prompt, no system or global config, no index refresh.
        process.environment = [
            "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_TERMINAL_PROMPT": "0",
            "GIT_OPTIONAL_LOCKS": "0", "LC_ALL": "C",
        ]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let deadline = DispatchWorkItem { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        deadline.cancel()
        if process.terminationReason == .uncaughtSignal { throw LocalGitError.timedOut }
        guard process.terminationStatus == 0 else { throw LocalGitError.failed(process.terminationStatus) }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Local Git repositories: a folder of this Mac read with git, read-only, and stored as a repository of
/// host `local`, so its commits go through the same bindings, paths, attribution and proposals as GitHub's.
extension AppDatabase {
    /// Links the repository in the folder to the project. Linking the same folder again reuses its row.
    @discardableResult
    public func linkLocalRepository(
        at url: URL, to projectID: Project.ID, runner: any GitRunner, context: ChangeContext
    ) async throws -> ExternalRepository {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let branch: String
        do {
            branch = try await runner.run(LocalGit.currentBranchArguments, in: url)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } catch LocalGitError.gitNotFound {
            throw LocalGitError.gitNotFound
        } catch {
            throw GitHubError.notAGitRepository
        }
        guard !branch.isEmpty else { throw GitHubError.notAGitRepository }
        let bookmark = try Self.bookmark(of: url)
        let path = url.path(percentEncoded: false)
        let repository = try write("github.local.link") { db in
            let project = try Self.project(db, projectID)
            let local = Column("workspaceId") == project.workspaceId && Column("host") == ExternalRepository.localHost
            let lowest =
                try Int64.fetchOne(
                    db, sql: "SELECT MIN(externalId) FROM externalRepository WHERE workspaceId = ? AND host = ?",
                    arguments: [project.workspaceId, ExternalRepository.localHost]) ?? 0
            var repository =
                try ExternalRepository.filter(local && Column("originPath") == path).fetchOne(db)
                ?? ExternalRepository(
                    workspaceId: project.workspaceId, host: ExternalRepository.localHost,
                    externalId: min(lowest, 0) - 1,
                    fullName: url.lastPathComponent, ownerAccountId: 0, isPrivate: true, defaultBranch: branch,
                    createdAt: context.now)
            repository.bookmark = bookmark
            repository.originPath = path
            repository.isMonitored = true
            repository.lastError = nil
            try repository.save(db)
            return repository
        }
        try saveBinding(
            RepositoryBinding(repositoryId: repository.id, projectId: projectID, createdAt: context.now),
            context: context)
        return repository
    }

    /// The local repositories a sync reads: monitored and serving at least one project.
    public func localSyncTargets(in workspaceID: Workspace.ID) throws -> [SyncTarget] {
        try read { db in
            try ExternalRepository.filter(
                Column("workspaceId") == workspaceID && Column("host") == ExternalRepository.localHost
                    && Column("isMonitored") == true
            )
            .order(Column("fullName")).fetchAll(db)
            .compactMap { try Self.target(db, $0) }
        }
    }

    /// Reads the commits of the target's branches since its cursor, with the files each one changed, so
    /// included and excluded paths apply as for GitHub. The result goes to `ingest`.
    public func readLocal(_ target: SyncTarget, runner: any GitRunner, now: Date) async throws -> RemoteBatch {
        let repository = target.repository
        var stale = false
        guard let bookmark = repository.bookmark,
            let url =
                (try? URL(resolvingBookmarkData: bookmark, options: .withSecurityScope, bookmarkDataIsStale: &stale))
                ?? (try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale))
        else { throw LocalGitError.unreachable }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
            throw LocalGitError.unreachable
        }
        if stale, let renewed = try? Self.bookmark(of: url) {
            try write("github.local.bookmark") { db in
                try db.execute(
                    sql: "UPDATE externalRepository SET bookmark = ?, originPath = ? WHERE id = ?",
                    arguments: [renewed, url.path(percentEncoded: false), repository.id])
            }
        }
        var commits: [RemoteCommit] = []
        for branch in target.branches {
            let output = try await runner.run(
                LocalGit.logArguments(branch: branch, since: repository.syncCursor), in: url)
            // A commit reachable from two read branches keeps the first branch it was seen on.
            commits += LocalGit.commits(fromLog: output, branch: branch).filter { commit in
                !commits.contains { $0.sha == commit.sha }
            }
        }
        return RemoteBatch(commits: commits, readAt: now)
    }
}
