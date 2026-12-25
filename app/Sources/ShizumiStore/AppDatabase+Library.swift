import CryptoKit
import Foundation
import GRDB
import PDFKit
import ShizumiCore
import ShizumiLocalization

/// The file library of a project and the local text index over files and notes.
/// An original that was linked is only ever read: the app never moves, renames or deletes it.
extension AppDatabase {
    /// Where managed copies live, next to the database.
    public var libraryDirectory: URL { filesDirectory.appending(path: "Library", directoryHint: .isDirectory) }

    // MARK: Files

    /// Adds a file to the project, as a managed copy or as a link to the original, and reads its text.
    /// The whole file is read into memory.
    @discardableResult
    public func importFile(
        at url: URL, mode: ProjectFile.Mode, into projectID: Project.ID, folder: String = "",
        context: ChangeContext
    ) throws -> ProjectFile {
        let id = ProjectFile.ID()
        var file = ProjectFile(
            id: id, projectId: projectID, name: url.lastPathComponent, mode: mode, originPath: url.path,
            folder: FileFolder.normalized(folder), addedAt: context.now)
        switch mode {
        case .managedCopy:
            let stored = "\(id)-\(url.lastPathComponent)"
            try FileManager.default.createDirectory(at: libraryDirectory, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: libraryDirectory.appending(path: stored))
            file.storedFileName = stored
        case .linkedOriginal:
            file.bookmark = try Self.bookmark(of: url)
        }
        do {
            try write("project.file.import") { [file] db in
                let project = try Self.project(db, projectID)
                try file.insert(db)
                try Self.logOwned(
                    db, context, project, "file.\(mode == .managedCopy ? "copy" : "link")", id.description, file.name)
            }
        } catch {
            if let stored = file.storedFileName {
                try? FileManager.default.removeItem(at: libraryDirectory.appending(path: stored))
            }
            throw error
        }
        return try reindex(id, context: context)
    }

    /// Renames the entry or moves it between logical folders and tags. The file on disk is not touched.
    @discardableResult
    public func updateFile(
        _ id: ProjectFile.ID, context: ChangeContext, _ mutate: @Sendable (inout ProjectFile) -> Void
    ) throws -> ProjectFile {
        try write("project.file.update") { db in
            guard let old = try ProjectFile.fetchOne(db, id: id) else { throw ProjectError.fileNotFound }
            var edited = old
            mutate(&edited)
            var new = old
            new.name = edited.name.trimmingCharacters(in: .whitespacesAndNewlines)
            new.folder = FileFolder.normalized(edited.folder)
            new.tags = Self.normalized(edited.tags)
            guard !new.name.isEmpty else { throw WorkError.emptyTitle }
            guard new != old else { return old }
            new.version += 1
            try new.update(db)
            try Self.logOwned(db, context, try Self.project(db, old.projectId), "file.update", id.description, new.name)
            return new
        }
    }

    /// Takes the file out of the library with the text read from it. A managed copy is deleted;
    /// a linked original stays exactly where it is.
    @discardableResult
    public func removeFile(_ id: ProjectFile.ID, context: ChangeContext) throws -> ProjectFile {
        let file = try write("project.file.remove") { db in
            guard let file = try ProjectFile.fetchOne(db, id: id) else { throw ProjectError.fileNotFound }
            try db.execute(sql: "DELETE FROM documentChunk WHERE fileId = ?", arguments: [id])
            try file.delete(db)
            try Self.logOwned(
                db, context, try Self.project(db, file.projectId), "file.remove", id.description, file.name)
            return file
        }
        if let stored = file.storedFileName {
            try? FileManager.default.removeItem(at: libraryDirectory.appending(path: stored))
        }
        return file
    }

    // MARK: Finder folders

    /// Follows a Finder folder the person chose: keeps a bookmark of it and links each file inside, under a
    /// logical folder with its name. Nothing in the folder is ever moved, renamed or deleted.
    @discardableResult
    public func linkFolder(
        at url: URL, into projectID: Project.ID, context: ChangeContext
    ) throws -> ProjectFolderLink {
        let folder = ProjectFolderLink(
            projectId: projectID, name: url.lastPathComponent, bookmark: try Self.bookmark(of: url),
            originPath: url.path(percentEncoded: false), addedAt: context.now)
        try write("project.folder.link") { [folder] db in
            let project = try Self.project(db, projectID)
            try folder.insert(db)
            try Self.logOwned(db, context, project, "folder.link", folder.id.description, folder.name)
        }
        try syncFolder(folder.id, context: context)
        return folder
    }

