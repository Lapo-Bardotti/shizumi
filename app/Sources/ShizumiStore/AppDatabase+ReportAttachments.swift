import Foundation
import GRDB
import ShizumiCore

/// Copies of files attached to client reports. The copy is taken when the person picks the
/// file and stays private until a published report lists it; delivery uploads it right before that report.
extension AppDatabase {
    /// Attaches a copy of the file at `url` to the report.
    @discardableResult
    public func attach(fileAt url: URL, toReport reportID: ClientReport.ID, context: ChangeContext) throws
        -> ReportAttachment
    {
        guard let data = try? Data(contentsOf: url) else { throw ClientError.attachmentUnreadable }
        guard data.count <= ReportAttachmentRules.maxBytes else { throw ClientError.attachmentTooLarge }
        guard let type = ReportAttachmentRules.contentType(of: data) else { throw ClientError.attachmentUnsupported }
        let id = ReportAttachment.ID()
        let attachment = ReportAttachment(
            id: id, reportId: reportID, fileName: ReportAttachmentRules.publicName(url.lastPathComponent),
            contentType: type, byteCount: data.count, checksum: Self.checksum(data), storedFileName: "report-\(id)",
            createdAt: context.now)
        return try insert(attachment, data: data, context: context)
    }

    /// Puts back an attachment removed before, with the same public id and content (undo).
    @discardableResult
    public func restore(_ attachment: ReportAttachment, data: Data, context: ChangeContext) throws -> ReportAttachment {
        guard Self.checksum(data) == attachment.checksum else { throw ClientError.attachmentUnreadable }
        return try insert(attachment, data: data, context: context)
    }

    private func insert(_ attachment: ReportAttachment, data: Data, context: ChangeContext) throws -> ReportAttachment {
        let file = reportAttachmentURL(of: attachment)
        try FileManager.default.createDirectory(at: filesDirectory, withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
        do {
            return try write("report.attachment.add") { db in
                guard var report = try ClientReport.fetchOne(db, id: attachment.reportId) else {
                    throw ClientError.reportNotFound
                }
                let count = try ReportAttachment.filter(Column("reportId") == report.id).fetchCount(db)
                guard count < ReportAttachmentRules.maxPerReport else { throw ClientError.tooManyAttachments }
                try attachment.insert(db)
                try Self.reopen(db, &report, context: context)
                try Self.log(
                    db, context, report.workspaceId(db), "clientReport", report.id.description, "report.attachment.add")
                return attachment
            }
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }

    /// Removes the attachment and its copy. Returns what was removed with its bytes, so it can be put back.
    @discardableResult
    public func removeReportAttachment(_ id: ReportAttachment.ID, context: ChangeContext) throws
        -> (attachment: ReportAttachment, data: Data)?
    {
        let removed = try write("report.attachment.remove") { db -> ReportAttachment? in
            guard let attachment = try ReportAttachment.fetchOne(db, id: id),
                var report = try ClientReport.fetchOne(db, id: attachment.reportId)
            else { return nil }
            try attachment.delete(db)
            try Self.reopen(db, &report, context: context)
            try Self.log(
                db, context, report.workspaceId(db), "clientReport", report.id.description, "report.attachment.remove")
            return attachment
        }
        guard let removed else { return nil }
        let file = reportAttachmentURL(of: removed)
        let data = (try? Data(contentsOf: file)) ?? Data()
        try? FileManager.default.removeItem(at: file)
        return (removed, data)
    }

    public func reportAttachmentURL(of attachment: ReportAttachment) -> URL {
        filesDirectory.appending(path: attachment.storedFileName)
    }

    /// What goes out changed: the report goes back to review, like a new cut. The version that is out stays
    /// out until it is published again.
    static func reopen(_ db: Database, _ report: inout ClientReport, context: ChangeContext) throws {
        if report.editorial != .withdrawn { report.editorial = .draft }
        report.updatedAt = context.now
        try report.update(db)
    }

    /// The references a report revision carries, oldest first. Nil without attachments, so a report that
    /// never had one keeps the payload it always had.
    static func attachmentRefs(_ db: Database, of report: ClientReport.ID) throws -> [ReportAttachmentRef]? {
        let files = try ReportAttachment.filter(Column("reportId") == report).order(Column("createdAt")).fetchAll(db)
        return files.isEmpty ? nil : files.map { ReportAttachmentRef(id: $0.publicId, sha256: $0.checksum) }
    }

    /// The uploads a report operation needs, read from the copies on disk. Nil when one is gone or no longer
    /// matches its hash: the portal would refuse the report, so it is not sent.
    func uploads(for refs: [ReportAttachmentRef], clientId: String, reportId: String) -> [(WireAttachment, Data)]? {
        let files = try? read { db in
            try ReportAttachment.filter(refs.map(\.id).contains(Column("publicId"))).fetchAll(db)
        }
        var uploads: [(WireAttachment, Data)] = []
        for ref in refs {
            guard let file = files?.first(where: { $0.publicId == ref.id && $0.checksum == ref.sha256 }),
                let data = try? Data(contentsOf: reportAttachmentURL(of: file)), Self.checksum(data) == ref.sha256
            else { return nil }
            uploads.append(
                (
                    WireAttachment(
                        id: file.publicId, clientId: clientId, reportId: reportId, fileName: file.fileName,
                        contentType: file.contentType, sha256: file.checksum), data
                ))
        }
        return uploads
    }
}
