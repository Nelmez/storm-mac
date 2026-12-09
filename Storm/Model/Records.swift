import Foundation

// MARK: - Wire helpers

/// PocketBase writes dates as "2026-12-07 22:19:33.123Z" (UTC, space separator).
/// Hub's web app sometimes wrote ISO strings with a "T". Both are accepted here.
enum PBDate {
    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let isoNoFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static let pb: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS'Z'"
        return f
    }()

    static func parse(_ value: Any?) -> Date? {
        guard let raw = value as? String, !raw.isEmpty else { return nil }
        let s = raw.replacingOccurrences(of: " ", with: "T")
        return iso.date(from: s) ?? isoNoFraction.date(from: s)
    }

    static func format(_ date: Date?) -> String {
        guard let date else { return "" }
        return pb.string(from: date)
    }
}

/// Small accessors for PocketBase JSON dictionaries.
enum J {
    static func str(_ j: [String: Any], _ k: String) -> String { j[k] as? String ?? "" }
    static func optStr(_ j: [String: Any], _ k: String) -> String? {
        guard let s = j[k] as? String, !s.isEmpty else { return nil }
        return s
    }
    static func bool(_ j: [String: Any], _ k: String) -> Bool { (j[k] as? Bool) ?? ((j[k] as? NSNumber)?.boolValue ?? false) }
    static func int(_ j: [String: Any], _ k: String) -> Int? { (j[k] as? NSNumber)?.intValue }
    static func date(_ j: [String: Any], _ k: String) -> Date? { PBDate.parse(j[k]) }
}

// MARK: - Sync model protocol

/// Every synced record has a client-generated id and a soft-delete timestamp.
/// `fields` is what gets sent to PocketBase (id, created, updated are excluded).
protocol SyncModel: Identifiable, Hashable {
    static var collection: String { get }
    var id: String { get }
    var deleted: Date? { get set }
    init(json: [String: Any])
    var fields: [String: Any] { get }
}

enum StormID {
    private static let alphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789")
    /// PocketBase's default id pattern: 15 chars of [a-z0-9]. Generating it on the
    /// device lets us create records offline without asking the server for an id.
    static func make() -> String {
        var rng = SystemRandomNumberGenerator()
        return String((0..<15).map { _ in alphabet.randomElement(using: &rng)! })
    }
}

// MARK: - Projects

struct Project: SyncModel {
    static let collection = "projects"
    var id: String
    var name: String
    var color: String
    var deleted: Date?

    init(id: String = StormID.make(), name: String, color: String = "#3b82f6") {
        self.id = id; self.name = name; self.color = color
    }

    init(json j: [String: Any]) {
        id = J.str(j, "id"); name = J.str(j, "name"); color = J.optStr(j, "color") ?? "#3b82f6"
        deleted = J.date(j, "deleted")
    }

    var fields: [String: Any] {
        ["name": name, "color": color, "deleted": PBDate.format(deleted)]
    }
}

// MARK: - Folders (new: real records instead of Hub's localStorage folders)

struct Folder: SyncModel {
    static let collection = "folders"
    var id: String
    var path: String
    var deleted: Date?

    init(id: String = StormID.make(), path: String) { self.id = id; self.path = path }
    init(json j: [String: Any]) { id = J.str(j, "id"); path = J.str(j, "path"); deleted = J.date(j, "deleted") }
    var fields: [String: Any] { ["path": path, "deleted": PBDate.format(deleted)] }
}

// MARK: - Tasks

enum Priority: String, CaseIterable, Identifiable {
    case low, medium, high
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

struct TaskItem: SyncModel {
    static let collection = "tasks"
    var id: String
    var title: String
    var notes: String = ""
    var completed: Bool = false
    var due: Date?
    var priority: Priority = .medium
    var project: String?
    var deleted: Date?

    init(id: String = StormID.make(), title: String, due: Date? = nil, project: String? = nil) {
        self.id = id; self.title = title; self.due = due; self.project = project
    }

    init(json j: [String: Any]) {
        id = J.str(j, "id"); title = J.str(j, "title"); notes = J.str(j, "notes")
        completed = J.bool(j, "completed"); due = J.date(j, "due")
        priority = Priority(rawValue: J.str(j, "priority")) ?? .medium
        project = J.optStr(j, "project"); deleted = J.date(j, "deleted")
    }

    var fields: [String: Any] {
        ["title": title, "notes": notes, "completed": completed, "due": PBDate.format(due),
         "priority": priority.rawValue, "project": project ?? "", "deleted": PBDate.format(deleted)]
    }
}

// MARK: - Events

enum Frequency: String, CaseIterable, Identifiable {
    case none, daily, weekly, monthly
    var id: String { rawValue }
    var label: String { self == .none ? "Does not repeat" : rawValue.capitalized }
}

struct RecurrenceRule: Hashable {
    var frequency: Frequency = .none
    var interval: Int = 1
    var endDate: Date?

