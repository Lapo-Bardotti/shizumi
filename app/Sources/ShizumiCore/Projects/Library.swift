import Foundation

/// A file of a project's library. Either a copy the app manages, or a link to an original
/// that the app never moves, renames or deletes.
public struct ProjectFile: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<ProjectFile>

    public enum Mode: String, Codable, Sendable, CaseIterable {
        case managedCopy, linkedOriginal
    }

    public enum IndexStatus: String, Codable, Sendable, CaseIterable {
        /// Waiting for its first reading.
        case pending
        case indexed
        /// The format is kept and opened, but its text is not read (images, Office, anything unknown).
        case notSupported
        /// The format is supported and the content could not be read as text.
        case unreadable
        /// The original is gone or access to it was revoked. The entry stays; search no longer cites it.
        case unavailable
    }

    public enum Format: String, Sendable {
        case markdown, text, pdf, image, office, other

        public var isIndexable: Bool { self == .markdown || self == .text || self == .pdf }
    }

    public var id: ID
    public var projectId: Project.ID
    public var name: String
    public var mode: Mode
    /// Name inside the managed library folder. Only for `managedCopy`.
    public var storedFileName: String?
    /// Security-scoped bookmark of the original. Only for `linkedOriginal`.
    public var bookmark: Data?
    /// Where the file came from, to show and to export as a reference. Never used to open it.
    public var originPath: String
    /// Logical folder inside the project, like "contratos/2026". Empty at the top.
    public var folder: String
    public var tags: [String]
    public var byteSize: Int?
    /// SHA-256 of the content as last read.
    public var checksum: String?
    /// Grows each time the content read differs from the one read before.
    public var revision: Int
    public var indexStatus: IndexStatus
    public var indexedAt: Date?
    public var version: Int
    public var addedAt: Date
    /// The followed Finder folder this link came from. Nil for files added one by one.
    public var folderLinkId: ProjectFolderLink.ID?

    public init(
        id: ID = ID(), projectId: Project.ID, name: String, mode: Mode, storedFileName: String? = nil,
        bookmark: Data? = nil, originPath: String, folder: String = "", tags: [String] = [], byteSize: Int? = nil,
        checksum: String? = nil, revision: Int = 0, indexStatus: IndexStatus = .pending, indexedAt: Date? = nil,
        version: Int = 1, addedAt: Date, folderLinkId: ProjectFolderLink.ID? = nil
    ) {
        self.id = id
        self.projectId = projectId
        self.name = name
        self.mode = mode
        self.storedFileName = storedFileName
        self.bookmark = bookmark
        self.originPath = originPath
        self.folder = folder
        self.tags = tags
        self.byteSize = byteSize
        self.checksum = checksum
        self.revision = revision
        self.indexStatus = indexStatus
        self.indexedAt = indexedAt
        self.version = version
        self.addedAt = addedAt
        self.folderLinkId = folderLinkId
    }

    public var format: Format { Format(fileName: name) }
}

extension ProjectFile.Format {
    public init(fileName: String) {
        switch (fileName as NSString).pathExtension.lowercased() {
        case "md", "markdown": self = .markdown
        case "txt", "text": self = .text
        case "pdf": self = .pdf
        case "png", "jpg", "jpeg", "heic", "gif", "tiff", "webp": self = .image
        case "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key": self = .office
        default: self = .other
        }
    }
}

/// Where inside a document a piece of text is, so an answer can cite it.
public enum ChunkLocation: Equatable, Sendable {
    case section(String)
    case line(Int)
    case page(Int)

    /// Stored form: `section:Title`, `line:12`, `page:3`.
    public var code: String {
        switch self {
        case .section(let title): "section:\(title)"
        case .line(let number): "line:\(number)"
        case .page(let number): "page:\(number)"
        }
    }

    public init?(code: String) {
        let parts = code.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        switch (parts[0], Int(parts[1])) {
        case ("section", _): self = .section(String(parts[1]))
        case ("line", let number?): self = .line(number)
        case ("page", let number?): self = .page(number)
        default: return nil
        }
    }
}

public struct TextChunk: Equatable, Sendable {
    public var location: ChunkLocation
    public var text: String

    public init(location: ChunkLocation, text: String) {
        self.location = location
        self.text = text
    }
}

/// Cuts text into pieces small enough to cite. Pure: reading files and PDF pages is the store's job.
public enum TextChunker {
    public static let maxCharacters = 1200

