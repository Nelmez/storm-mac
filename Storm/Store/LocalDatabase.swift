import Foundation

/// The device's own copy of everything, plus the outbox of changes not yet sent.
///
/// Tables (same layout planned for Android/Room, see docs/SYNC-SPEC.md):
///   records(collection, id, json, server_known)  – one row per record, JSON as PocketBase returns it
///   outbox(seq, collection, record_id, payload, file_path, attempts, last_error)
///   meta(key, value)                              – sync cursors and small settings
struct OutboxEntry {
    let seq: Int64
    let collection: String
    let recordID: String
    let payload: [String: Any]
    let filePath: String?
    let attempts: Int
}

final class LocalDatabase {
    let db: SQLiteDB

    init(url: URL) throws {
        db = try SQLiteDB(path: url.path)
        try db.exec("""
        CREATE TABLE IF NOT EXISTS records (
            collection TEXT NOT NULL,
            id TEXT NOT NULL,
            json TEXT NOT NULL,
            server_known INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY (collection, id)
        );
        CREATE TABLE IF NOT EXISTS outbox (
            seq INTEGER PRIMARY KEY AUTOINCREMENT,
            collection TEXT NOT NULL,
            record_id TEXT NOT NULL,
            payload TEXT NOT NULL,
            file_path TEXT,
            attempts INTEGER NOT NULL DEFAULT 0,
            last_error TEXT
        );
        CREATE INDEX IF NOT EXISTS idx_outbox_record ON outbox (collection, record_id);
        CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
        """)
    }

    // MARK: JSON helpers

    static func encode(_ obj: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    static func decode(_ s: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] ?? [:]
    }

    // MARK: Records

    func record(_ collection: String, _ id: String) -> [String: Any]? {
        let rows = (try? db.query("SELECT json FROM records WHERE collection = ? AND id = ?", [.text(collection), .text(id)])) ?? []
        return rows.first?.first?.string.map(Self.decode)
    }

    func isServerKnown(_ collection: String, _ id: String) -> Bool {
        let rows = (try? db.query("SELECT server_known FROM records WHERE collection = ? AND id = ?", [.text(collection), .text(id)])) ?? []
        return (rows.first?.first?.int ?? 0) == 1
    }

    func all(_ collection: String) -> [[String: Any]] {
        let rows = (try? db.query("SELECT json FROM records WHERE collection = ?", [.text(collection)])) ?? []
        return rows.compactMap { $0.first?.string.map(Self.decode) }
    }

    func load<T: SyncModel>(_ type: T.Type) -> [T] { all(T.collection).map(T.init(json:)) }

    /// A record as the server returned it (after a push or a pull).
    func putServerRecord(_ collection: String, _ json: [String: Any]) throws {
        guard let id = json["id"] as? String else { return }
        try db.run("""
            INSERT INTO records (collection, id, json, server_known) VALUES (?, ?, ?, 1)
            ON CONFLICT(collection, id) DO UPDATE SET json = excluded.json, server_known = 1
            """, [.text(collection), .text(id), .text(Self.encode(json))])
    }

    /// A local edit: merge the new fields over what we had, and queue it for the server.
    func saveLocal(_ collection: String, id: String, fields: [String: Any], filePath: String? = nil) throws {
        try db.transaction {
            var merged = record(collection, id) ?? [:]
            for (k, v) in fields { merged[k] = v }
            merged["id"] = id
            try db.run("""
                INSERT INTO records (collection, id, json, server_known) VALUES (?, ?, ?, 0)
                ON CONFLICT(collection, id) DO UPDATE SET json = excluded.json
                """, [.text(collection), .text(id), .text(Self.encode(merged))])
            try db.run("INSERT INTO outbox (collection, record_id, payload, file_path) VALUES (?, ?, ?, ?)",
                       [.text(collection), .text(id), .text(Self.encode(fields)), filePath.map { .text($0) } ?? .null])
        }
    }

    /// Drop a record that never reached the server (created and deleted while offline).
    func purgeUnsent(_ collection: String, _ id: String) throws -> [String] {
        var files: [String] = []
        try db.transaction {
            let rows = try db.query("SELECT file_path FROM outbox WHERE collection = ? AND record_id = ?", [.text(collection), .text(id)])
            files = rows.compactMap { $0.first?.string }
            try db.run("DELETE FROM outbox WHERE collection = ? AND record_id = ?", [.text(collection), .text(id)])
            try db.run("DELETE FROM records WHERE collection = ? AND id = ?", [.text(collection), .text(id)])
        }
        return files
    }

    // MARK: Outbox

    func outbox() -> [OutboxEntry] {
        let rows = (try? db.query("SELECT seq, collection, record_id, payload, file_path, attempts FROM outbox ORDER BY seq")) ?? []
        return rows.map { r in
            OutboxEntry(seq: r[0].int ?? 0, collection: r[1].string ?? "", recordID: r[2].string ?? "",
                        payload: Self.decode(r[3].string ?? "{}"), filePath: r[4].string, attempts: Int(r[5].int ?? 0))
        }
    }

    func hasPending(_ collection: String, _ id: String) -> Bool {
        let rows = (try? db.query("SELECT 1 FROM outbox WHERE collection = ? AND record_id = ? LIMIT 1", [.text(collection), .text(id)])) ?? []
        return !rows.isEmpty
    }

    func pendingFileIDs() -> Set<String> {
        let rows = (try? db.query("SELECT record_id FROM outbox WHERE collection = 'files' AND file_path IS NOT NULL")) ?? []
        return Set(rows.compactMap { $0.first?.string })
    }

    var pendingCount: Int {
        Int((try? db.query("SELECT COUNT(*) FROM outbox"))?.first?.first?.int ?? 0)
    }

    func removeOutbox(_ seq: Int64) throws { try db.run("DELETE FROM outbox WHERE seq = ?", [.int(seq)]) }

    func markFailure(_ seq: Int64, _ message: String) throws {
        try db.run("UPDATE outbox SET attempts = attempts + 1, last_error = ? WHERE seq = ?", [.text(message), .int(seq)])
    }

    // MARK: Meta

    func meta(_ key: String) -> String? {
        (try? db.query("SELECT value FROM meta WHERE key = ?", [.text(key)]))?.first?.first?.string
    }

    func setMeta(_ key: String, _ value: String?) {
        if let value {
            _ = try? db.run("INSERT INTO meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value", [.text(key), .text(value)])
        } else {
            _ = try? db.run("DELETE FROM meta WHERE key = ?", [.text(key)])
        }
    }

    /// Forget sync cursors so the next sync re-downloads everything (keeps local data and outbox).
    func resetCursors() { _ = try? db.run("DELETE FROM meta WHERE key LIKE 'cursor.%'") }
}
