import CryptoKit
import Foundation
import GRDB
import ShizumiCore

/// Receipts and documents kept next to payments and charges. A file is data: nothing in it is
/// read as an instruction, and attaching one never registers or confirms a payment.
extension AppDatabase {
    /// Copies the file into the managed folder and records its checksum. When the same content was
    /// attached before, the earlier attachment comes back with the result so the person can review it.
    @discardableResult
    public func attach(
        fileAt url: URL, to target: AttachmentTarget, in workspaceID: Workspace.ID, context: ChangeContext
    ) throws -> AttachmentResult {
        guard let data = try? Data(contentsOf: url) else { throw FinanceError.attachmentUnreadable }
        let checksum = Self.checksum(data)
        let id = PaymentAttachment.ID()
        let stored = "finance-\(id)-\(url.lastPathComponent)"
        try FileManager.default.createDirectory(at: filesDirectory, withIntermediateDirectories: true)
        try data.write(to: filesDirectory.appending(path: stored), options: .atomic)
        do {
            return try write("finance.attachment.add") { db in
                var attachment = PaymentAttachment(
                    id: id, workspaceId: workspaceID, fileName: url.lastPathComponent, storedFileName: stored,
                    checksum: checksum, byteCount: data.count, createdAt: context.now)
                switch target {
                case .payment(let payment):
                    guard try Payment.fetchOne(db, id: payment) != nil else { throw FinanceError.paymentNotFound }
                    attachment.paymentId = payment
                case .receivable(let receivable):
                    guard try Receivable.fetchOne(db, id: receivable) != nil else {
                        throw FinanceError.receivableNotFound
                    }
                    attachment.receivableId = receivable
                }
                let duplicate = try PaymentAttachment.filter(
                    Column("workspaceId") == workspaceID && Column("checksum") == checksum
                ).order(Column("createdAt")).fetchOne(db)
                try attachment.insert(db)
                try Self.log(
                    db, context, workspaceID, "paymentAttachment", id.description, "finance.attachment.add")
                return AttachmentResult(attachment: attachment, duplicateOf: duplicate)
            }
        } catch {
            try? FileManager.default.removeItem(at: filesDirectory.appending(path: stored))
            throw error
        }
    }

    public func removeAttachment(_ id: PaymentAttachment.ID, context: ChangeContext) throws {
        let removed = try write("finance.attachment.remove") { db -> PaymentAttachment? in
            guard let attachment = try PaymentAttachment.fetchOne(db, id: id) else { return nil }
            try attachment.delete(db)
            try Self.log(
                db, context, attachment.workspaceId, "paymentAttachment", id.description, "finance.attachment.remove")
            return attachment
        }
        if let removed { try? FileManager.default.removeItem(at: attachmentURL(of: removed)) }
    }

    public func attachmentURL(of attachment: PaymentAttachment) -> URL {
        filesDirectory.appending(path: attachment.storedFileName)
    }

    /// Attachments whose file is missing or no longer matches its checksum. Run after a restore.
    public func attachmentIssues(for workspaceID: Workspace.ID) throws -> [PaymentAttachment] {
        try attachments(of: workspaceID).filter { attachment in
            guard let data = try? Data(contentsOf: attachmentURL(of: attachment)) else { return true }
            return Self.checksum(data) != attachment.checksum
        }
    }

    /// Copies every attachment file to `folder`, to travel with a database backup.
    public func backupAttachments(of workspaceID: Workspace.ID, to folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for attachment in try attachments(of: workspaceID) {
            let copy = folder.appending(path: attachment.storedFileName)
            try? FileManager.default.removeItem(at: copy)
            try FileManager.default.copyItem(at: attachmentURL(of: attachment), to: copy)
        }
    }

    /// Brings the files of a backup into the managed folder. Files already there are left alone.
    public func restoreAttachments(from folder: URL) throws {
        try FileManager.default.createDirectory(at: filesDirectory, withIntermediateDirectories: true)
        for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            let target = filesDirectory.appending(path: file.lastPathComponent)
            if !FileManager.default.fileExists(atPath: target.path) {
                try FileManager.default.copyItem(at: file, to: target)
            }
        }
    }

    private func attachments(of workspaceID: Workspace.ID) throws -> [PaymentAttachment] {
        try read { db in try PaymentAttachment.filter(Column("workspaceId") == workspaceID).fetchAll(db) }
    }

    static func checksum(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
