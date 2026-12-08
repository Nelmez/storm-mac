import Foundation
import AppKit
import CryptoKit

/// A GitHub release that is newer than the running app.
struct ReleaseInfo: Equatable {
    let version: String
    let tag: String
    let notes: String
    let page: URL?
    let assetID: Int
    let assetName: String
    let assetSize: Int64
    let checksumAssetID: Int?
}

enum UpdateState: Equatable {
    case idle
    case checking
    case upToDate
    case available(ReleaseInfo)
    case downloading(ReleaseInfo, Double)
    case ready(ReleaseInfo)
    case installing
    case failed(String)
}

/// Checks the app's GitHub releases, downloads the newest build and swaps it in.
///
/// Flow (same contract the Android app follows, see docs/UPDATES.md):
///   1. GET /repos/{repo}/releases/latest  (a fine-grained, read-only token is needed
///      while the repository is private)
///   2. the release has `Storm-<version>.zip` and `Storm-<version>.zip.sha256`
///   3. download the zip through the asset API URL, check the SHA-256, unzip next to the
///      installed app, check it is Storm and newer ("ready")
///   4. "Restart to update": start the StormUpdater helper (outside the sandbox) and quit;
///      the helper clears macOS's quarantine flag, swaps the app in and reopens it
@MainActor
final class Updater: ObservableObject {
    @Published private(set) var state: UpdateState = .idle
    @Published private(set) var lastChecked: Date?
    /// One-shot message for the UI (result of a manual check, install fallback hints).
    @Published var notice: String?

    @Published var repo: String {
        didSet { UserDefaults.standard.set(repo, forKey: "updateRepo") }
    }
    @Published var autoCheck: Bool {
        didSet {
            UserDefaults.standard.set(autoCheck, forKey: "updateAutoCheck")
            schedule()
        }
    }
    @Published private(set) var hasToken: Bool = TokenStore.githubToken != nil

