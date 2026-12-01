import CoreGraphics
import Foundation

guard CommandLine.arguments.count == 2, let pid = Int(CommandLine.arguments[1]) else {
    FileHandle.standardError.write("usage: swift scripts/verify/windows.swift <pid>\n".data(using: .utf8)!)
    exit(2)
}
let all = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
let mine = all.filter { ($0[kCGWindowOwnerPID as String] as? Int) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }
func sizes(onScreen: Bool) -> [[String: Int]] {
    mine.filter { (($0[kCGWindowIsOnscreen as String] as? Bool) ?? false) == onScreen }.compactMap { window in
        guard let bounds = window[kCGWindowBounds as String] as? [String: Double] else { return nil }
        return ["width": Int(bounds["Width"] ?? 0), "height": Int(bounds["Height"] ?? 0)]
    }
}
let json = try JSONSerialization.data(withJSONObject: ["windows": sizes(onScreen: true), "hidden": sizes(onScreen: false)])
print(String(data: json, encoding: .utf8)!)
