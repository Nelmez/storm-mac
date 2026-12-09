import Foundation

enum SyncState: Equatable {
    case idle
    case syncing
    case offline(String)
    case needsSignIn(String)
    case error(String)

    var label: String {
        switch self {
        case .idle: return "Up to date"
        case .syncing: return "Syncing…"
        case .offline: return "Offline"
        case .needsSignIn: return "Sign in needed"
        case .error: return "Sync problem"
        }
    }

    var detail: String? {
        switch self {
        case .offline(let s), .needsSignIn(let s), .error(let s): return s
        default: return nil
        }
    }
}

/// Push-then-pull sync against PocketBase. The rules live in docs/SYNC-SPEC.md and
/// are the same ones the Android app will follow:
///
/// 1. Push: send outbox entries in order. Network errors stop the push (try again later);
///    permanent 4xx errors are retried 5 times, then dropped and reported.
/// 2. Pull: per collection, fetch records with (updated, id) after the saved cursor,
///    soft-deleted ones included, and apply them unless the record has unsent local edits.
/// 3. Poke: realtime events and a 60 s timer only trigger step 1 + 2.
/// Conflicts: last write wins, by the order writes reach the server.
@MainActor
final class SyncEngine {
    static let collections = ["projects", "folders", "subjects", "lessons", "tasks", "events", "files"]
    /// Added by server migration 1765300000_storm_timetable.js. Until the server has them, their changes wait in the outbox.
    static let optionalCollections: Set<String> = ["subjects", "lessons"]
    private static let pageSize = 500
    private static let maxAttempts = 5

    private unowned let store: AppStore
    private var running = false
    private var again = false
    private var soonTask: Task<Void, Never>?
    private var timer: Timer?
    private var realtimeTask: Task<Void, Never>?

    init(store: AppStore) { self.store = store }

    var client: PocketBaseClient {
        let c = PocketBaseClient(baseURL: store.serverURLValue)
        c.token = TokenStore.token
        return c
    }

    // MARK: Scheduling