    init(frequency: Frequency = .none, interval: Int = 1, endDate: Date? = nil) {
        self.frequency = frequency; self.interval = interval; self.endDate = endDate
    }

    init?(json: Any?) {
        guard let j = json as? [String: Any] else { return nil }
        frequency = Frequency(rawValue: J.str(j, "frequency")) ?? .none
        interval = max(1, J.int(j, "interval") ?? 1)
        endDate = J.date(j, "endDate")
    }

    /// Same JSON shape Hub used, so old events keep working.
    var json: [String: Any] {
        ["frequency": frequency.rawValue, "interval": interval,
         "endDate": endDate.map { PBDate.format($0) as Any } ?? NSNull()]
    }
}

struct CalendarEvent: SyncModel {
    static let collection = "events"
    var id: String
    var title: String
    var details: String = ""
    var start: Date
    var end: Date
    var allDay: Bool = false
    var recurrence: RecurrenceRule?
    var reminders: [Int] = []
    var project: String?
    /// IANA time zone the event was created in (new field). Recurrence still expands
    /// in the device's zone for now; see docs/SYNC-SPEC.md.
    var timezone: String = TimeZone.current.identifier
    /// Skipped occurrences of a recurring event, as "yyyy-MM-dd" local dates.
    /// Read-only on the Mac for now (the Android app may write them).
    var exceptions: Set<String> = []
    var deleted: Date?

    init(id: String = StormID.make(), title: String, start: Date, end: Date) {
        self.id = id; self.title = title; self.start = start; self.end = end
    }

    init(json j: [String: Any]) {
        id = J.str(j, "id"); title = J.str(j, "title"); details = J.str(j, "description")
        start = J.date(j, "start") ?? Date(); end = J.date(j, "end") ?? start
        allDay = J.bool(j, "allDay"); recurrence = RecurrenceRule(json: j["recurrence"])
        reminders = (j["reminders"] as? [NSNumber])?.map(\.intValue) ?? []
        project = J.optStr(j, "project"); timezone = J.optStr(j, "timezone") ?? TimeZone.current.identifier
        exceptions = Set((j["exceptions"] as? [String]) ?? [])
        deleted = J.date(j, "deleted")
    }

    var isRecurring: Bool { (recurrence?.frequency ?? .none) != .none }

    var fields: [String: Any] {
        var f: [String: Any] = [
            "title": title, "description": details, "start": PBDate.format(start), "end": PBDate.format(end),
            "allDay": allDay, "reminders": reminders, "project": project ?? "",
            "timezone": timezone, "deleted": PBDate.format(deleted),
        ]
        f["recurrence"] = recurrence.map { $0.json as Any } ?? NSNull()
        return f
    }
}

// MARK: - Files (drive)

struct FileItem: SyncModel {
    static let collection = "files"
    var id: String
    var name: String
    var folderPath: String = "/"
    /// The stored filename on the server. Empty until the upload has gone through.
    var file: String = ""
    var deleted: Date?
    // Drive extras (server migration 1765310000_storm_drive_extras.js). Read-only here: renames and moves
    // never send them, so they survive edits. Empty/nil on a server without the migration.
    var size: Int64?
    var sha256: String = ""
    /// When a backed-up photo was taken, or a backed-up Mac file last changed.
    var takenAt: Date?
    /// Device that backed it up ("Galaxy S25", "MacBook Pro"); empty for normal uploads.
    var source: String = ""
    var created: Date?

    init(id: String = StormID.make(), name: String, folderPath: String) {
        self.id = id; self.name = name; self.folderPath = folderPath
    }

    init(json j: [String: Any]) {
        id = J.str(j, "id"); name = J.str(j, "name"); folderPath = J.optStr(j, "folderPath") ?? "/"
        file = J.str(j, "file"); deleted = J.date(j, "deleted")
        size = (j["size"] as? NSNumber)?.int64Value
        sha256 = J.str(j, "sha256"); takenAt = J.date(j, "takenAt"); source = J.str(j, "source"); created = J.date(j, "created")
    }

    var ext: String { (name as NSString).pathExtension.lowercased() }
    var isImage: Bool { DriveKinds.image.contains(ext) }
    var isVideo: Bool { DriveKinds.video.contains(ext) }

    /// The file itself goes as a multipart part, never in this dictionary.
    var fields: [String: Any] { ["name": name, "folderPath": folderPath, "deleted": PBDate.format(deleted)] }

    var isUploaded: Bool { !file.isEmpty }
}

enum DriveKinds {
    static let image: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "avif", "dng"]
    static let video: Set<String> = ["mp4", "mov", "m4v", "3gp", "webm", "mkv"]
    /// What PocketBase can make thumbnails of (`?thumb=320x320`).
    static let thumbable: Set<String> = ["jpg", "jpeg", "png", "gif", "webp"]
}
