import Foundation
import Testing

/// Static half of the accessibility sweep (scripts/smoke/accessibility.js checks the running app): a control whose
/// only content is an SF Symbol, with no text and no accessibilityLabel, is read by VoiceOver as the
/// symbol's identifier, such as "square.and.arrow.up". The scan works on the source text, line by line,
/// with the layout `swift format` gives it.
enum AccessibilityScan {
    static func findings(in source: String, file: String) -> [String] {
        let lines = source.components(separatedBy: "\n")
        var found: [String] = []
        func report(_ index: Int, _ problem: String) { found.append("\(file):\(index + 1): \(problem)") }

        for (index, line) in lines.enumerated() {
            let code = line.trimmingCharacters(in: .whitespaces)
            if code.contains("Image(systemName:"), code.contains(".tag("), !names(code) {
                report(index, "picker or menu option is a bare symbol")
            }
            if code.contains("Label(\"\"") || code.contains("Button(\"\"") || code.contains("Toggle(\"\"") {
                report(index, "control with an empty title")
            }
            guard opensLabel(code) else { continue }
            let end = closingLine(lines, from: index)
            let body = lines[(index + 1)..<end]
            let chain = modifiers(lines, after: end, indent: indent(line))
            let isNamed = body.contains(where: names) || chain.contains { $0.contains(".accessibilityLabel(") }
            if body.contains(where: { $0.contains("Image(systemName:") }), !isNamed {
                report(index, "label is only a symbol: add text or .accessibilityLabel")
            }
            // The toolbar reads a menu's symbol name instead of its Label title (seen in the Schedule).
            if code.hasPrefix("} label: {"), control(lines, before: index)?.hasPrefix("Menu") == true,
                isInToolbar(lines, at: index), !chain.contains(where: { $0.contains(".accessibilityLabel(") })
            {
                report(index, "toolbar menu without .accessibilityLabel")
            }
        }
        return found
    }

    private static func names(_ code: String) -> Bool {
        ["Text(", "Label(", "Label {", ".accessibilityLabel("].contains { code.contains($0) }
    }

    /// A closure that draws the control's label: `} label: {`, or the trailing closure of
    /// `Button(action:)` and `Toggle(isOn:)`.
    private static func opensLabel(_ code: String) -> Bool {
        code.hasSuffix("{")
            && (code.hasPrefix("} label: {") || code.hasPrefix("label: {")
                || code.wholeMatch(of: /(Button\((role: [^,"]+, )?action: [^"]*\)|Toggle\(isOn: [^"]*\)) \{/) != nil)
    }

    private static func indent(_ line: String) -> Int { line.prefix { $0 == " " }.count }

    private static func depthChange(_ line: String) -> Int {
        let code = line.replacing(/"(\\.|[^"\\])*"/, with: "")
        return code.filter { $0 == "{" }.count - code.filter { $0 == "}" }.count
    }

    /// Index of the line that closes the closure opened at the end of `lines[start]`.
    private static func closingLine(_ lines: [String], from start: Int) -> Int {
        var depth = 1
        var index = start + 1
        while index < lines.count {
            depth += depthChange(lines[index])
            if depth <= 0 { return index }
            index += 1
        }
        return lines.count - 1
    }

    /// The modifiers applied to the control: the closing line itself and what follows it, more indented or
    /// starting with a dot.
    private static func modifiers(_ lines: [String], after end: Int, indent base: Int) -> [String] {
        var chain = [lines[end]]
        for line in lines.dropFirst(end + 1) {
            let code = line.trimmingCharacters(in: .whitespaces)
            guard indent(line) > base || code.hasPrefix(".") || code.hasPrefix("//") else { break }
            chain.append(line)
        }
        return chain
    }

    /// The statement that opened the control whose `} label: {` is at `index`: the line above at the same indent.
    private static func control(_ lines: [String], before index: Int) -> String? {
        let base = indent(lines[index])
        return lines[..<index].last { indent($0) == base && !$0.trimmingCharacters(in: .whitespaces).hasPrefix("}") }?
            .trimmingCharacters(in: .whitespaces)
    }

    private static func isInToolbar(_ lines: [String], at index: Int) -> Bool {
        var base = indent(lines[index])
        for line in lines[..<index].reversed() where !line.trimmingCharacters(in: .whitespaces).isEmpty {
            guard indent(line) < base else { continue }
            if line.contains("ToolbarItem") || line.contains(".toolbar") { return true }
            base = indent(line)
        }
        return false
    }
}

@Suite("Accessible names in the SwiftUI sources")
struct AccessibilityScanTests {
    static let modules = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "Sources")

    @Test("every control drawn with an SF Symbol has a name VoiceOver can read")
    func sources() throws {
        var findings: [String] = []
        for module in ["ShizumiApp", "ShizumiDesign"] {
            let folder = Self.modules.appending(path: module)
            let files = try #require(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil))
            for case let url as URL in files where url.pathExtension == "swift" {
                let path = url.path.replacing(Self.modules.path + "/", with: "")
                findings += AccessibilityScan.findings(in: try String(contentsOf: url, encoding: .utf8), file: path)
            }
        }
        #expect(findings.isEmpty, "\(findings.count) unnamed controls:\n\(findings.sorted().joined(separator: "\n"))")
    }

    @Test("the scan flags bare symbols and accepts named ones")
    func selfCheck() {
        let source = """
            Button(action: share) {
                Image(systemName: "square.and.arrow.up")
            }
            Button(action: share) {
                Image(systemName: "square.and.arrow.up")
            }
            .accessibilityLabel("Compartilhar")
            Button {
                open()
            } label: {
                HStack {
                    Image(systemName: "folder")
                    Text("Abrir")
                }
            }
            Picker("Ícone", selection: $icon) {
                ForEach(icons, id: \\.self) { Image(systemName: $0).tag($0) }
            }
            ToolbarItem {
                Menu {
                    Button("Um") {}
                } label: {
                    Label("Planejar", systemImage: "calendar")
                }
            }
            """
        #expect(
            AccessibilityScan.findings(in: source, file: "x") == [
                "x:1: label is only a symbol: add text or .accessibilityLabel",
                "x:17: picker or menu option is a bare symbol",
                "x:22: toolbar menu without .accessibilityLabel",
            ])
    }
}
