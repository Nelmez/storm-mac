import Foundation
import AppKit
import Combine
import CryptoKit
import QuickLookThumbnailing

/// Storm Drive extras on the Mac, matching the Android app (docs/DRIVE-EXTRAS.md):
///
/// * **Keep on this Mac**: pin a file or a folder (subfolders included). Pinned bytes live in
///   Application Support/Storm/offline/<recordId>/<storedName>, which macOS never purges, and are
///   downloaded after each sync.
/// * **Folder backup**: the Mac's side of photo backup. Folders you pick are copied into Drive under
///   "/Mac backup/<folder>/…" every 15 minutes; changed files are re-uploaded, nothing is ever deleted,
///   and files already in Drive (same sha256) are skipped.
/// * **Thumbnails** for the Photos grid.
@MainActor
final class DriveExtras: ObservableObject {
    struct BackupFolder: Codable, Identifiable, Hashable {
        var id: String
        var name: String
        var path: String
        var bookmark: Data
    }

    private struct LedgerEntry: Codable {
        var size: Int64
        var modified: Double
        var recordID: String
        var sha256: String
    }

    static let backupRoot = "/Mac backup"
    static let maxUpload: Int64 = 2 * 1024 * 1024 * 1024

    private unowned let store: AppStore
    private var forward: AnyCancellable?
    private var reconcileTask: Task<Void, Never>?
    private var reconcileAgain = false
    private var backupTimer: Timer?

    @Published private(set) var pinnedFiles: Set<String>
    @Published private(set) var pinnedFolders: Set<String>
    @Published private(set) var downloadingPins: Set<String> = []
    @Published private(set) var backupFolders: [BackupFolder]
    @Published private(set) var backupRunning = false
    @Published private(set) var backupMessage: String
    @Published private(set) var lastBackup: Date?

    private var ledger: [String: LedgerEntry]