    func start() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.syncNow() }
        }
        startRealtime()
        Task { await syncNow() }
    }

    func stop() {
        timer?.invalidate(); timer = nil
        realtimeTask?.cancel(); realtimeTask = nil
    }

    /// Called after each local edit: waits a moment so quick edits go in one round trip.
    func syncSoon() {
        soonTask?.cancel()
        soonTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            await self?.syncNow()
        }
    }

    private func startRealtime() {
        realtimeTask?.cancel()
        realtimeTask = Task { [weak self] in
            var delay: UInt64 = 2
            while !Task.isCancelled {
                guard let self, TokenStore.token != nil else { return }
                do {
                    try await self.client.listenForChanges(collections: Self.collections) { [weak self] in
                        Task { @MainActor in self?.syncSoon() }
                    }
                    delay = 2
                } catch {
                    delay = min(delay * 2, 120)
                }
                try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
            }
        }
    }

    // MARK: Sync

    func syncNow() async {
        guard TokenStore.token != nil else {
            store.syncState = .needsSignIn("Sign in to sync. Your changes are kept on this Mac.")
            return
        }
        if running { again = true; return }
        running = true
        defer { running = false }

        repeat {
            again = false
            store.syncState = .syncing
            do {
                let client = self.client
                try await refreshTokenIfOld(client)
                try await push(client)
                var missing: [String] = []
                for c in Self.collections {
                    do { try await pull(c, client) } catch let e as PBError where e.isNotFound || e.status == 400 {
                        missing.append(c) // collection or `updated` field not there: server migration not applied
                    }
                }
                store.lastSync = Date()
                store.reload()
                if missing.isEmpty {
                    store.syncState = .idle
                } else {
                    store.syncState = .error("The server is missing Storm's schema for: \(missing.joined(separator: ", ")). Copy server/pb_migrations into ~/StormServer/pb_migrations and restart PocketBase. Changes are kept on this Mac until then.")
                }
            } catch let e as PBError where e.isAuth {
                TokenStore.set(nil)
                store.reload()
                store.syncState = .needsSignIn("Your session expired. Sign in again; nothing on this Mac was lost.")
                return
            } catch let e as PBError where e.status == 0 {
                store.reload()
                store.syncState = .offline(e.message)
                return
            } catch {
                store.reload()
                store.syncState = .error(error.localizedDescription)
                return
            }
        } while again
    }

    private func refreshTokenIfOld(_ client: PocketBaseClient) async throws {
        let last = store.db.meta("auth.refreshedAt").flatMap(Double.init) ?? 0
        guard Date().timeIntervalSince1970 - last > 24 * 3600 else { return }
        let token = try await client.authRefresh()
        TokenStore.set(token)
        client.token = token
        store.db.setMeta("auth.refreshedAt", String(Date().timeIntervalSince1970))
    }

    private func push(_ client: PocketBaseClient) async throws {
        for entry in store.db.outbox() {
            do {
                let result: [String: Any]
                if let path = entry.filePath {
                    let url = URL(fileURLWithPath: path)
                    let name = (entry.payload["name"] as? String) ?? url.lastPathComponent
                    result = try await client.upsertWithFile(entry.collection, id: entry.recordID, fields: entry.payload,
                                                             fileField: "file", fileURL: url, fileName: name)
                    // Keep the bytes as the cached copy so the file opens without a download.
                    if let stored = result["file"] as? String, !stored.isEmpty {
                        let dest = FileCache.url(recordID: entry.recordID, fileName: stored)
                        try? FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try? FileManager.default.removeItem(at: dest)
                        try? FileManager.default.moveItem(at: url, to: dest)
                    }
                } else {
                    result = try await client.upsert(entry.collection, id: entry.recordID, fields: entry.payload)
                }
                try store.db.removeOutbox(entry.seq)
                if !store.db.hasPending(entry.collection, entry.recordID) {
                    try store.db.putServerRecord(entry.collection, result)
                }
            } catch let e as PBError where e.isNotFound && Self.optionalCollections.contains(entry.collection) {
                continue // collection not on the server yet: keep the change queued
            } catch let e as PBError where e.isPermanent {
                if entry.attempts + 1 >= Self.maxAttempts {
                    try store.db.removeOutbox(entry.seq)
                    store.lastError = "Dropped a change to \(entry.collection) after \(Self.maxAttempts) tries: \(e.message)"
                } else {
                    try store.db.markFailure(entry.seq, e.message)
                }
            }
        }
    }

    private func pull(_ collection: String, _ client: PocketBaseClient) async throws {
        let key = "cursor.\(collection)"
        var cursorUpdated = store.db.meta(key + ".updated")
        var cursorID = store.db.meta(key + ".id") ?? ""

        while true {
            var filter: String?
            if let u = cursorUpdated {
                filter = "(updated > '\(u)' || (updated = '\(u)' && id > '\(cursorID)'))"
            }
            let items = try await client.list(collection, filter: filter, sort: "updated,id", perPage: Self.pageSize)
            for item in items {
                guard let id = item["id"] as? String else { continue }
                if !store.db.hasPending(collection, id) {
                    try store.db.putServerRecord(collection, item)
                }
                if let u = item["updated"] as? String { cursorUpdated = u; cursorID = id }
            }
            store.db.setMeta(key + ".updated", cursorUpdated)
            store.db.setMeta(key + ".id", cursorID)
            if items.count < Self.pageSize { break }
        }
    }
}

/// Where downloaded and just-uploaded drive files live on this Mac.
enum FileCache {
    static var root: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Storm/files", isDirectory: true)
    }

    static var pendingUploads: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Storm/pending-uploads", isDirectory: true)
    }

    static func url(recordID: String, fileName: String) -> URL {
        root.appendingPathComponent(recordID, isDirectory: true).appendingPathComponent(fileName)
    }
}
