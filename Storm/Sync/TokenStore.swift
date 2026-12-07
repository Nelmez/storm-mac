import Foundation

/// Holds the PocketBase login token and the optional GitHub token used by the updater.
///
/// Why not the Keychain: Storm is signed "to run locally" (no Apple team), so every
/// rebuild gets a new code signature, and macOS then asks for your Mac password each
/// time the app reads its Keychain item. The sync loop reads the token every minute,
/// which meant a password prompt over and over.
///
/// Instead each secret lives in memory and in a file inside Storm's own sandbox
/// container (Application Support/Storm/<name>.token, owner read/write only).
/// macOS protects app containers from other apps. The session token only opens your
/// own PocketBase; the GitHub token should be a read-only, single-repository token.
/// Sign out / clearing the field deletes the file.
enum TokenStore {
    /// PocketBase login token.
    static var token: String? { read(.session) }
    static func set(_ value: String?) { write(value, for: .session) }

    /// Fine-grained GitHub token (Contents: read-only) for checking a private repo's releases.
    static var githubToken: String? { read(.github) }
    static func setGithubToken(_ value: String?) { write(value, for: .github) }

    private enum Name: String { case session, github }
    private static var cache: [Name: String] = [:]
    private static var loaded: Set<Name> = []

    private static func fileURL(_ name: Name) -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Storm", isDirectory: true)
            .appendingPathComponent(name == .session ? "session.token" : "github.token")
    }

    private static func read(_ name: Name) -> String? {
        if !loaded.contains(name) {
            loaded.insert(name)
            if let data = try? Data(contentsOf: fileURL(name)), let s = String(data: data, encoding: .utf8), !s.isEmpty {
                cache[name] = s
            }
            // Builds before 0.1.1 kept the session token in the Keychain. We don't read it
            // (that read is what caused the password prompts); you sign in once more.
        }
        return cache[name]
    }

    private static func write(_ value: String?, for name: Name) {
        let value = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        cache[name] = (value?.isEmpty ?? true) ? nil : value
        loaded.insert(name)
        let fm = FileManager.default
        let url = fileURL(name)
        if let v = cache[name] {
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            fm.createFile(atPath: url.path, contents: Data(v.utf8), attributes: [.posixPermissions: 0o600])
        } else {
            try? fm.removeItem(at: url)
        }
    }
}
