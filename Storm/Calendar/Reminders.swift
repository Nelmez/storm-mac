import Foundation
import AppKit
import UserNotifications

/// How this Mac reminds you. Per device (the phone has its own), stored in UserDefaults, not synced.
/// Same defaults and rules as the Android app (core/.../Reminders.kt).
enum ReminderPrefs {
    static let enabledKey = "reminders.enabled"
    /// Minutes before timed events that have no reminder of their own; -1 = off.
    static let eventMinutesKey = "reminders.eventMinutes"
    /// Minute of the day for tasks due today and all-day events; -1 = off.
    static let dailyMinuteKey = "reminders.dailyMinute"

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [enabledKey: true, eventMinutesKey: 10, dailyMinuteKey: 8 * 60])
    }

    static var enabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }
    static var eventMinutes: Int? { let m = UserDefaults.standard.integer(forKey: eventMinutesKey); return m >= 0 ? m : nil }
    static var dailyMinute: Int? { let m = UserDefaults.standard.integer(forKey: dailyMinuteKey); return m >= 0 ? m : nil }
}

struct PlannedReminder {
    enum Kind: String { case event, task }
    let key: String
    let at: Date
    let kind: Kind
    let targetID: String
    let title: String
    let body: String
}

/// Works out which notifications this Mac should show, from its own copy of the data, so they fire
/// even when the server is unreachable.
/// - Timed events: the event's own reminders, else the default minutes before.
/// - All-day events, and open tasks due that day: at the daily time.
/// - Tasks with a due time: their own reminders (minutes before; none = at the time), instead of the daily one.
enum ReminderPlanner {
    static func plan(tasks: [TaskItem], events: [CalendarEvent], now: Date, horizon: Date,
                     enabled: Bool, eventMinutes: Int?, dailyMinute: Int?, calendar: Calendar = .current) -> [PlannedReminder] {
        guard enabled else { return [] }
        var out: [PlannedReminder] = []
        func add(_ r: PlannedReminder) { if r.at > now && r.at <= horizon { out.append(r) } }
        func atDaily(_ day: Date, _ minute: Int) -> Date? {
            calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: calendar.startOfDay(for: day))
        }
        let time = DateFormatter()
        time.dateFormat = "HH:mm"

        let maxLead = TimeInterval((events.flatMap(\.reminders).max() ?? 0) * 60 + 86_400)
        for occ in Recurrence.expand(events, from: now.addingTimeInterval(-86_400), to: horizon.addingTimeInterval(maxLead), calendar: calendar) {
            let e = occ.event
            let title = e.title.isEmpty ? "Event" : e.title
            if e.allDay {
                guard let minute = dailyMinute ?? (e.reminders.isEmpty ? nil : 8 * 60), let at = atDaily(occ.start, minute) else { continue }
                add(PlannedReminder(key: "e:\(occ.id):day", at: at, kind: .event, targetID: e.id, title: title, body: "All day today"))
                continue
            }
            var leads = Set(e.reminders.filter { $0 >= 0 })
            if leads.isEmpty, let d = eventMinutes { leads = [d] }
            for m in leads {
                let start = time.string(from: occ.start)
                let body = m == 0 ? "Starting now · \(start)" : "In \(describe(m)) · \(start)"
                add(PlannedReminder(key: "e:\(occ.id):\(m)", at: occ.start.addingTimeInterval(TimeInterval(-m * 60)),
                                    kind: .event, targetID: e.id, title: title, body: body))
            }
        }

        // Tasks with a due time: their own reminders (none = at the time) instead of the morning one.
        for t in tasks where !t.completed {
            guard let dueAt = t.dueAt else { continue }
            let clock = time.string(from: dueAt)
            let own = Set(t.reminders.filter { $0 >= 0 })
            let leads: [Int] = own.isEmpty ? [0] : own.sorted()
            for m in leads {
                let text = m == 0 ? "Due now · \(clock)" : "Due in \(describe(m)) · \(clock)"
                add(PlannedReminder(key: "t:\(t.id):\(Int(dueAt.timeIntervalSince1970)):\(m)", at: dueAt.addingTimeInterval(TimeInterval(-m * 60)),
                                    kind: .task, targetID: t.id, title: t.title.isEmpty ? "Task" : t.title,
                                    body: t.priority == .high ? "\(text) · high priority" : text))
            }
        }
        if let minute = dailyMinute {
            for t in tasks where !t.completed && t.dueMinute == nil {
                guard let due = t.due, let at = atDaily(due, minute) else { continue }
                add(PlannedReminder(key: "t:\(t.id):\(Recurrence.dayKey(due, calendar))", at: at, kind: .task, targetID: t.id,
                                    title: t.title.isEmpty ? "Task" : t.title,
                                    body: t.priority == .high ? "Due today · high priority" : "Due today"))
            }
        }
        var seen = Set<String>()
        return out.sorted { $0.at < $1.at }.filter { seen.insert($0.key).inserted }
    }

    static func describe(_ minutes: Int) -> String {
        if minutes % 1440 == 0 { return minutes == 1440 ? "1 day" : "\(minutes / 1440) days" }
        if minutes % 60 == 0 { return minutes == 60 ? "1 hour" : "\(minutes / 60) hours" }
        return "\(minutes) min"
    }
}

