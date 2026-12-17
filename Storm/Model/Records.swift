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
    /// Subject id when this task is homework (timetable).
    var subject: String?
    /// Checklist of steps inside the task.
    var subtasks: [Subtask] = []
    /// Repeat rule, same JSON as events. Ticking a repeating task makes the next one (TaskRepeat).
    var recurrence: RecurrenceRule?
    /// Minute of the day it is due (local wall clock; 9:30 = 570). nil = just the day. `due` stays the day at noon either way.
    var dueMinute: Int?
    /// Minutes before the due time to remind. Empty = at the due time. Only used when `dueMinute` is set.
    var reminders: [Int] = []
    var deleted: Date?

    init(id: String = StormID.make(), title: String, due: Date? = nil, project: String? = nil, subject: String? = nil) {
        self.id = id; self.title = title; self.due = due; self.project = project; self.subject = subject
    }

    var subtasksDone: Int { subtasks.filter(\.done).count }
    var repeats: Bool { (recurrence?.frequency ?? .none) != .none }

    /// The moment it is due: the due day at `dueMinute`, or nil when it has no day or no time.
    var dueAt: Date? {
        guard let due, let m = dueMinute else { return nil }
        return Calendar.current.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: due)
    }

    /// What to sort by: the exact moment when it has a time, else the day (at noon).
    var sortKey: Date? { dueAt ?? due }

    /// "09:30" for the wire; "" when there is no time.
    static func clockString(_ minute: Int?) -> String {
        guard let minute else { return "" }
        return String(format: "%02d:%02d", minute / 60, minute % 60)
    }

    static func parseClock(_ s: String) -> Int? {
        let parts = s.trimmingCharacters(in: .whitespaces).split(separator: ":")
        guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]), (0..<24).contains(h), (0..<60).contains(m) else { return nil }
        return h * 60 + m
    }

    init(json j: [String: Any]) {
        id = J.str(j, "id"); title = J.str(j, "title"); notes = J.str(j, "notes")
        completed = J.bool(j, "completed"); due = J.date(j, "due")
        priority = Priority(rawValue: J.str(j, "priority")) ?? .medium
        project = J.optStr(j, "project"); deleted = J.date(j, "deleted")
        subject = J.optStr(j, "subject")
        subtasks = Subtask.list(from: j["subtasks"])
        recurrence = RecurrenceRule(json: j["recurrence"])
        dueMinute = Self.parseClock(J.str(j, "dueTime"))
        reminders = (j["reminders"] as? [NSNumber])?.map(\.intValue) ?? []
    }

    var fields: [String: Any] {
        var f: [String: Any] = [
            "title": title, "notes": notes, "completed": completed, "due": PBDate.format(due),
            "dueTime": due == nil ? "" : Self.clockString(dueMinute), "reminders": reminders,
            "priority": priority.rawValue, "project": project ?? "", "subject": subject ?? "",
            "subtasks": subtasks.filter { !$0.title.trimmingCharacters(in: .whitespaces).isEmpty }.map(\.json),
            "deleted": PBDate.format(deleted),
        ]
        f["recurrence"] = repeats ? recurrence!.json : NSNull()
        return f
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

// MARK: - Subtasks (JSON array inside a task, same shape as Android)

struct Subtask: Identifiable, Hashable {
    var id: String = StormID.make()
    var title: String
    var done: Bool = false

    var json: [String: Any] { ["id": id, "title": title, "done": done] }

    static func list(from value: Any?) -> [Subtask] {
        guard let arr = value as? [Any] else { return [] }
        return arr.compactMap { e in
            guard let o = e as? [String: Any] else { return nil }
            let title = J.str(o, "title")
            guard !title.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            return Subtask(id: J.optStr(o, "id") ?? StormID.make(), title: title, done: J.bool(o, "done"))
        }
    }
}

// MARK: - Timetable (subjects + weekly lessons)

struct Subject: SyncModel {
    static let collection = "subjects"
    /// Colours offered for subjects; the phone offers the same list.
    static let palette = ["#8B97FF", "#FFB547", "#5EE0B0", "#F472B6", "#60A5FA", "#A78BFA", "#FF7A59", "#22D3EE", "#A3E635", "#F87171"]

    var id: String
    var name: String
    var color: String
    var teacher: String = ""
    var room: String = ""
    var deleted: Date?

    init(id: String = StormID.make(), name: String, color: String = Subject.palette[0]) {
        self.id = id; self.name = name; self.color = color
    }

    init(json j: [String: Any]) {
        id = J.str(j, "id"); name = J.str(j, "name"); color = J.optStr(j, "color") ?? "#4c57ae"
        teacher = J.str(j, "teacher"); room = J.str(j, "room"); deleted = J.date(j, "deleted")
    }

    var fields: [String: Any] {
        ["name": name, "color": color, "teacher": teacher, "room": room, "deleted": PBDate.format(deleted)]
    }
}

/// Minutes since midnight, written as "HH:mm" local wall-clock time.
struct ClockTime: Hashable, Comparable {
    var minutes: Int

    init(minutes: Int) { self.minutes = max(0, min(23 * 60 + 59, minutes)) }
    init(hour: Int, minute: Int) { self.init(minutes: hour * 60 + minute) }

    init?(_ s: String) {
        let parts = s.trimmingCharacters(in: .whitespaces).split(separator: ":")
        guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]), (0..<24).contains(h), (0..<60).contains(m) else { return nil }
        self.init(hour: h, minute: m)
    }

    var hour: Int { minutes / 60 }
    var minute: Int { minutes % 60 }
    var text: String { String(format: "%02d:%02d", hour, minute) }

    func adding(_ m: Int) -> ClockTime { ClockTime(minutes: minutes + m) }

    /// This time on [day], in the Mac's time zone.
    func on(_ day: Date) -> Date {
        Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
    }

    static func from(_ date: Date) -> ClockTime {
        let c = Calendar.current.dateComponents([.hour, .minute], from: date)
        return ClockTime(hour: c.hour ?? 0, minute: c.minute ?? 0)
    }

    static func < (a: ClockTime, b: ClockTime) -> Bool { a.minutes < b.minutes }
}

