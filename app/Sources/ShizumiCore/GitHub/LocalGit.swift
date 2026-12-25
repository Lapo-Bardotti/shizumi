import Foundation

/// Reading a Git repository in a folder of this Mac. Only `git log` and `git symbolic-ref` are run,
/// each with a fixed argument list, so nothing in the repository is written, fetched or pushed.
public enum LocalGit {
    /// At most this many commits per branch and read; a first read of a long history keeps the newest.
    public static let maxCommits = 500

    // The repository's own config could start programs (fsmonitor, gpg) or change the paths printed.
    static let safety = ["--no-pager", "-c", "core.fsmonitor=false", "-c", "core.quotePath=false"]

    /// The branch checked out, used as the default branch of the repository.
    public static let currentBranchArguments = safety + ["symbolic-ref", "--quiet", "--short", "HEAD"]

    /// Commits of one local branch, newest first, from `since` on (commit date, as GitHub's `since`).
    public static func logArguments(branch: String, since: Date?) -> [String] {
        safety + [
            "log", "--no-show-signature", "--no-color", "--no-ext-diff", "--no-textconv", "--encoding=UTF-8",
            "--max-count=\(maxCommits)", "--name-only", "--format=%x1e%H%x1f%at%x1f%ae%x1f%B%x1f",
        ]
            + (since.map { ["--since=\($0.formatted(.iso8601))"] } ?? [])
            // Under refs/heads/ and after --end-of-options a branch typed as "--output=x" stays a branch name.
            + ["--end-of-options", "refs/heads/\(branch)", "--"]
    }

    /// The output of `logArguments` as commits read from `branch`. A record that does not parse is skipped.
    public static func commits(fromLog output: String, branch: String) -> [RemoteCommit] {
        output.split(separator: "\u{1e}").compactMap { record in
            let parts = record.split(separator: "\u{1f}", maxSplits: 3, omittingEmptySubsequences: false)
            guard parts.count == 4,
                parts[0].count == 40 || parts[0].count == 64, parts[0].allSatisfy(\.isHexDigit),
                let seconds = TimeInterval(parts[1])
            else { return nil }
            // The message may itself hold the separator, so the file list starts after the last one.
            let rest = parts[3]
            let cut = rest.lastIndex(of: "\u{1f}") ?? rest.endIndex
            let files = cut == rest.endIndex ? [] : rest[rest.index(after: cut)...].split(separator: "\n")
            let email = parts[2].trimmingCharacters(in: .whitespaces)
            return RemoteCommit(
                sha: String(parts[0]), message: rest[..<cut].trimmingCharacters(in: .whitespacesAndNewlines),
                authoredAt: Date(timeIntervalSince1970: seconds), author: RemoteActor(),
                authorEmail: email.isEmpty ? nil : email, branch: branch, files: files.map(String.init))
        }
    }
}