    /// Paragraphs, merged while they fit, each piece located by the line it starts on.
    public static func plain(_ text: String, maxCharacters: Int = maxCharacters) -> [TextChunk] {
        pieces(of: text, maxCharacters: maxCharacters).map { TextChunk(location: .line($0.line), text: $0.text) }
    }

    /// Like `plain`, but a piece is located by the heading it sits under. Text before the first
    /// heading is located by line.
    public static func markdown(_ text: String, maxCharacters: Int = maxCharacters) -> [TextChunk] {
        var result: [TextChunk] = []
        var heading: String?
        var body: [String] = []
        var firstLine = 1
        var lineNumber = 0
        func flush() {
            defer { body = [] }
            let found = pieces(of: body.joined(separator: "\n"), maxCharacters: maxCharacters)
            guard let heading else {
                result += found.map { TextChunk(location: .line(firstLine + $0.line - 1), text: $0.text) }
                return
            }
            // The title opens its section, so a search for a word of the heading finds the section,
            // even one that has no text yet.
            let texts = found.isEmpty ? [heading] : ["\(heading)\n\n\(found[0].text)"] + found.dropFirst().map(\.text)
            result += texts.map { TextChunk(location: .section(heading), text: $0) }
        }
        for line in text.components(separatedBy: .newlines) {
            lineNumber += 1
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#"), let title = headingTitle(trimmed) {
                flush()
                heading = title
                firstLine = lineNumber + 1
            } else {
                body.append(line)
            }
        }
        flush()
        return result
    }

    /// One chunk per page that has text, numbered from 1.
    public static func pages(_ pages: [String], maxCharacters: Int = maxCharacters) -> [TextChunk] {
        pages.enumerated().flatMap { index, page in
            pieces(of: page, maxCharacters: maxCharacters).map { TextChunk(location: .page(index + 1), text: $0.text) }
        }
    }

    /// `## Title` gives "Title". A line of only `#` marks, or `#tag` without a space, is not a heading.
    static func headingTitle(_ line: String) -> String? {
        let marks = line.prefix { $0 == "#" }
        guard marks.count <= 6, line.dropFirst(marks.count).first == " " else { return nil }
        let title = line.dropFirst(marks.count).trimmingCharacters(in: .whitespaces)
        return title.isEmpty ? nil : title
    }

    private static func pieces(of text: String, maxCharacters: Int) -> [(line: Int, text: String)] {
        var result: [(line: Int, text: String)] = []
        var current: [String] = []
        var currentLine = 1
        var paragraph: [String] = []
        var paragraphLine = 1
        var lineNumber = 0
        func closeParagraph() {
            guard !paragraph.isEmpty else { return }
            let joined = paragraph.joined(separator: "\n")
            let size = current.reduce(0) { $0 + $1.count + 2 }
            if !current.isEmpty, size + joined.count > maxCharacters {
                result.append((currentLine, current.joined(separator: "\n\n")))
                current = []
            }
            if current.isEmpty { currentLine = paragraphLine }
            current.append(joined)
            paragraph = []
        }
        for line in text.components(separatedBy: .newlines) {
            lineNumber += 1
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                closeParagraph()
            } else {
                if paragraph.isEmpty { paragraphLine = lineNumber }
                paragraph.append(line)
            }
        }
        closeParagraph()
        if !current.isEmpty { result.append((currentLine, current.joined(separator: "\n\n"))) }
        return result
    }
}

/// A search result with what is needed to cite it: which document, where in it, and which reading of it.
public struct SearchHit: Identifiable, Equatable, Sendable {
    public enum Source: Hashable, Sendable {
        case file(ProjectFile.ID)
        case note(ProjectNote.ID)
    }

    public var source: Source
    public var projectId: Project.ID
    /// File name or note title.
    public var title: String
    public var location: ChunkLocation?
    /// Revision of the file, or version of the note, the text was read from.
    public var revision: Int
    public var snippet: String
    /// Position of the piece inside its document, to tell two hits of the same document apart.
    public var ordinal: Int

    public init(
        source: Source, projectId: Project.ID, title: String, location: ChunkLocation?, revision: Int,
        snippet: String, ordinal: Int
    ) {
        self.source = source
        self.projectId = projectId
        self.title = title
        self.location = location
        self.revision = revision
        self.snippet = snippet
        self.ordinal = ordinal
    }

    public var id: String {
        switch source {
        case .file(let id): "file-\(id)-\(ordinal)"
        case .note(let id): "note-\(id)-\(ordinal)"
        }
    }
}