/// One weekly lesson. `weekday` is ISO: 1 = Monday ... 7 = Sunday (Android's DayOfWeek numbering).
struct Lesson: SyncModel {
    static let collection = "lessons"
    var id: String
    var subject: String
    var weekday: Int
    var start: ClockTime
    var end: ClockTime
    var room: String = ""
    var deleted: Date?

    init(id: String = StormID.make(), subject: String, weekday: Int, start: ClockTime, end: ClockTime) {
        self.id = id; self.subject = subject; self.weekday = weekday; self.start = start; self.end = end
    }

    init(json j: [String: Any]) {
        id = J.str(j, "id"); subject = J.str(j, "subject")
        weekday = J.int(j, "weekday") ?? 0
        start = ClockTime(J.str(j, "start")) ?? ClockTime(hour: 8, minute: 0)
        let e = ClockTime(J.str(j, "end"))
        end = (e != nil && e! > start) ? e! : start.adding(45)
        room = J.str(j, "room"); deleted = J.date(j, "deleted")
    }

    /// Rows with a weekday outside 1...7 are ignored, like on the phone.
    var isValid: Bool { (1...7).contains(weekday) }

    var fields: [String: Any] {
        ["subject": subject, "weekday": weekday, "start": start.text, "end": end.text, "room": room, "deleted": PBDate.format(deleted)]
    }

    /// ISO weekday (1 = Monday) of a date.
    static func isoWeekday(_ date: Date) -> Int {
        let w = Calendar.current.component(.weekday, from: date) // 1 = Sunday
        return w == 1 ? 7 : w - 1
    }

    static func dayName(_ iso: Int, short: Bool = false) -> String {
        let symbols = short ? Calendar.current.shortStandaloneWeekdaySymbols : Calendar.current.standaloneWeekdaySymbols
        return symbols[iso % 7] // symbols[0] is Sunday
    }
}

/// Same rules as Android's core Timetable object.
enum Timetable {
    static func lessons(_ all: [Lesson], on day: Date) -> [Lesson] {
        let w = Lesson.isoWeekday(day)
        return all.filter { $0.weekday == w }.sorted { ($0.start, $0.end.minutes) < ($1.start, $1.end.minutes) }
    }

    /// The next day strictly after [after] with a lesson of [subject], or nil if it has none.
    static func nextLessonDay(_ all: [Lesson], subject: String, after: Date) -> Date? {
        let days = Set(all.filter { $0.subject == subject }.map(\.weekday))
        guard !days.isEmpty else { return nil }
        let cal = Calendar.current
        let start = cal.startOfDay(for: after)
        for i in 1...7 {
            let d = cal.date(byAdding: .day, value: i, to: start)!
            if days.contains(Lesson.isoWeekday(d)) { return d }
        }
        return nil
    }

    /// Monday to Friday, plus Saturday/Sunday only when they have lessons.
    static func schoolDays(_ all: [Lesson]) -> [Int] {
        let used = Set(all.map(\.weekday))
        return (1...7).filter { $0 <= 5 || used.contains($0) }
    }

    /// The date this ISO weekday next falls on, today included.
    static func nextDate(weekday: Int, from today: Date = Date()) -> Date {
        let cal = Calendar.current
        let start = cal.startOfDay(for: today)
        let delta = (weekday - Lesson.isoWeekday(start) + 7) % 7
        return cal.date(byAdding: .day, value: delta, to: start)!
    }
}

extension Lesson {
    /// Imported from Kreda (the eduVULCAN app) on the phone. The phone gives these ids starting with "kreda"
    /// and replaces them at each import, so edits belong in the school diary.
    var fromKreda: Bool { id.hasPrefix("kreda") }
}
