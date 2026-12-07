import Foundation
import UserNotifications

/// One concrete appearance of an event on the calendar.
struct Occurrence: Identifiable, Hashable {
    let event: CalendarEvent
    let start: Date
    let end: Date
    var id: String { "\(event.id)_\(Int(start.timeIntervalSince1970))" }
}

/// Port of Hub's `expandEventsForDateRange` (src/lib/recurrence.ts) so a recurring
/// event lands on the same days on every device. Steps are done with the local
/// Calendar, so a 9:00 weekly event stays at 9:00 across daylight-saving changes.
enum Recurrence {
    static func expand(_ events: [CalendarEvent], from rangeStart: Date, to rangeEnd: Date, calendar: Calendar = .current) -> [Occurrence] {
        var out: [Occurrence] = []
        for event in events {
            let duration = max(0, event.end.timeIntervalSince(event.start))
            let rule = event.recurrence ?? RecurrenceRule()
            let interval = max(1, rule.interval)

            guard rule.frequency != .none else {
                if event.start <= rangeEnd && event.end >= rangeStart {
                    out.append(Occurrence(event: event, start: event.start, end: event.end))
                }
                continue
            }

            let component: Calendar.Component
            switch rule.frequency {
            case .daily: component = .day
            case .weekly: component = .weekOfYear
            case .monthly: component = .month
            case .none: continue
            }

            // Jump close to the window instead of walking from the first occurrence.
            var step = 0
            if event.start < rangeStart {
                let approx = calendar.dateComponents([component], from: event.start, to: rangeStart)
                let n = (component == .day ? approx.day : component == .weekOfYear ? approx.weekOfYear : approx.month) ?? 0
                step = max(0, n / interval - 1)
            }

            var count = 0
            while count < 1000 {
                // Add from the base date each time (not cumulatively) so Jan 31 monthly → Feb 28 → Mar 31.
                guard let s = calendar.date(byAdding: component, value: step * interval, to: event.start) else { break }
                if let endDate = rule.endDate, s > endDate { break }
                if s > rangeEnd { break }
                let e = s.addingTimeInterval(duration)
                if e >= rangeStart && !event.exceptions.contains(dayKey(s, calendar)) {
                    out.append(Occurrence(event: event, start: s, end: e))
                    count += 1
                }
                step += 1
            }
        }
        return out.sorted { $0.start < $1.start }
    }

    /// "yyyy-MM-dd" of a date in the given calendar's time zone (key for `exceptions`).
    static func dayKey(_ date: Date, _ calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

/// Schedules local notifications from this Mac's own copy of the events, so reminders
/// fire even when the server is unreachable. macOS keeps at most 64 pending, so we
/// only schedule the next week's worth.
final class ReminderScheduler {
    private let center = UNUserNotificationCenter.current()
    private let prefix = "storm.reminder."
    private var lastSignature = 0

    func requestPermission() {
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func reschedule(events: [CalendarEvent]) {
        let now = Date()
        let horizon = now.addingTimeInterval(7 * 24 * 3600)
        let withReminders = events.filter { !$0.reminders.isEmpty }

        var requests: [(Date, UNNotificationRequest)] = []
        for occ in Recurrence.expand(withReminders, from: now, to: horizon.addingTimeInterval(24 * 3600)) {
            for minutes in Set(occ.event.reminders) {
                let fire = occ.start.addingTimeInterval(TimeInterval(-minutes * 60))
                guard fire > now, fire < horizon else { continue }
                let content = UNMutableNotificationContent()
                content.title = occ.event.title
                content.body = minutes == 0 ? "Starting now" : "Starts in \(Self.describe(minutes))"
                content.sound = .default
                let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
                let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
                let id = "\(prefix)\(occ.id).\(minutes)"
                requests.append((fire, UNNotificationRequest(identifier: id, content: content, trigger: trigger)))
            }
        }
        requests.sort { $0.0 < $1.0 }
        let chosen = requests.prefix(60).map(\.1)

        var hasher = Hasher()
        chosen.forEach { hasher.combine($0.identifier); hasher.combine($0.content.title) }
        let signature = hasher.finalize()
        guard signature != lastSignature else { return }
        lastSignature = signature

        let center = self.center
        let prefix = self.prefix
        center.getPendingNotificationRequests { pending in
            let ours = pending.map(\.identifier).filter { $0.hasPrefix(prefix) }
            center.removePendingNotificationRequests(withIdentifiers: ours)
            for request in chosen { center.add(request) }
        }
    }

    static func describe(_ minutes: Int) -> String {
        if minutes % 1440 == 0 { return minutes == 1440 ? "1 day" : "\(minutes / 1440) days" }
        if minutes % 60 == 0 { return minutes == 60 ? "1 hour" : "\(minutes / 60) hours" }
        return "\(minutes) min"
    }
}