    init(store: AppStore) {
        self.store = store
        let d = UserDefaults.standard
        pinnedFiles = Set(d.stringArray(forKey: "offline.files") ?? [])
        pinnedFolders = Set(d.stringArray(forKey: "offline.folders") ?? [])
        backupFolders = (d.data(forKey: "backup.folders")).flatMap { try? JSONDecoder().decode([BackupFolder].self, from: $0) } ?? []
        backupMessage = d.string(forKey: "backup.message") ?? ""
        lastBackup = d.object(forKey: "backup.last") as? Date
        ledger = (try? Data(contentsOf: Self.ledgerURL)).flatMap { try? JSONDecoder().decode([String: LedgerEntry].self, from: $0) } ?? [:]
        // Views watch the AppStore; pass our changes on so they redraw.
        forward = objectWillChange.sink { [weak store] _ in store?.objectWillChange.send() }
        backupTimer = Timer.scheduledTimer(withTimeInterval: 15 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.runBackup() }
        }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000_000) // let the first sync finish
            await self?.runBackup()
        }
    }

    // MARK: Paths

    private static var support: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Storm", isDirectory: true)
    }
    static var offlineRoot: URL { support.appendingPathComponent("offline", isDirectory: true) }
    private static var ledgerURL: URL { support.appendingPathComponent("folder-backup.json") }
    static var thumbRoot: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Storm/thumbs", isDirectory: true)
    }

    private static func safe(_ name: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|")
        let s = name.components(separatedBy: bad).joined(separator: "_")
        return s.isEmpty ? "file" : s
    }

    // MARK: Keep on this Mac

    static func isInside(_ path: String, _ folder: String) -> Bool {
        folder == "/" || path == folder || path.hasPrefix(folder + "/")
    }

    func isPinned(_ file: FileItem) -> Bool {
        pinnedFiles.contains(file.id) || pinnedFolders.contains { Self.isInside(file.folderPath, $0) }
    }

    func isFolderPinned(_ path: String) -> Bool { pinnedFolders.contains { Self.isInside(path, $0) } }

    func setPinned(_ file: FileItem, _ on: Bool) {
        if on { pinnedFiles.insert(file.id) } else { pinnedFiles.remove(file.id) }
        UserDefaults.standard.set(Array(pinnedFiles), forKey: "offline.files")
        filesChanged()
    }

    func setFolderPinned(_ path: String, _ on: Bool) {
        if on { pinnedFolders.insert(path) }
        else { pinnedFolders = pinnedFolders.filter { !Self.isInside(path, $0) && !Self.isInside($0, path) } }
        UserDefaults.standard.set(Array(pinnedFolders), forKey: "offline.folders")
        filesChanged()
    }

    func offlineURL(for file: FileItem) -> URL? {
        guard file.isUploaded else { return nil }
        let url = Self.offlineRoot.appendingPathComponent(file.id, isDirectory: true).appendingPathComponent(Self.safe(file.file))
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Called after every reload (local edit or sync): fetch newly pinned files, drop unpinned ones.
    func filesChanged() {
        // One pass at a time; a change during a long download gets one more pass afterwards.
        guard reconcileTask == nil else { reconcileAgain = true; return }
        reconcileTask = Task { [weak self] in
            repeat {
                self?.reconcileAgain = false
                await self?.reconcile()
            } while self?.reconcileAgain == true
            self?.reconcileTask = nil
        }
    }

    private func reconcile() async {
        let fm = FileManager.default
        var wanted: [String: String] = [:]
        for f in store.files where f.isUploaded && isPinned(f) { wanted[f.id] = Self.safe(f.file) }
        for dir in (try? fm.contentsOfDirectory(at: Self.offlineRoot, includingPropertiesForKeys: nil)) ?? [] {
            let stored = wanted[dir.lastPathComponent]
            if stored == nil || !fm.fileExists(atPath: dir.appendingPathComponent(stored!).path) {
                try? fm.removeItem(at: dir)
            }
        }
        for f in store.files where wanted[f.id] != nil {
            let target = Self.offlineRoot.appendingPathComponent(f.id, isDirectory: true).appendingPathComponent(wanted[f.id]!)
            if fm.fileExists(atPath: target.path) { continue }
            try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Already on this Mac (just uploaded or opened before): copy instead of downloading.
            let cached = FileCache.url(recordID: f.id, fileName: f.file)
            if fm.fileExists(atPath: cached.path) {
                try? fm.copyItem(at: cached, to: target)
                continue
            }
            guard TokenStore.token != nil else { return }
            downloadingPins.insert(f.id)
            defer { downloadingPins.remove(f.id) }
            do {
                try await store.sync.client.download(collection: FileItem.collection, recordID: f.id, fileName: f.file, to: target)
            } catch let e as PBError where e.status == 0 {
                return // server not reachable: next sync tries again
            } catch {
                continue
            }
        }
        objectWillChange.send()
    }

    // MARK: Folder backup

    private func saveFolders() {
        UserDefaults.standard.set(try? JSONEncoder().encode(backupFolders), forKey: "backup.folders")
    }

    func addBackupFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Back up"
        panel.message = "Pick a folder. Its files are copied into Storm Drive, under Mac backup."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let bookmark = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
            if backupFolders.contains(where: { $0.path == url.path }) { return }
            backupFolders.append(BackupFolder(id: StormID.make(), name: url.lastPathComponent, path: url.path, bookmark: bookmark))
            saveFolders()
            Task { await runBackup() }
        } catch {
            store.lastError = "Couldn't add \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }

    /// Stops backing up a folder. Files already in Drive stay there.
    func removeBackupFolder(_ folder: BackupFolder) {
        backupFolders.removeAll { $0.id == folder.id }
        ledger = ledger.filter { !$0.key.hasPrefix(folder.id + "/") }
        saveFolders()
        saveLedger()
    }

    private func saveLedger() {
        try? FileManager.default.createDirectory(at: Self.support, withIntermediateDirectories: true)
        try? JSONEncoder().encode(ledger).write(to: Self.ledgerURL, options: .atomic)
    }

    private func finish(_ message: String) {
        backupRunning = false
        backupMessage = message
        lastBackup = Date()
        UserDefaults.standard.set(message, forKey: "backup.message")
        UserDefaults.standard.set(lastBackup, forKey: "backup.last")
    }

    func runBackup() async {
        guard !backupRunning, !backupFolders.isEmpty, TokenStore.token != nil else { return }
        backupRunning = true
        backupMessage = "Looking for changes…"
        let client = store.sync.client
        let source = Host.current().localizedName ?? "Mac"
        var hashes: [String: String] = [:]
        for f in store.files where !f.sha256.isEmpty { hashes[f.sha256] = f.id }
        var sent = 0, failed = 0

        for folder in backupFolders {
            var stale = false
            guard let root = try? URL(resolvingBookmarkData: folder.bookmark, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale) else {
                failed += 1; continue
            }
            let scoped = root.startAccessingSecurityScopedResource()
            defer { if scoped { root.stopAccessingSecurityScopedResource() } }

            let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
            guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            let files = walker.compactMap { $0 as? URL }
            for url in files {
                guard let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
                let size = Int64(v.fileSize ?? 0)
                let modified = v.contentModificationDate?.timeIntervalSince1970 ?? 0
                let rel = String(url.path.dropFirst(root.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                let key = folder.id + "/" + rel
                if let e = ledger[key], e.size == size, e.modified == modified { continue }
                if size > Self.maxUpload { failed += 1; continue }
                backupMessage = "Backing up \(url.lastPathComponent)"
                guard let sha = await Task.detached(priority: .utility, operation: { Self.sha256(of: url) }).value else { failed += 1; continue }

                if let e = ledger[key], e.sha256 == sha {
                    ledger[key]?.modified = modified // touched but unchanged
                    continue
                }
                if ledger[key] == nil, let existing = hashes[sha] {
                    ledger[key] = LedgerEntry(size: size, modified: modified, recordID: existing, sha256: sha)
                    continue
                }
                let dir = (rel as NSString).deletingLastPathComponent
                let folderPath = Self.backupRoot + "/" + folder.name + (dir.isEmpty ? "" : "/" + dir)
                let recordID = ledger[key]?.recordID ?? StormID.make()
                let fields: [String: Any] = [
                    "name": url.lastPathComponent, "folderPath": folderPath, "size": NSNumber(value: size),
                    "sha256": sha, "takenAt": PBDate.format(v.contentModificationDate), "source": source,
                ]
                do {
                    let result = try await client.upsertWithFile(FileItem.collection, id: recordID, fields: fields,
                                                                 fileField: "file", fileURL: url, fileName: url.lastPathComponent)
                    if !store.db.hasPending(FileItem.collection, recordID) { try? store.db.putServerRecord(FileItem.collection, result) }
                    ledger[key] = LedgerEntry(size: size, modified: modified, recordID: recordID, sha256: sha)
                    hashes[sha] = recordID
                    sent += 1
                    if sent % 20 == 0 { saveLedger() }
                } catch let e as PBError where e.status == 0 {
                    saveLedger()
                    if sent > 0 { store.reload() }
                    finish("Can't reach the server. Tries again in 15 minutes.")
                    return
                } catch {
                    failed += 1
                }
            }
        }
        saveLedger()
        if sent > 0 { store.reload() }
        var msg = sent == 0 ? "Everything is backed up" : "Backed up \(sent) file\(sent == 1 ? "" : "s")"
        if failed > 0 { msg += " · \(failed) couldn't be sent" }
        finish(msg)
    }

    nonisolated static func sha256(of url: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        var hasher = SHA256()
        while let chunk = try? h.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Thumbnails

    private let memory = NSCache<NSString, NSImage>()

    func cachedThumb(_ file: FileItem) -> NSImage? { memory.object(forKey: (file.id + file.file) as NSString) }

    func thumbnail(for file: FileItem) async -> NSImage? {
        let key = (file.id + file.file) as NSString
        if let img = memory.object(forKey: key) { return img }
        let disk = Self.thumbRoot.appendingPathComponent("\(file.id)-\(Self.safe(file.file)).png")
        if let img = NSImage(contentsOf: disk) { memory.setObject(img, forKey: key); return img }

        var image: NSImage?
        if let local = store.localURL(for: file) {
            image = await Self.quickLook(local)
        } else if file.isUploaded, DriveKinds.thumbable.contains(file.ext) {
            let url = store.sync.client.thumbURL(collection: FileItem.collection, recordID: file.id, fileName: file.file)
            if let reply = try? await URLSession.shared.data(from: url),
               (reply.1 as? HTTPURLResponse)?.statusCode == 200 {
                image = NSImage(data: reply.0).map { Self.squared($0) }
            }
        }
        guard let image else { return nil }
        memory.setObject(image, forKey: key)
        try? FileManager.default.createDirectory(at: Self.thumbRoot, withIntermediateDirectories: true)
        if let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: disk)
        }
        return image
    }

    private static func quickLook(_ url: URL) async -> NSImage? {
        let req = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 320, height: 320), scale: 1, representationTypes: .thumbnail)
        guard let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: req) else { return nil }
        return squared(rep.nsImage)
    }

    /// Centre-crops to a 320x320 square, like the server's thumbnails.
    private static func squared(_ img: NSImage) -> NSImage {
        let side: CGFloat = 320
        let s = img.size
        guard s.width > 0, s.height > 0 else { return img }
        let scale = max(side / s.width, side / s.height)
        let w = s.width * scale, h = s.height * scale
        let out = NSImage(size: NSSize(width: side, height: side))
        out.lockFocus()
        img.draw(in: NSRect(x: (side - w) / 2, y: (side - h) / 2, width: w, height: h))
        out.unlockFocus()
        return out
    }
}