/// The logical folders of a library as a tree. Folders exist only as paths on the files.
public struct FileFolder: Identifiable, Equatable, Sendable {
    /// Full path from the top, like "contratos/2026". Empty for the top.
    public var path: String
    public var folders: [FileFolder]
    public var files: [ProjectFile]

    public var id: String { path }
    public var name: String { path.split(separator: "/").last.map(String.init) ?? "" }

    public static func tree(of files: [ProjectFile]) -> FileFolder {
        build(path: "", files: files.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
    }

    /// Trims, drops empty parts and normalises separators, so "a//b/ " and "a/b" are one folder.
    public static func normalized(_ path: String) -> String {
        path.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            .joined(separator: "/")
    }

    private static func build(path: String, files: [ProjectFile]) -> FileFolder {
        let prefix = path.isEmpty ? "" : path + "/"
        let here = files.filter { $0.folder == path }
        let below = files.filter { $0.folder.hasPrefix(prefix) && $0.folder != path }
        let names = Set(
            below.compactMap { $0.folder.dropFirst(prefix.count).split(separator: "/").first.map(String.init) })
        let folders = names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { name in
            let child = prefix + name
            return build(path: child, files: below.filter { $0.folder == child || $0.folder.hasPrefix(child + "/") })
        }
        return FileFolder(path: path, folders: folders, files: here)
    }
}

/// A web address kept in a project's hub. The app opens it in the browser and never fetches it.
public struct ProjectLink: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<ProjectLink>

    public var id: ID
    public var projectId: Project.ID
    /// What the person calls it. Empty shows the host of the address.
    public var title: String
    /// Always an address accepted by `address(from:)`.
    public var url: String
    public var addedAt: Date

    public init(id: ID = ID(), projectId: Project.ID, title: String = "", url: String, addedAt: Date) {
        self.id = id
        self.projectId = projectId
        self.title = title
        self.url = url
        self.addedAt = addedAt
    }

    public var displayTitle: String { title.isEmpty ? (URL(string: url)?.host() ?? url) : title }

    /// The address to keep: http or https with a host and no user or password in it. A bare host such as
    /// "example.com/a" gets https. Nil for anything else, so no file, script or app scheme is ever kept.
    public static func address(from text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return nil }
        let candidate = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let url = URL(string: candidate), let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https",
            let host = url.host(), host.contains(".") || host == "localhost", url.user == nil, url.password == nil
        else { return nil }
        return url.absoluteString
    }
}

/// A Finder folder followed by a project's hub. Its supported files are linked one by one,
/// under a logical folder with its name; each reading looks for files added since. Nothing in it is
/// ever moved, renamed or deleted.
public struct ProjectFolderLink: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<ProjectFolderLink>

    public var id: ID
    public var projectId: Project.ID
    /// The folder's own name, also the logical folder its files go under.
    public var name: String
    /// Security-scoped bookmark of the folder, which keeps the grant of the folder picker across launches.
    public var bookmark: Data
    /// Where the folder was, to show. Never used to open it.
    public var originPath: String
    public var addedAt: Date

    public init(
        id: ID = ID(), projectId: Project.ID, name: String, bookmark: Data, originPath: String, addedAt: Date
    ) {
        self.id = id
        self.projectId = projectId
        self.name = name
        self.bookmark = bookmark
        self.originPath = originPath
        self.addedAt = addedAt
    }
}

/// Which files of a followed folder go into the hub. Pure: listing the folder is the store's job.
public enum FolderScan {
    /// A fixed cap keeps a huge folder from flooding the library.
    public static let maxFiles = 500

    public struct Entry: Equatable, Sendable {
        /// Path inside the folder, like "atas/janeiro.md".
        public var relativePath: String
        /// Logical folder of the library entry, like "Projeto/atas".
        public var folder: String
    }

    /// The files to add: not hidden, not already linked, in path order, at most `maxFiles` in total.
    public static func newEntries(
        folderName: String, relativePaths: [String], alreadyLinked: Set<String>, maxFiles: Int = maxFiles
    ) -> [Entry] {
        let visible = relativePaths.filter { path in
            !path.split(separator: "/").contains { $0.hasPrefix(".") }
        }
        .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let room = max(maxFiles - alreadyLinked.count, 0)
        return visible.filter { !alreadyLinked.contains($0) }.prefix(room).map { path in
            let directory = (path as NSString).deletingLastPathComponent
            return Entry(
                relativePath: path,
                folder: FileFolder.normalized(directory.isEmpty ? folderName : "\(folderName)/\(directory)"))
        }
    }
}