    static let defaultRepo = "Nelmez/storm-mac"
    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }
    static var currentBuild: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
    }

    private var staged: URL?
    private var timer: Timer?
    private var busy: Bool {
        switch state {
        case .checking, .downloading, .installing: return true
        default: return false
        }
    }

    init() {
        repo = UserDefaults.standard.string(forKey: "updateRepo") ?? Updater.defaultRepo
        autoCheck = UserDefaults.standard.object(forKey: "updateAutoCheck") as? Bool ?? true
        Self.purgeTemp()
    }

    // MARK: Scheduling

    /// Check shortly after launch, then every 6 hours while Storm is open.
    func start() {
        schedule()
        guard autoCheck else { return }
        Task {
            try? await Task.sleep(nanoseconds: 15 * 1_000_000_000)
            await checkNow(userInitiated: false)
        }
    }

    private func schedule() {
        timer?.invalidate()
        timer = nil
        guard autoCheck else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.checkNow(userInitiated: false) }
        }
    }

    func setGithubToken(_ value: String?) {
        TokenStore.setGithubToken(value)
        hasToken = TokenStore.githubToken != nil
    }

    // MARK: Check

    func checkNow(userInitiated: Bool) async {
        guard !busy else { return }
        // A finished download is kept; a manual check just tells the user it is waiting.
        if case .ready = state, !userInitiated { return }
        let previous = state
        state = .checking
        defer { lastChecked = Date() }

        guard Self.validRepo(repo) else {
            fail("The update repository should look like owner/name.", loud: userInitiated, previous: previous)
            return
        }

        do {
            var req = apiRequest("repos/\(repo)/releases/latest")
            req.httpMethod = "GET"
            let (data, response) = try await URLSession.shared.data(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            switch status {
            case 200: break
            case 404:
                fail(hasToken
                     ? "No releases found in \(repo), or the GitHub token can't read it."
                     : "Can't see releases in \(repo). If it's private, add a GitHub token in Settings → Updates.",
                     loud: userInitiated, previous: previous)
                return
            case 401:
                fail("GitHub rejected the token. It may have expired; make a new one in Settings → Updates.", loud: userInitiated, previous: previous)
                return
            case 403, 429:
                fail("GitHub is limiting requests right now. Try again in a while.", loud: userInitiated, previous: previous)
                return
            default:
                fail("GitHub answered \(status).", loud: userInitiated, previous: previous)
                return
            }

            guard let release = Self.parse(data) else {
                fail("The latest release has no Storm-<version>.zip file attached.", loud: userInitiated, previous: previous)
                return
            }

            if Self.isNewer(release.version, than: Self.currentVersion) {
                if let staged, FileManager.default.fileExists(atPath: staged.path), case .ready(let r) = previous, r == release {
                    state = previous
                    return
                }
                state = .available(release)
                if autoCheck || userInitiated { await download(release) }
            } else {
                state = .upToDate
                if userInitiated { notice = "Storm \(Self.currentVersion) is the latest version." }
            }
        } catch {
            fail("Couldn't reach GitHub (\(error.localizedDescription)).", loud: userInitiated, previous: previous)
        }
    }

    private func fail(_ message: String, loud: Bool, previous: UpdateState) {
        if loud {
            state = .failed(message)
            notice = message
        } else if case .ready = previous {
            // Background checks stay quiet: the Mac is often offline. Keep a finished download.
            state = previous
        } else {
            state = .idle
        }
    }

    // MARK: Download

    func download(_ release: ReleaseInfo) async {
        guard !busy || state == .available(release) else { return }
        state = .downloading(release, 0)
        do {
            var expectedHash: String?
            if let sumID = release.checksumAssetID {
                let sumFile = try await fetchAsset(sumID) { _ in }
                defer { try? FileManager.default.removeItem(at: sumFile) }
                let text = (try? String(contentsOf: sumFile, encoding: .utf8)) ?? ""
                if let first = text.split(whereSeparator: { $0.isWhitespace }).first, first.count == 64 {
                    expectedHash = first.lowercased()
                }
            }

            let zip = try await fetchAsset(release.assetID) { [weak self] fraction in
                Task { @MainActor in
                    guard let self, case .downloading(let r, _) = self.state, r == release else { return }
                    self.state = .downloading(r, fraction)
                }
            }
            defer { try? FileManager.default.removeItem(at: zip) }

            if let expectedHash {
                let actual = try await Task.detached { try Self.sha256(of: zip) }.value
                guard actual == expectedHash else {
                    throw UpdateError("The download is damaged (checksum doesn't match). Try again later.")
                }
            }

            // Unpack next to the installed app (same volume, so the helper can swap it in with
            // a rename). If that folder isn't writable we unpack in the temp folder instead
            // and fall back to the manual route at install time.
            let folder = Self.stagingFolder()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let unzip = try await run("/usr/bin/ditto", ["-x", "-k", zip.path, folder.path])
            guard unzip == 0 else { throw UpdateError("Couldn't unpack the update.") }

            let app = folder.appendingPathComponent("Storm.app")
            guard let bundle = Bundle(url: app),
                  bundle.bundleIdentifier == Bundle.main.bundleIdentifier,
                  let newVersion = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                  Self.isNewer(newVersion, than: Self.currentVersion) else {
                throw UpdateError("The download isn't a newer version of Storm.")
            }
            // Best effort: a broken signature would stop the new app from opening.
            if let status = try? await run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path]), status != 0 {
                throw UpdateError("The downloaded app's signature is invalid.")
            }

            if let old = staged { try? FileManager.default.removeItem(at: old.deletingLastPathComponent()) }
            staged = app
            state = .ready(release)
        } catch {
            let message = (error as? UpdateError)?.message ?? "Download failed (\(error.localizedDescription))."
            state = .failed(message)
        }
    }

    private func fetchAsset(_ id: Int, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let req = apiRequest("repos/\(repo)/releases/assets/\(id)", accept: "application/octet-stream")
        return try await AssetDownloader(progress: progress).download(req)
    }

    // MARK: Install

    /// Hands the new app to the StormUpdater helper (an unsandboxed app inside Storm) and quits.
    /// The helper waits for Storm to exit, clears the quarantine flag macOS puts on files a
    /// sandboxed app writes, swaps the apps and reopens Storm.
    func installAndRestart() async {
        guard case .ready(let release) = state, let staged else { return }
        state = .installing
        let target = Bundle.main.bundleURL
        let fm = FileManager.default
        let helper = target.appendingPathComponent("Contents/Library/Helpers/StormUpdater.app")
        let stagedNextToTarget = staged.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL
            == target.deletingLastPathComponent().standardizedFileURL

        if stagedNextToTarget, fm.fileExists(atPath: helper.path) {
            let params = [target.path, staged.path, String(ProcessInfo.processInfo.processIdentifier)]
            // macOS ignores launch arguments from a sandboxed app, so the helper reads them
            // from this file (it finds the .StormUpdate-* folder next to the installed app).
            let request: NSDictionary = ["target": params[0], "staged": params[1], "pid": params[2]]
            guard request.write(to: staged.deletingLastPathComponent().appendingPathComponent("request.plist"), atomically: true) else {
                state = .failed("Couldn't prepare the update for installing.")
                return
            }
            let config = NSWorkspace.OpenConfiguration()
            config.arguments = params
            config.activates = false
            config.createsNewApplicationInstance = true
            NSWorkspace.shared.openApplication(at: helper, configuration: config) { [weak self] _, error in
                guard let error else { return }
                DispatchQueue.main.async {
                    self?.state = .failed("Couldn't start the update helper (\(error.localizedDescription)).")
                }
            }
            // The helper has no AppKit run loop, so it never tells LaunchServices it finished
            // launching and the completion above only fires after a ~30 s timeout. Quit after a
            // moment instead (a launch error arrives well before that); the helper waits for us.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                if case .failed = self?.state { return }
                NSApp.terminate(nil)
            }
            return
        }

        // Manual route: put the new app in Downloads and show it.
        do {
            let downloads = fm.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
            let dest = downloads.appendingPathComponent("Storm \(release.version).app")
            try? fm.removeItem(at: dest)
            try fm.copyItem(at: staged, to: dest)
            NSWorkspace.shared.activateFileViewerSelecting([dest])
            notice = "Storm can't update itself from \(target.deletingLastPathComponent().path). The new version is in your Downloads folder: quit Storm, drag it over the old one, then in Terminal run: xattr -dr com.apple.quarantine /path/to/Storm.app, and open it."
            state = .ready(release)
        } catch {
            state = .failed("Couldn't install the update (\(error.localizedDescription)).")
        }
    }

    // MARK: Helpers

    private func apiRequest(_ path: String, accept: String = "application/vnd.github+json") -> URLRequest {
        // `defaults write app.storm.mac updateAPIBase http://127.0.0.1:8099` points the
        // updater at a local test server instead of GitHub.
        let base = UserDefaults.standard.string(forKey: "updateAPIBase") ?? "https://api.github.com"
        var req = URLRequest(url: URL(string: base + "/" + path)!)
        req.setValue(accept, forHTTPHeaderField: "Accept")
        req.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        req.setValue("Storm-Updater", forHTTPHeaderField: "User-Agent")
        if let token = TokenStore.githubToken { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        req.timeoutInterval = 30
        return req
    }

    private func run(_ path: String, _ args: [String]) async throws -> Int32 {
        try await withCheckedThrowingContinuation { cont in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: path)
            p.arguments = args
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            p.terminationHandler = { cont.resume(returning: $0.terminationStatus) }
            do { try p.run() } catch { cont.resume(throwing: error) }
        }
    }

    nonisolated static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 4 * 1024 * 1024), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func validRepo(_ s: String) -> Bool {
        s.range(of: #"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$"#, options: .regularExpression) != nil
    }

    /// "v0.2.10" is newer than "0.2.9"; missing parts count as 0.
    static func isNewer(_ a: String, than b: String) -> Bool {
        func parts(_ s: String) -> [Int] {
            s.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
                .split(separator: ".")
                .map { Int($0.prefix { $0.isNumber }) ?? 0 }
        }
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }

    static func parse(_ data: Data) -> ReleaseInfo? {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let tag = json["tag_name"] as? String,
              let assets = json["assets"] as? [[String: Any]] else { return nil }
        let version = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        guard let zip = assets.first(where: {
            let name = ($0["name"] as? String ?? "").lowercased()
            return name.hasSuffix(".zip") && name.contains("storm")
        }), let id = zip["id"] as? Int, let name = zip["name"] as? String else { return nil }
        let sum = assets.first { ($0["name"] as? String) == name + ".sha256" }
        return ReleaseInfo(version: version, tag: tag,
                           notes: (json["body"] as? String) ?? "",
                           page: (json["html_url"] as? String).flatMap(URL.init(string:)),
                           assetID: id, assetName: name,
                           assetSize: (zip["size"] as? NSNumber)?.int64Value ?? 0,
                           checksumAssetID: sum?["id"] as? Int)
    }

    /// A fresh hidden folder next to the installed app, or in the temp folder when the
    /// app's own folder can't be written to.
    private static func stagingFolder() -> URL {
        let fm = FileManager.default
        let appsFolder = Bundle.main.bundleURL.deletingLastPathComponent()
        if fm.isWritableFile(atPath: appsFolder.path) {
            return appsFolder.appendingPathComponent(".StormUpdate-\(UUID().uuidString)", isDirectory: true)
        }
        return fm.temporaryDirectory.appendingPathComponent("storm-update-\(UUID().uuidString)", isDirectory: true)
    }

    /// Removes leftovers of earlier updates (finished or abandoned).
    private static func purgeTemp() {
        let fm = FileManager.default
        let appsFolder = Bundle.main.bundleURL.deletingLastPathComponent()
        let places: [(URL, String)] = [(fm.temporaryDirectory, "storm-update-"),
                                       (appsFolder, ".StormUpdate-"), (appsFolder, ".StormOld-")]
        for (folder, prefix) in places {
            let items = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [])) ?? []
            for item in items where item.lastPathComponent.hasPrefix(prefix) {
                try? fm.removeItem(at: item)
            }
        }
    }
}