    /// Links the files that appeared in a followed folder since its last reading and returns them, read.
    /// Throws `ProjectError.fileUnavailable` when the folder itself cannot be reached; the entries stay.
    @discardableResult
    public func syncFolder(_ id: ProjectFolderLink.ID, context: ChangeContext) throws -> [ProjectFile] {
        let (folder, files) = try read { db in
            (
                try ProjectFolderLink.fetchOne(db, id: id),
                try ProjectFile.filter(Column("folderLinkId") == id).fetchAll(db)
            )
        }
        guard let folder else { throw ProjectError.folderNotFound }
        var stale = false
        guard
            let url =
                (try? URL(
                    resolvingBookmarkData: folder.bookmark, options: .withSecurityScope, bookmarkDataIsStale: &stale))
                ?? (try? URL(resolvingBookmarkData: folder.bookmark, bookmarkDataIsStale: &stale))
        else { throw ProjectError.fileUnavailable }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue
        else { throw ProjectError.fileUnavailable }
        if stale, let renewed = try? Self.bookmark(of: url) {
            try write("project.folder.bookmark") { db in
                try db.execute(
                    sql: "UPDATE projectFolderLink SET bookmark = ?, originPath = ? WHERE id = ?",
                    arguments: [renewed, url.path(percentEncoded: false), id])
            }
        }

        // Same spelling for the folder and its files: links resolved, no trailing slash.
        func clean(_ path: String) -> String {
            var resolved = URL(filePath: path).resolvingSymlinksInPath().path(percentEncoded: false)
            while resolved.count > 1, resolved.hasSuffix("/") { resolved.removeLast() }
            return resolved
        }
        let root = clean(url.path(percentEncoded: false))
        func relative(_ path: String) -> String? {
            let resolved = clean(path)
            return resolved.hasPrefix(root + "/") ? String(resolved.dropFirst(root.count + 1)) : nil
        }
        var paths: [String] = []
        let walker = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants])
        while let child = walker?.nextObject() as? URL, paths.count < FolderScan.maxFiles * 4 {
            guard (try? child.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                let path = relative(child.path(percentEncoded: false))
            else { continue }
            paths.append(path)
        }
        let entries = FolderScan.newEntries(
            folderName: folder.name, relativePaths: paths,
            alreadyLinked: Set(files.compactMap { relative($0.originPath) }))
        guard !entries.isEmpty else { return [] }

        // The grant of the folder covers its files, so each one gets a bookmark of its own while it is held.
        let added = try entries.map { entry in
            let child = url.appending(path: entry.relativePath)
            return ProjectFile(
                projectId: folder.projectId, name: child.lastPathComponent, mode: .linkedOriginal,
                bookmark: try Self.bookmark(of: child), originPath: child.path(percentEncoded: false),
                folder: entry.folder, addedAt: context.now, folderLinkId: id)
        }
        try write("project.folder.sync") { [added] db in
            let project = try Self.project(db, folder.projectId)
            for file in added { try file.insert(db) }
            try Self.logOwned(
                db, context, project, "folder.sync", id.description, L("{1}: {2} arquivo(s)", folder.name, added.count))
        }
        return try added.map { try reindex($0.id, context: context) }
    }

    /// Stops following the folder and takes its files out of the library with the text read from them.
    /// The folder and its files stay exactly where they are.
    @discardableResult
    public func unlinkFolder(_ id: ProjectFolderLink.ID, context: ChangeContext) throws -> ProjectFolderLink {
        try write("project.folder.unlink") { db in
            guard let folder = try ProjectFolderLink.fetchOne(db, id: id) else { throw ProjectError.folderNotFound }
            // The files and their indexed text go with it, through the cascades of the schema.
            try folder.delete(db)
            try Self.logOwned(
                db, context, try Self.project(db, folder.projectId), "folder.unlink", id.description, folder.name)
            return folder
        }
    }

    // MARK: Links

    /// Keeps a web address in the project's hub. Only http and https with a host are accepted; an address
    /// already kept in the project is returned as it is, not added twice.
    @discardableResult
    public func addLink(
        _ text: String, title: String = "", to projectID: Project.ID, context: ChangeContext
    ) throws -> ProjectLink {
        guard let url = ProjectLink.address(from: text) else { throw ProjectError.invalidLink }
        let link = ProjectLink(
            projectId: projectID, title: title.trimmingCharacters(in: .whitespacesAndNewlines), url: url,
            addedAt: context.now)
        return try write("project.link.add") { [link] db in
            let project = try Self.project(db, projectID)
            if let kept = try ProjectLink.filter(Column("projectId") == projectID && Column("url") == url).fetchOne(db)
            {
                return kept
            }
            try link.insert(db)
            try Self.logOwned(db, context, project, "link.add", link.id.description, link.displayTitle)
            return link
        }
    }

    /// Takes the address out of the hub. Nothing on the web is touched.
    @discardableResult
    public func removeLink(_ id: ProjectLink.ID, context: ChangeContext) throws -> ProjectLink {
        try write("project.link.remove") { db in
            guard let link = try ProjectLink.fetchOne(db, id: id) else { throw ProjectError.linkNotFound }
            try link.delete(db)
            try Self.logOwned(
                db, context, try Self.project(db, link.projectId), "link.remove", id.description, link.displayTitle)
            return link
        }
    }

    /// Runs `body` with a readable URL of the file: the managed copy, or the original through its bookmark.
    /// A bookmark gone stale is renewed. When the file cannot be reached, the entry is marked unavailable,
    /// its text leaves the index, and `ProjectError.fileUnavailable` is thrown; the entry itself stays.
    public func withFile<T>(_ file: ProjectFile, _ body: (URL) throws -> T) throws -> T {
        guard let (url, renewed) = Self.resolve(file, in: libraryDirectory) else {
            try markUnavailable(file.id)
            throw ProjectError.fileUnavailable
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard FileManager.default.isReadableFile(atPath: url.path) else {
            try markUnavailable(file.id)
            throw ProjectError.fileUnavailable
        }
        if let renewed {
            try write("project.file.bookmark") { db in
                try db.execute(
                    sql: "UPDATE projectFile SET bookmark = ?, originPath = ? WHERE id = ?",
                    arguments: [renewed, url.path, file.id])
            }
        }
        return try body(url)
    }

    // MARK: Index

    /// Reads the file again. Unchanged content is left alone; changed content replaces the indexed text
    /// and gets a new revision. Formats whose text is not read are recorded as such, never guessed.
    @discardableResult
    public func reindex(_ id: ProjectFile.ID, context: ChangeContext) throws -> ProjectFile {
        guard let file = try read({ db in try ProjectFile.fetchOne(db, id: id) }) else {
            throw ProjectError.fileNotFound
        }
        let reading: (data: Data, chunks: [TextChunk]?)
        do {
            reading = try withFile(file) { url in
                let data = try Data(contentsOf: url)
                return (data, Self.chunks(of: data, format: file.format))
            }
        } catch ProjectError.fileUnavailable {
            return try read { db in try ProjectFile.fetchOne(db, id: id) } ?? file
        }
        let checksum = SHA256.hash(data: reading.data).map { String(format: "%02x", $0) }.joined()
        return try write("project.file.index") { db in
            guard var current = try ProjectFile.fetchOne(db, id: id) else { throw ProjectError.fileNotFound }
            let settled: Set<ProjectFile.IndexStatus> = [.indexed, .notSupported, .unreadable]
            if current.checksum == checksum, settled.contains(current.indexStatus) { return current }
            if current.checksum != checksum { current.revision += 1 }
            current.checksum = checksum
            current.byteSize = reading.data.count
            current.indexedAt = context.now
            current.indexStatus =
                !current.format.isIndexable ? .notSupported : reading.chunks == nil ? .unreadable : .indexed
            try current.update(db)
            try db.execute(sql: "DELETE FROM documentChunk WHERE fileId = ?", arguments: [id])
            for (ordinal, chunk) in (reading.chunks ?? []).enumerated() {
                try DocumentChunkRecord(
                    projectId: current.projectId, fileId: id, ordinal: ordinal, location: chunk.location.code,
                    text: chunk.text, revision: current.revision
                ).insert(db)
            }
            return current
        }
    }

    /// Reads again every file of the project and returns them as they are now.
    @discardableResult
    public func reindexFiles(in projectID: Project.ID, context: ChangeContext) throws -> [ProjectFile] {
        let (ids, folders) = try read { db in
            (
                try ProjectFile.ID.fetchAll(
                    db, sql: "SELECT id FROM projectFile WHERE projectId = ? ORDER BY name", arguments: [projectID]),
                try ProjectFolderLink.ID.fetchAll(
                    db, sql: "SELECT id FROM projectFolderLink WHERE projectId = ? ORDER BY name",
                    arguments: [projectID])
            )
        }
        var files = try ids.map { try reindex($0, context: context) }
        // A folder out of reach adds nothing; its files already said so in their own reading above.
        for folder in folders { files += (try? syncFolder(folder, context: context)) ?? [] }
        return files
    }

    /// Full-text search over the indexed files and the notes, best match first. Every hit says which
    /// document, where in it and which reading of it, so it can be cited.
    public func search(
        _ text: String, in workspaceID: Workspace.ID, project projectID: Project.ID? = nil, limit: Int = 30
    ) throws -> [SearchHit] {
        guard let pattern = FTS5Pattern(matchingAllPrefixesIn: text) else { return [] }
        return try read { db in
            var arguments: StatementArguments = [pattern, workspaceID]
            if let projectID { arguments += [projectID] }
            arguments += [limit]
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT c.projectId, c.fileId, c.noteId, c.ordinal, c.location, c.revision,
                        COALESCE(f.name, n.title) AS title,
                        snippet(documentChunkText, 0, '', '', '…', 24) AS snippet
                    FROM documentChunkText
                    JOIN documentChunk c ON c.id = documentChunkText.rowid
                    JOIN project p ON p.id = c.projectId
                    LEFT JOIN projectFile f ON f.id = c.fileId
                    LEFT JOIN projectNote n ON n.id = c.noteId
                    WHERE documentChunkText MATCH ? AND p.workspaceId = ?
                        \(projectID == nil ? "" : "AND c.projectId = ?")
                    ORDER BY bm25(documentChunkText), c.id LIMIT ?
                    """, arguments: arguments)
            return rows.compactMap { row -> SearchHit? in
                let fileID: ProjectFile.ID? = row["fileId"]
                let noteID: ProjectNote.ID? = row["noteId"]
                guard let source = fileID.map(SearchHit.Source.file) ?? noteID.map(SearchHit.Source.note) else {
                    return nil
                }
                let location: String? = row["location"]
                return SearchHit(
                    source: source, projectId: row["projectId"], title: row["title"],
                    location: location.flatMap(ChunkLocation.init(code:)), revision: row["revision"],
                    snippet: row["snippet"], ordinal: row["ordinal"])
            }
        }
    }

    // MARK: Plumbing

    static func index(_ db: Database, note: ProjectNote) throws {
        try db.execute(sql: "DELETE FROM documentChunk WHERE noteId = ?", arguments: [note.id])
        for (ordinal, chunk) in TextChunker.markdown(note.body).enumerated() {
            try DocumentChunkRecord(
                projectId: note.projectId, noteId: note.id, ordinal: ordinal, location: chunk.location.code,
                text: chunk.text, revision: note.version
            ).insert(db)
        }
    }

    /// Nil when the format is supported and the content is not text; an empty list for formats not read.
    static func chunks(of data: Data, format: ProjectFile.Format) -> [TextChunk]? {
        switch format {
        case .markdown: String(data: data, encoding: .utf8).map { TextChunker.markdown($0) }
        case .text: String(data: data, encoding: .utf8).map { TextChunker.plain($0) }
        case .pdf:
            PDFDocument(data: data).map { document in
                TextChunker.pages((0..<document.pageCount).map { document.page(at: $0)?.string ?? "" })
            }
        case .image, .office, .other: []
        }
    }

    private func markUnavailable(_ id: ProjectFile.ID) throws {
        try write("project.file.unavailable") { db in
            try db.execute(sql: "DELETE FROM documentChunk WHERE fileId = ?", arguments: [id])
            try db.execute(
                sql: "UPDATE projectFile SET indexStatus = ? WHERE id = ?",
                arguments: [ProjectFile.IndexStatus.unavailable.rawValue, id])
        }
    }

    /// A bookmark that keeps the grant given by the file picker across launches of the sandboxed app.
    /// Outside a sandbox the scope option is refused, and a plain bookmark does the same job.
    static func bookmark(of url: URL) throws -> Data {
        if let scoped = try? url.bookmarkData(options: .withSecurityScope) { return scoped }
        return try url.bookmarkData()
    }

    /// The URL to read and, when the bookmark was stale, the renewed bookmark to store.
    static func resolve(_ file: ProjectFile, in library: URL) -> (url: URL, renewed: Data?)? {
        switch file.mode {
        case .managedCopy:
            return file.storedFileName.map { (library.appending(path: $0), nil) }
        case .linkedOriginal:
            guard let bookmark = file.bookmark else { return nil }
            var stale = false
            let url =
                (try? URL(resolvingBookmarkData: bookmark, options: .withSecurityScope, bookmarkDataIsStale: &stale))
                ?? (try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale))
            guard let url else { return nil }
            guard stale else { return (url, nil) }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            return (url, try? Self.bookmark(of: url))
        }
    }
}
