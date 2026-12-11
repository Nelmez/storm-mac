import SwiftUI

/// Today: greeting, the summary card, weather, what's next, lessons, overdue and today's tasks.
/// Same structure and wording as the phone's Today screen.
struct TodayView: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var weather: WeatherStore
    @EnvironmentObject var nav: Navigator
    @Environment(\.storm) var t
    @State private var editingEvent: CalendarEvent?
    @State private var editingTask: TaskItem?

    var body: some View {
        // Re-evaluated every minute so "happening now" and the greeting stay current.
        TimelineView(.everyMinute) { context in
            content(now: context.date)
        }
        .navigationTitle("Today")
        .sheet(item: $editingEvent) { EventEditor(event: $0) }
        .sheet(item: $editingTask) { TaskEditor(task: $0) }
    }

    @ViewBuilder private func content(now: Date) -> some View {
        let cal = Calendar.current
        let start = cal.startOfDay(for: now)
        let end = cal.date(byAdding: .day, value: 1, to: start)!
        let occ = Recurrence.expand(store.events, from: start, to: end.addingTimeInterval(-1))
        let timed = occ.filter { !$0.event.allDay }.sorted { $0.start < $1.start }
        let allDay = occ.filter { $0.event.allDay }
        let upcoming = timed.filter { $0.end > now }
        let overdue = store.tasks.filter { !$0.completed && ($0.due ?? .distantFuture) < start }
            .sorted { ($0.due ?? .distantPast) < ($1.due ?? .distantPast) }
        let todays = store.tasks.filter { $0.due.map(cal.isDateInToday) ?? false }
            .sorted { ($0.completed ? 1 : 0, Self.rank($0.priority), $0.title) < ($1.completed ? 1 : 0, Self.rank($1.priority), $1.title) }
        let done = todays.filter(\.completed).count
        let lessons = Timetable.lessons(store.lessons, on: start)
        let lessonsLeft = Timetable.lessonsLeft(store.lessons, now: now)

        StormPage {
            header(now: now)

            HeroCard(open: todays.count - done, done: done, overdue: overdue.count,
                     eventsLeft: upcoming.count, eventsTotal: timed.count,
                     lessonsLeft: lessonsLeft.count, lessonsTotal: lessons.count,
                     lessonTag: lessonTag(now: now)) { nav.section = .tasks }
                .padding(.top, 18)

            if weather.enabled && weather.forecast?.now() != nil {
                StormCard(padding: 16) { WeatherCard() }.padding(.top, 12)
            }

            SectionTitle(title: "Next up") { TextLink("Calendar") { nav.section = .calendar } }
            if !allDay.isEmpty {
                HStack(spacing: 6) {
                    ForEach(allDay) { o in
                        Chip(text: o.event.title, dot: store.projectColor(o.event.project, fallback: t.primary))
                            .onTapGesture { editingEvent = o.event }
                    }
                }
                .padding(.bottom, 10)
            }
            if let next = upcoming.first {
                NextUpCard(occurrence: next, now: now) { editingEvent = next.event }
                VStack(spacing: 8) {
                    ForEach(upcoming.dropFirst().prefix(4)) { o in
                        TimelineEventRow(occurrence: o, now: now) { editingEvent = o.event }
                    }
                }
                .padding(.top, 8)
            } else {
                StormCard(padding: 16) {
                    HStack(spacing: 14) {
                        IconTile(systemImage: "calendar", color: t.mint)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(timed.isEmpty ? "No events today" : "That's all for today").font(.headline)
                            Text(timed.isEmpty ? "Nothing on the calendar." : "Nothing else on the calendar.")
                                .font(.callout).foregroundStyle(t.onSurfaceVariant)
                        }
                    }
                }
            }

            if !lessons.isEmpty {
                SectionTitle(title: "Lessons", count: lessonsLeft.count) { TextLink("Timetable") { nav.section = .timetable } }
                StormCard(padding: 8) {
                    VStack(spacing: 2) {
                        ForEach(lessons) { LessonRow(lesson: $0, date: start).padding(.horizontal, 6).padding(.vertical, 4) }
                    }
                }
            }

            if !overdue.isEmpty {
                SectionTitle("Overdue", count: overdue.count, color: t.danger)
                TaskCard(tasks: overdue) { editingTask = $0 }
            }

            SectionTitle(title: "Today's tasks", count: todays.count) { TextLink("All tasks") { nav.section = .tasks } }
            QuickAddField(placeholder: "Add a task for today") { title in
                store.addTask(title: title, due: cal.date(bySettingHour: 12, minute: 0, second: 0, of: now))
            }
            .padding(.bottom, 8)
            if todays.isEmpty {
                StormCard(padding: 16) {
                    HStack(spacing: 14) {
                        IconTile(systemImage: "checkmark.circle", color: t.primary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Nothing due today").font(.headline)
                            Text("Type above and press Return to plan something.").font(.callout).foregroundStyle(t.onSurfaceVariant)
                        }
                    }
                }
            } else {
                TaskCard(tasks: todays) { editingTask = $0 }
            }
        }
    }

    private func header(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(now.formatted(.dateTime.weekday(.wide).day().month(.wide)).uppercased())
                .font(.caption.weight(.semibold)).tracking(0.6)
                .foregroundStyle(t.primary)
            Text(greeting(now)).font(.system(size: 30, weight: .semibold))
            SyncChip().padding(.top, 2)
        }
    }

    /// "Now: Maths until 10:45" or "Next: Maths 10:00", like the phone; nil once school is over.
    private func lessonTag(now: Date) -> String? {
        guard let hit = Timetable.nowOrNext(store.lessons, now: now) else { return nil }
        let lesson = hit.lesson
        let name = store.subject(lesson.subject).map(\.name).flatMap { $0.isEmpty ? nil : $0 } ?? "Lesson"
        return hit.isNow ? "Now: \(name) until \(lesson.end.text)" : "Next: \(name) \(lesson.start.text)"
    }

    static func rank(_ p: Priority) -> Int {
        switch p { case .high: return 0; case .medium: return 1; case .low: return 2 }
    }
}