/// Schedules the plan with Notification Center. macOS keeps at most 64 pending per app, so only the
/// soonest 60 within a week are scheduled; the rest follow as the app reschedules after each sync.
final class ReminderScheduler: NSObject, UNUserNotificationCenterDelegate {
    private let center = UNUserNotificationCenter.current()
    private let prefix = "storm.reminder."
    private static let taskCategory = "storm.task"
    private static let doneAction = "storm.done"
    private var lastSignature = 0

    /// Called with a task id when "Done" is clicked on a task reminder.
    var onTaskDone: ((String) -> Void)?

    override init() {
        super.init()
        ReminderPrefs.registerDefaults()
        center.delegate = self
        let done = UNNotificationAction(identifier: Self.doneAction, title: "Done", options: [])
        center.setNotificationCategories([UNNotificationCategory(identifier: Self.taskCategory, actions: [done], intentIdentifiers: [])])
    }

    func requestPermission() {
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func reschedule(events: [CalendarEvent], tasks: [TaskItem]) {
        let now = Date()
        let plan = ReminderPlanner.plan(tasks: tasks, events: events, now: now, horizon: now.addingTimeInterval(7 * 86_400),
                                        enabled: ReminderPrefs.enabled, eventMinutes: ReminderPrefs.eventMinutes,
                                        dailyMinute: ReminderPrefs.dailyMinute)
        let chosen = plan.prefix(60).map(request(for:))

        // A task ticked off anywhere (phone, watch, here) takes its reminder out of Notification Center too.
        let open = Set(tasks.filter { !$0.completed }.map(\.id))
        let center = self.center
        let prefix = self.prefix
        center.getDeliveredNotifications { delivered in
            let stale = delivered.map(\.request.identifier).filter { id in
                guard id.hasPrefix(prefix + "t:") else { return false }
                let parts = id.dropFirst(prefix.count).split(separator: ":")
                return parts.count > 1 && !open.contains(String(parts[1]))
            }
            if !stale.isEmpty { center.removeDeliveredNotifications(withIdentifiers: stale) }
        }

        var hasher = Hasher()
        chosen.forEach { hasher.combine($0.identifier); hasher.combine($0.content.title); hasher.combine($0.content.body) }
        let signature = hasher.finalize()
        guard signature != lastSignature else { return }
        lastSignature = signature

        center.getPendingNotificationRequests { pending in
            let ours = pending.map(\.identifier).filter { $0.hasPrefix(prefix) }
            center.removePendingNotificationRequests(withIdentifiers: ours)
            for request in chosen { center.add(request) }
        }
    }

    private func request(for r: PlannedReminder) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = r.title
        content.body = r.body
        content.sound = .default
        content.threadIdentifier = r.kind == .task ? "storm.tasks" : "storm.events"
        content.userInfo = ["kind": r.kind.rawValue, "target": r.targetID]
        if r.kind == .task { content.categoryIdentifier = Self.taskCategory }
        let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: r.at)
        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
        return UNNotificationRequest(identifier: prefix + r.key, content: content, trigger: trigger)
    }

    // MARK: UNUserNotificationCenterDelegate

    /// Show reminders as banners even while Storm is the active app.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .list])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        if response.actionIdentifier == Self.doneAction, let id = info["target"] as? String {
            DispatchQueue.main.async { self.onTaskDone?(id) }
        } else if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            DispatchQueue.main.async { NSApp.activate(ignoringOtherApps: true) }
        }
        completionHandler()
    }

    static func describe(_ minutes: Int) -> String { ReminderPlanner.describe(minutes) }
}
