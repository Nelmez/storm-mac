import Foundation

// StormUpdater: installs a downloaded Storm update from OUTSIDE Storm's App Sandbox.
//
// Why it exists: Storm runs in the App Sandbox, and macOS quarantines everything a
// sandboxed app writes, including the update it unpacked. An app without an Apple
// Developer ID is then refused at launch. This helper is a separate app (launched
// through LaunchServices, so it is not sandboxed) that clears the quarantine flag on
// the new copy, swaps it in for the old one and reopens Storm.
//
// Usage: StormUpdater <installed Storm.app> <new Storm.app> <pid of the running Storm>
// If anything goes wrong the old Storm is put back and reopened.

let logURL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Logs/StormUpdater.log")

func note(_ text: String) {
    let line = "\(ISO8601DateFormatter().string(from: Date())) \(text)\n"
    if let handle = try? FileHandle(forWritingTo: logURL) {
        handle.seekToEndOfFile()
        handle.write(Data(line.utf8))
        try? handle.close()
    } else {
        try? line.write(to: logURL, atomically: true, encoding: .utf8)
    }
}

@discardableResult
func run(_ path: String, _ args: [String]) -> Int32 {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { note("could not run \(path): \(error)"); return -1 }
    p.waitUntilExit()
    return p.terminationStatus
}

func notify(_ text: String) {
    run("/usr/bin/osascript", ["-e", "display notification \"\(text)\" with title \"Storm update\""])
}

func giveUp(_ reason: String, reopen target: URL) -> Never {
    note("FAILED: \(reason)")
    notify("The update did not install: \(reason) Storm was reopened as it was.")
    run("/usr/bin/open", [target.path])
    exit(1)
}

let fm = FileManager.default

/// macOS drops launch arguments when a sandboxed app opens another app, so Storm also
/// leaves them in request.plist inside the .StormUpdate-* folder next to the installed app.
/// This helper lives in Storm.app/Contents/Library/Helpers, which says where to look.
func requestFromFile() -> [String]? {
    let ownStorm = Bundle.main.bundleURL          // .../Storm.app/Contents/Library/Helpers/StormUpdater.app
        .deletingLastPathComponent()              // Helpers
        .deletingLastPathComponent()              // Library
        .deletingLastPathComponent()              // Contents
        .deletingLastPathComponent()              // Storm.app
    let folder = ownStorm.deletingLastPathComponent()
    let items = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
    let newest = items
        .filter { $0.lastPathComponent.hasPrefix(".StormUpdate-") }
        .sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a > b
        }
    for dir in newest {
        if let info = NSDictionary(contentsOf: dir.appendingPathComponent("request.plist")) as? [String: String],
           let t = info["target"], let s = info["staged"], let p = info["pid"] {
            return [t, s, p]
        }
    }
    note("no arguments and no request.plist next to \(ownStorm.path); reopening Storm")
    run("/usr/bin/open", [ownStorm.path])
    return nil
}

var params = Array(CommandLine.arguments.dropFirst())
if params.count != 3 {
    guard let fromFile = requestFromFile() else { exit(2) }
    params = fromFile
}
let target = URL(fileURLWithPath: params[0])
let staged = URL(fileURLWithPath: params[1])
let pid = Int32(params[2]) ?? 0
note("update start: target=\(target.path) staged=\(staged.path) pid=\(pid)")

// 1. Wait (up to 30 s) for the running Storm to quit.
var waited = 0
while pid > 0, kill(pid, 0) == 0, waited < 300 {
    usleep(100_000)
    waited += 1
}
if pid > 0, kill(pid, 0) == 0 { giveUp("Storm did not quit.", reopen: target) }

// 2. Both must be Storm, and the new copy must sit next to the old one (same volume).
guard Bundle(url: target)?.bundleIdentifier == "app.storm.mac",
      Bundle(url: staged)?.bundleIdentifier == "app.storm.mac" else {
    giveUp("The new copy is not a Storm app.", reopen: target)
}
guard staged.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL
        == target.deletingLastPathComponent().standardizedFileURL else {
    giveUp("The new copy is in the wrong place.", reopen: target)
}

// 3. Clear the quarantine flag on the whole new bundle.
let xattrStatus = run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", staged.path])
note("xattr exit \(xattrStatus)")
if xattrStatus != 0 { giveUp("Could not clear the download flag (exit \(xattrStatus)).", reopen: target) }

// 4. Swap: old app aside, new app in, roll back on failure.
let backup = target.deletingLastPathComponent().appendingPathComponent(".StormOld-\(UUID().uuidString)")
do { try fm.moveItem(at: target, to: backup) } catch {
    giveUp("Could not move the old app aside (\(error.localizedDescription)).", reopen: target)
}
do { try fm.moveItem(at: staged, to: target) } catch {
    try? fm.moveItem(at: backup, to: target)
    giveUp("Could not move the new app into place (\(error.localizedDescription)).", reopen: target)
}

// 5. Reopen, then tidy up.
let opened = run("/usr/bin/open", [target.path])
note("open exit \(opened)")
try? fm.removeItem(at: backup)
try? fm.removeItem(at: staged.deletingLastPathComponent())
note("update done")
exit(opened == 0 ? 0 : 1)