/// The big flat card at the top of Today: headline, counts and the done ring.
struct HeroCard: View {
    @Environment(\.storm) var t
    let open: Int
    let done: Int
    let overdue: Int
    let eventsLeft: Int
    let eventsTotal: Int
    var lessonsLeft = 0
    var lessonsTotal = 0
    var lessonTag: String? = nil
    let onTap: () -> Void

    var body: some View {
        let total = open + done
        let progress = total == 0 ? 0 : Double(done) / Double(total)
        Button(action: onTap) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Today").font(.callout.weight(.medium)).foregroundStyle(t.onPrimaryContainer.opacity(0.8))
                    Text(todayHeadline(open: open, done: done, eventsLeft: eventsLeft, eventsTotal: eventsTotal,
                                       lessonsLeft: lessonsLeft, lessonsTotal: lessonsTotal))
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(t.onPrimaryContainer)
                        .contentTransition(.numericText())
                    HStack(spacing: 6) {
                        if eventsTotal > 0 {
                            Chip(text: eventsTotal == 1 ? "1 event" : "\(eventsTotal) events",
                                 fg: t.onPrimaryContainer, bg: t.onPrimaryContainer.opacity(0.1))
                        }
                        if let lessonTag {
                            Chip(text: lessonTag, systemImage: "graduationcap", fg: t.onPrimaryContainer, bg: t.onPrimaryContainer.opacity(0.1))
                        }
                        if overdue > 0 {
                            Chip(text: "\(overdue) overdue", dot: t.danger, fg: t.onPrimaryContainer, bg: t.onPrimaryContainer.opacity(0.1))
                        }
                        if done > 0 {
                            Chip(text: "\(done) done", systemImage: "checkmark", fg: t.onPrimaryContainer, bg: t.onPrimaryContainer.opacity(0.1))
                        }
                    }
                    .padding(.top, 8)
                }
                Spacer(minLength: 16)
                if total > 0 {
                    ProgressRing(progress: progress, track: t.onPrimaryContainer.opacity(0.14), fill: t.primary, label: t.onPrimaryContainer)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(t.primaryContainer, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(PressableStyle())
        .animation(Motion.standard, value: open)
        .animation(Motion.standard, value: done)
    }
}

/// Slight shrink while pressed, for big tappable cards.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(Motion.quick, value: configuration.isPressed)
    }
}

