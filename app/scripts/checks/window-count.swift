// Prints how many windows of one process are on screen, then 1 if the screen is locked and 0 if not.
// Listing windows needs no permission.
import CoreGraphics

let pid = Int(CommandLine.arguments.dropFirst().first ?? "") ?? -1
let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
let count = windows.filter {
    ($0[kCGWindowOwnerPID as String] as? Int) == pid && ($0[kCGWindowLayer as String] as? Int) == 0
}.count
let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
print(count, (session["CGSSessionScreenIsLocked"] as? Bool) == true ? 1 : 0)
