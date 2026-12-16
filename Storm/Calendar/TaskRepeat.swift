import Foundation

/// Repeating tasks (docs/SYNC-SPEC.md "Repeating tasks"; same rules as Android's core TaskRepeat.kt).
///
/// A repeating task is one ordinary task with a `recurrence` rule. Ticking it off keeps the done one as
/// history (its rule is cleared, so un-ticking and re-ticking can't spawn twice) and creates the next task
/// with the rule, same title, notes, priority, project, subject and steps (all unticked). The next due day
/// steps from the old due day by the interval, skipping days already past, so a daily task forgotten for
/// a week comes back today rather than seven times.
enum TaskRepeat {
    static func nextDue(from due: Date, rule: RecurrenceRule, today: Date = Date(), calendar: Calendar = .current) -> Date? {
        let component: Calendar.Component
        switch rule.frequency {
        case .none: return nil
        case .daily: component = .day
        case .weekly: component = .weekOfYear
        case .monthly: component = .month
        }
        let interval = max(1, rule.interval)
        let base = calendar.startOfDay(for: due)
        let startOfToday = calendar.startOfDay(for: today)
        // Always n × interval from the first due day, so 31 Jan monthly → 28 Feb → 31 Mar.
        var n = 1
        var next = calendar.date(byAdding: component, value: n * interval, to: base)!
        while next < startOfToday && n < 10_000 {
            n += 1
            next = calendar.date(byAdding: component, value: n * interval, to: base)!
        }
        if let end = rule.endDate, next > calendar.startOfDay(for: end) { return nil }
        // Due dates live at local noon.
        return calendar.date(bySettingHour: 12, minute: 0, second: 0, of: next)
    }

    /// The task that follows `task` once it is ticked off, or nil when it doesn't repeat or the series ended.
    static func nextTask(after task: TaskItem, today: Date = Date()) -> TaskItem? {
        guard let rule = task.recurrence, rule.frequency != .none,
              let due = nextDue(from: task.due ?? today, rule: rule, today: today) else { return nil }
        var next = TaskItem(title: task.title, due: due, project: task.project, subject: task.subject)
        next.notes = task.notes
        next.priority = task.priority
        next.subtasks = task.subtasks.map { var s = $0; s.done = false; return s }
        next.recurrence = rule
        next.dueMinute = task.dueMinute
        next.reminders = task.reminders
        return next
    }

    /// "Daily", "Every 2 weeks", "Monthly".
    static func label(_ rule: RecurrenceRule?) -> String? {
        guard let rule, rule.frequency != .none else { return nil }
        let i = max(1, rule.interval)
        switch rule.frequency {
        case .none: return nil
        case .daily: return i == 1 ? "Daily" : "Every \(i) days"
        case .weekly: return i == 1 ? "Weekly" : "Every \(i) weeks"
        case .monthly: return i == 1 ? "Monthly" : "Every \(i) months"
        }
    }
}
