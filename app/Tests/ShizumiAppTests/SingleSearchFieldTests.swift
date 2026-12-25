import Foundation
import Testing

/// AppKit allows one search item per toolbar. A `.searchable` inside a page put a second one in the window
/// while two pages overlapped and crashed the app, so the field lives only in DestinationView.
@Suite("One search field per window")
struct SingleSearchFieldTests {
    @Test("only DestinationView declares .searchable among the window's pages")
    func searchableOnlyInDestination() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appending(path: "../../Sources/ShizumiApp").standardized
        let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(!files.isEmpty)
        let owners = try files.filter { try String(contentsOf: $0, encoding: .utf8).contains(".searchable(") }
            .map(\.lastPathComponent).sorted()
        #expect(owners == ["DestinationView.swift"])
    }
}