/// "Synced" / "3 waiting" / "Offline" pill under the greeting.
struct SyncChip: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.storm) var t

    var body: some View {
        let (text, color): (String, Color) = {
            switch store.syncState {
            case .syncing: return ("Syncing", t.amber)
            case .needsSignIn: return ("Sign in again", t.danger)
            case .error: return ("Sync problem", t.danger)
            case .offline: return ("Offline", t.onSurfaceVariant)
            case .idle:
                if store.pendingChanges > 0 { return ("\(store.pendingChanges) waiting", t.amber) }
                if !store.isSignedIn { return ("Not signed in", t.danger) }
                return (store.lastSync == nil ? "Up to date" : "Synced", t.mint)
            }
        }()
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).font(.callout.weight(.medium))
        }
        .padding(.horizontal, 10).padding(.vertical, 4)
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(t.outlineVariant))
        .help(store.syncState.detail ?? (store.lastSync.map { "Last synced \($0.formatted(date: .omitted, time: .shortened))" } ?? ""))
        .animation(Motion.quick, value: text)
    }
}

/// The first event still to come (or happening now), as a prominent card.
struct NextUpCard: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var weather: WeatherStore
    @Environment(\.storm) var t
    let occurrence: Occurrence
    let now: Date
    let onOpen: () -> Void

    var body: some View {
        let e = occurrence.event
        let isNow = occurrence.start <= now
        let mins = Int(occurrence.start.timeIntervalSince(now) / 60)
        let eyebrow = isNow ? "HAPPENING NOW" : (mins < 60 ? "IN \(max(1, mins)) MIN" : "NEXT")
        Button(action: onOpen) {
            HStack(spacing: 14) {
                Text(Fmt.time(occurrence.start))
                    .font(.callout.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(t.primary)
                    .lineLimit(1).fixedSize()
                    .padding(.horizontal, 10)
                    .frame(minWidth: 58, minHeight: 46)
                    .background(t.primaryContainer, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(eyebrow).font(.caption2.weight(.bold)).tracking(0.5).foregroundStyle(t.primary)
                    Text(e.title).font(.headline).foregroundStyle(.primary)
                    Text("\(Fmt.time(occurrence.start)) – \(Fmt.time(occurrence.end))")
                        .font(.callout).foregroundStyle(t.onSurfaceVariant)
                }
                Spacer()
                if let w = weather.forEvent(start: occurrence.start, allDay: false) { WeatherTag(hour: w) }
                Image(systemName: "chevron.right").font(.callout.weight(.semibold)).foregroundStyle(t.onSurfaceVariant)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(t.surfaceContainer, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .contextMenu { EventMenu(event: e, onEdit: onOpen) }
    }
}

/// Later events on Today: time column beside a card with the project colour bar.
struct TimelineEventRow: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var weather: WeatherStore
    @Environment(\.storm) var t
    let occurrence: Occurrence
    let now: Date
    let onOpen: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(Fmt.time(occurrence.start)).font(.callout.weight(.medium)).monospacedDigit()
                Text(Fmt.time(occurrence.end)).font(.caption).monospacedDigit().foregroundStyle(t.onSurfaceVariant)
            }
            .lineLimit(1)
            .fixedSize()
            .frame(minWidth: 50, alignment: .leading)
            .padding(.top, 10)
            EventCardRow(occurrence: occurrence, onOpen: onOpen)
        }
    }
}

