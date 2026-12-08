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

let args = CommandLine.arguments
guard args.count == 4 else { note("bad arguments: \(args)"); exit(2) }
let target = URL(fileURLWithPath: args[1])
let staged = URL(fileURLWithPath: args[2])
let pid = Int32(args[3]) ?? 0
let fm = FileManager.default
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
