import Foundation
import ShizumiLocalization

/// A copy of a file attached to a report. It is taken when the person picks the file, so later
/// edits to the original never leave the Mac, and it reaches the portal only with a published report that
/// lists it (explicit selection of a copy, access checked on every download).
public struct ReportAttachment: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<ReportAttachment>

    public var id: ID
    public var reportId: ClientReport.ID
    /// The id the portal knows. The local id never leaves the Mac.
    public var publicId: String
    public var fileName: String
    public var contentType: String
    public var byteCount: Int
    /// SHA-256 of the copy, lower-case hex. The portal serves the file only under this hash.
    public var checksum: String
    public var storedFileName: String
    public var createdAt: Date

    public init(
        id: ID = ID(), reportId: ClientReport.ID, publicId: String = UUID().uuidString.lowercased(),
        fileName: String, contentType: String, byteCount: Int, checksum: String, storedFileName: String,
        createdAt: Date
    ) {
        self.id = id
        self.reportId = reportId
        self.publicId = publicId
        self.fileName = fileName
        self.contentType = contentType
        self.byteCount = byteCount
        self.checksum = checksum
        self.storedFileName = storedFileName
        self.createdAt = createdAt
    }
}

/// The portal's limits, checked on the Mac first so the person learns at once, not at delivery.
public enum ReportAttachmentRules {
    public static let maxBytes = 10 * 1024 * 1024
    public static let maxPerReport = 10

    /// The accepted type, recognised by the first bytes of the content, never by the name. Nil otherwise.
    public static func contentType(of data: Data) -> String? {
        let signatures: [(String, [UInt8])] = [
            ("application/pdf", [0x25, 0x50, 0x44, 0x46, 0x2D]),
            ("image/png", [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]),
            ("image/jpeg", [0xFF, 0xD8, 0xFF]),
        ]
        return signatures.first { data.starts(with: $0.1) }?.0
    }

    /// A name the portal accepts: no folders, no control characters, at most 200 characters.
    public static func publicName(_ name: String) -> String {
        let cleaned = String(
            name.unicodeScalars.map { scalar in
                CharacterSet.controlCharacters.contains(scalar) || scalar == "/" || scalar == "\\"
                    ? "_" : Character(scalar)
            }
        ).trimmingCharacters(in: .whitespaces)
        return String((cleaned.isEmpty ? L("anexo") : cleaned).prefix(200))
    }
}