struct UpdateError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

/// Downloads one GitHub release asset. The request carries the GitHub token, but
/// GitHub answers with a redirect to a signed storage URL, and sending the token
/// there makes the storage host refuse the request, so it is stripped on redirects
/// to another host.
final class AssetDownloader: NSObject, URLSessionDownloadDelegate {
    private let progress: @Sendable (Double) -> Void
    private var continuation: CheckedContinuation<URL, Error>?
    private var session: URLSession?
    private var movedTo: URL?
    private var statusError: String?

    init(progress: @escaping @Sendable (Double) -> Void) {
        self.progress = progress
    }

    func download(_ request: URLRequest) async throws -> URL {
        try await withCheckedThrowingContinuation { cont in
            continuation = cont
            let s = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
            session = s
            s.downloadTask(with: request).resume()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesExpectedToWrite > 0 {
            progress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            statusError = status == 404 ? "GitHub couldn't find the file (is the token allowed to read this repository?)." : "GitHub answered \(status) for the download."
            return
        }
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("storm-update-\(UUID().uuidString).download")
        do {
            try FileManager.default.moveItem(at: location, to: dest)
            movedTo = dest
        } catch {
            statusError = "Couldn't save the download: \(error.localizedDescription)"
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        session.finishTasksAndInvalidate()
        let cont = continuation
        continuation = nil
        if let error {
            cont?.resume(throwing: error)
        } else if let movedTo {
            cont?.resume(returning: movedTo)
        } else {
            cont?.resume(throwing: UpdateError(statusError ?? "The download failed."))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        var next = request
        if request.url?.host != task.originalRequest?.url?.host {
            next.setValue(nil, forHTTPHeaderField: "Authorization")
        }
        completionHandler(next)
    }
}
