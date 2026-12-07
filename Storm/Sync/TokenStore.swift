import Foundation

/// Holds the PocketBase login token.
///
/// Why not the Keychain: Storm is signed "to run locally" (no Apple team), so every
/// rebuild gets a new code signature, and macOS then asks for your Mac password each
/// time the app reads its Keychain item. The sync loop reads the token every minute,
/// which meant a password prompt over and over.
///
/// Instead the token lives in memory and in a file inside Storm's own sandbox
/// container (Application Support/Storm/session.token, owner read/write only).
/// macOS protects app containers from other apps, and the token only opens your own
/// PocketBase on this Mac or your tailnet. Sign out deletes it.
enum TokenStore {
    private static var cached: String?
    private static var loaded = false

    private static var fileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Storm", isDirectory: true)
            .appendingPathComponent("session.token")
    }

    static var token: String? {
        if !loaded { load() }
        return cached
    }

    static func set(_ value: String?) {
        cached = value
        loaded = true
        let fm = FileManager.default
        if let value {
            try? fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            fm.createFile(atPath: fileURL.path, contents: Data(value.utf8), attributes: [.posixPermissions: 0o600])
        } else {
            try? fm.removeItem(at: fileURL)
        }
    }

    private static func load() {
        loaded = true
        if let data = try? Data(contentsOf: fileURL), let s = String(data: data, encoding: .utf8), !s.isEmpty {
            cached = s
        }
        // Builds before this change kept the token in the Keychain. We don't read it
        // (that read is what caused the password prompts); you sign in once more.
    }
}
