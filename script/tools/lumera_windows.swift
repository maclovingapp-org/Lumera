// Prints "windowID<TAB>width<TAB>height<TAB>name" for on-screen Lumera windows (used by visual QA).
import CoreGraphics
import Foundation
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
// The sandboxed Open/Save panel is drawn by a system service on Lumera's behalf.
let owners: Set<String> = ["Lumera", "Open and Save Panel Service"]
for w in list where owners.contains(w[kCGWindowOwnerName as String] as? String ?? "") && (w[kCGWindowLayer as String] as? Int) == 0 {
    let b = w[kCGWindowBounds as String] as? [String: Double] ?? [:]
    print("\(w[kCGWindowNumber as String] ?? 0)\t\(Int(b["Width"] ?? 0))\t\(Int(b["Height"] ?? 0))\t\(w[kCGWindowName as String] ?? "")")
}
