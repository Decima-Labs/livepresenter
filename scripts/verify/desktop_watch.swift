import AppKit
import CoreGraphics
import Foundation

// usage: swift scripts/verify/desktop_watch.swift <pid file> <stop file>
// Waits for a pid in the pid file, then every few milliseconds until the stop file appears, reads what the process
// shows on this Mac's desktop: its windows on screen, at any layer, how macOS lists it, in order, as [kind, samples] runs, and whether it is the front
// app. Prints one JSON summary, so a loop can prove a process never showed itself, not just that it didn't at the end.
guard CommandLine.arguments.count == 3 else {
    FileHandle.standardError.write("usage: swift scripts/verify/desktop_watch.swift <pid file> <stop file>\n".data(using: .utf8)!)
    exit(2)
}
let (pidFile, stopFile) = (CommandLine.arguments[1], CommandLine.arguments[2])
let files = FileManager.default
var pid: pid_t = 0
while pid == 0 {
    if let text = try? String(contentsOfFile: pidFile, encoding: .utf8), let read = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
        pid = read
    } else {
        usleep(200)
    }
}
func windows(_ option: CGWindowListOption) -> Int {
    let all = CGWindowListCopyWindowInfo(option, kCGNullWindowID) as? [[String: Any]] ?? []
    return all.filter { ($0[kCGWindowOwnerPID as String] as? Int) == Int(pid) }.count
}
func kind(_ app: NSRunningApplication?) -> String {
    switch app?.activationPolicy {
    case .regular: "Foreground"
    case .accessory: "UIElement"
    case .prohibited: "BackgroundOnly"
    default: "unlisted"
    }
}
let started = Date()
var samples = 0
var firstWindows = -1
var onScreen = 0
var front = 0
var kinds: [[Any]] = []
while !files.fileExists(atPath: stopFile) {
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.002))
    if samples == 0 { firstWindows = windows(.optionAll) }
    samples += 1
    onScreen = max(onScreen, windows(.optionOnScreenOnly))
    let now = kind(NSRunningApplication(processIdentifier: pid))
    if let last = kinds.last, last[0] as? String == now { kinds[kinds.count - 1][1] = (last[1] as! Int) + 1 } else { kinds.append([now, 1]) }
    if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid { front += 1 }
}
let summary: [String: Any] = [
    "pid": Int(pid), "samples": samples, "seconds": Date().timeIntervalSince(started),
    "windows_at_first_sample": firstWindows, "most_windows_on_screen": onScreen, "samples_as_front_app": front,
    "listed_as": kinds,
]
print(String(data: try JSONSerialization.data(withJSONObject: summary, options: [.sortedKeys]), encoding: .utf8)!)
