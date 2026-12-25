import AppKit
import ShizumiApp

// Usage: swift run ShizumiSnapshots [output folder] [scene name prefix] [-AppleLanguages '(en)' -AppleLocale en_US]
// The -Apple… pairs set the language and date formats of this run; they are not positional arguments.
var positional: [String] = []
var rest = CommandLine.arguments.dropFirst()[...]
while let argument = rest.popFirst() {
    if argument.hasPrefix("-Apple") { _ = rest.popFirst() } else { positional.append(argument) }
}
let folder = URL(filePath: positional.first ?? "build/snapshots")
NSApplication.shared.setActivationPolicy(.prohibited)
try MainActor.assumeIsolated { try Snapshots.renderAll(to: folder, only: positional.dropFirst().first) }
