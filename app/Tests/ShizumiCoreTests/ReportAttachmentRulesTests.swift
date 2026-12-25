import Foundation
import ShizumiCore
import Testing

@Suite("Report attachment rules")
struct ReportAttachmentRulesTests {
    @Test("the type comes from the first bytes, never from the name")
    func contentType() {
        #expect(ReportAttachmentRules.contentType(of: Data("%PDF-1.7\n".utf8)) == "application/pdf")
        #expect(
            ReportAttachmentRules.contentType(of: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0]))
                == "image/png")
        #expect(ReportAttachmentRules.contentType(of: Data([0xFF, 0xD8, 0xFF, 0xE0])) == "image/jpeg")
        #expect(ReportAttachmentRules.contentType(of: Data("<svg/>".utf8)) == nil)
        #expect(ReportAttachmentRules.contentType(of: Data()) == nil)
    }

    @Test("the name that goes out has no folders or control characters and fits the portal")
    func publicName() {
        #expect(ReportAttachmentRules.publicName("a/b\\c\u{0}d.pdf") == "a_b_c_d.pdf")
        #expect(ReportAttachmentRules.publicName("   ") == "anexo")
        #expect(ReportAttachmentRules.publicName(String(repeating: "x", count: 300)).count == 200)
    }
}
