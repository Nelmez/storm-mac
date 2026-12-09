import Foundation

/// What the desktop widgets show, written by the app and read by the widget extension.
///
/// Storm is ad-hoc signed (no Apple developer team), so the usual App Group container isn't available.
/// Instead both sides use one plain folder, ~/Library/Application Support/Storm Shared/, which their
/// sandboxes open with a temporary-exception entitlement (Config/Storm.entitlements, Config/StormWidget.entitlements).
struct WidgetSnapshot: Codable {
    struct Weather: Codable, Hashable {
        var symbol: String
        var temp: String
        var label: String
    }

    struct Item: Codable, Hashable, Identifiable {
        var id: String
        var isTask: Bool
        var title: String
        /// Events: start and end. Tasks: nil.
        var start: Date?
        var end: Date?
        var allDay: Bool = false
        var colorHex: String
        var overdue: Bool = false
        var weather: Weather?
    }

    var generatedAt: Date
    var place: String
    var weather: Weather?
    /// Events from now until the end of tomorrow, and open tasks due today or earlier.
    var items: [Item]

    static var folder: URL {
        // Inside the sandbox, NSHomeDirectory() is the container; the shared folder is in the real home.
        let home: String
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir { home = String(cString: dir) } else { home = NSHomeDirectory() }
        return URL(fileURLWithPath: home, isDirectory: true)
            .appendingPathComponent("Library/Application Support/Storm Shared", isDirectory: true)
    }

    static var fileURL: URL { folder.appendingPathComponent("widget.json") }

    static func load() -> WidgetSnapshot? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return try? d.decode(WidgetSnapshot.self, from: data)
    }

    func save() throws {
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        try e.encode(self).write(to: Self.fileURL, options: .atomic)
    }
}