/// Card with a colour bar, title, length · project, repeat/bell icons and weather.
struct EventCardRow: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var weather: WeatherStore
    @Environment(\.storm) var t
    let occurrence: Occurrence
    var showTime = false
    let onOpen: () -> Void

    var body: some View {
        let e = occurrence.event
        let past = occurrence.end <= Date()
        Button(action: onOpen) {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(store.projectColor(e.project, fallback: t.primary))
                    .frame(width: 4)
                    .frame(maxHeight: .infinity)
                    .padding(.vertical, 2)
                VStack(alignment: .leading, spacing: 3) {
                    Text(e.title).font(.body.weight(.medium)).foregroundStyle(past ? t.onSurfaceVariant : .primary)
                    HStack(spacing: 5) {
                        if showTime {
                            Text(e.allDay ? "All day" : "\(Fmt.time(occurrence.start)) – \(Fmt.time(occurrence.end))")
                        } else if !e.allDay {
                            Text(Fmt.duration(occurrence.end.timeIntervalSince(occurrence.start)))
                        }
                        if let p = store.project(e.project) { Text("·"); Text(p.name) }
                        if e.isRecurring { Image(systemName: "repeat") }
                        if !e.reminders.isEmpty { Image(systemName: "bell") }
                    }
                    .font(.caption).foregroundStyle(t.onSurfaceVariant)
                    .lineLimit(1)
                }
                Spacer()
                if !past, let w = weather.forEvent(start: occurrence.start, allDay: e.allDay) { WeatherTag(hour: w) }
            }
            .padding(.vertical, 10).padding(.horizontal, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .background(t.surfaceContainer, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .contextMenu { EventMenu(event: e, onEdit: onOpen) }
    }
}

struct EventMenu: View {
    @EnvironmentObject var store: AppStore
    let event: CalendarEvent
    let onEdit: () -> Void
    var body: some View {
        Button("Edit…", action: onEdit)
        Button(event.isRecurring ? "Delete all repeats" : "Delete", role: .destructive) {
            withAnimation(Motion.standard) { store.delete(event) }
        }
    }
}

/// A flat card of task rows with hover highlight and animated reordering.
struct TaskCard: View {
    @EnvironmentObject var store: AppStore
    let tasks: [TaskItem]
    let onOpen: (TaskItem) -> Void

    var body: some View {
        StormCard(padding: 6) {
            VStack(spacing: 0) {
                ForEach(tasks) { task in
                    TaskRow(task: task)
                        .padding(.horizontal, 10).padding(.vertical, 8)
                        .contentShape(Rectangle())
                        .hoverHighlight()
                        .onTapGesture(count: 2) { onOpen(task) }
                        .contextMenu {
                            Button("Edit…") { onOpen(task) }
                            Button(task.completed ? "Mark as not done" : "Mark as done") { withAnimation(Motion.standard) { store.toggle(task) } }
                            Divider()
                            Button("Delete", role: .destructive) { withAnimation(Motion.standard) { store.delete(task) } }
                        }
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
        .animation(Motion.standard, value: tasks.map { "\($0.id)\($0.completed)" })
    }
}

/// Rounded "+ Add a task" field that adds on Return.
struct QuickAddField: View {
    @Environment(\.storm) var t
    let placeholder: String
    let onAdd: (String) -> Void
    @State var text = ""
    @FocusState var focused: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "plus").font(.body.weight(.semibold)).foregroundStyle(t.primary)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .focused($focused)
                .onSubmit {
                    let s = text.trimmingCharacters(in: .whitespaces)
                    guard !s.isEmpty else { return }
                    withAnimation(Motion.standard) { onAdd(s) }
                    text = ""
                }
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .background(t.surfaceContainer, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(focused ? t.primary.opacity(0.7) : .clear, lineWidth: 1.5))
        .animation(Motion.quick, value: focused)
    }
}
