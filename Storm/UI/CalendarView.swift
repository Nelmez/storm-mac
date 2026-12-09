import SwiftUI

struct TodayView: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var weather: WeatherStore
    @State private var editingEvent: CalendarEvent?
    @State private var newTitle = ""

    var body: some View {
        let cal = Calendar.current
        let start = cal.startOfDay(for: Date())
        let end = cal.date(byAdding: .day, value: 1, to: start)!
        let todays = Recurrence.expand(store.events, from: start, to: end.addingTimeInterval(-1))
        let due = store.tasks.filter { !$0.completed && ($0.due ?? .distantFuture) < end }
            .sorted { ($0.due ?? .distantPast) < ($1.due ?? .distantPast) }

        let lessons = Timetable.lessons(store.lessons, on: start)
        List {
            if weather.enabled && weather.forecast?.now() != nil {
                Section("Weather") { WeatherCard() }
            }
            if !lessons.isEmpty {
                Section("Lessons") {
                    ForEach(lessons) { LessonRow(lesson: $0, date: start) }
                }
            }
            Section("Schedule") {
                if todays.isEmpty { Text("No events today").foregroundStyle(.secondary) }
                ForEach(todays) { occ in
                    EventRow(occurrence: occ).onTapGesture(count: 2) { editingEvent = occ.event }
                }
            }
            Section("Tasks due") {
                HStack {
                    Image(systemName: "plus.circle").foregroundStyle(.secondary)
                    TextField("Add a task for today", text: $newTitle)
                        .textFieldStyle(.plain)
                        .onSubmit {
                            store.addTask(title: newTitle, due: cal.date(bySettingHour: 12, minute: 0, second: 0, of: Date()))
                            newTitle = ""
                        }
                }
                if due.isEmpty { Text("All clear").foregroundStyle(.secondary) }
                ForEach(due) { TaskRow(task: $0) }
            }
        }
        .navigationTitle(Date().formatted(.dateTime.weekday(.wide).day().month(.wide)))
        .sheet(item: $editingEvent) { EventEditor(event: $0) }
    }
}

struct EventRow: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var weather: WeatherStore
    let occurrence: Occurrence

    var body: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 2)
                .fill(Color(hex: store.project(occurrence.event.project)?.color ?? "#3b82f6"))
                .frame(width: 4, height: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(occurrence.event.title)
                Text(occurrence.event.allDay ? "All day" : "\(Fmt.time(occurrence.start)) – \(Fmt.time(occurrence.end))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if occurrence.event.isRecurring { Image(systemName: "repeat").foregroundStyle(.secondary).font(.caption) }
            if !occurrence.event.reminders.isEmpty { Image(systemName: "bell").foregroundStyle(.secondary).font(.caption) }
            if occurrence.end > Date(), let w = weather.forEvent(start: occurrence.start, allDay: occurrence.event.allDay) {
                WeatherTag(hour: w)
            }
        }
    }
}

struct CalendarView: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var weather: WeatherStore
    @State private var month = Calendar.current.date(from: Calendar.current.dateComponents([.year, .month], from: Date()))!
    @State private var selectedDay = Calendar.current.startOfDay(for: Date())
    @State private var editingEvent: CalendarEvent?

    private let cal = Calendar.current

    private var gridDays: [Date] {
        let firstWeekday = cal.component(.weekday, from: month)
        let lead = (firstWeekday - cal.firstWeekday + 7) % 7
        let gridStart = cal.date(byAdding: .day, value: -lead, to: month)!
        return (0..<42).map { cal.date(byAdding: .day, value: $0, to: gridStart)! }
    }

    var body: some View {
        let days = gridDays
        let occurrences = Recurrence.expand(store.events, from: days.first!, to: cal.date(byAdding: .day, value: 1, to: days.last!)!)
        let byDay = Dictionary(grouping: occurrences) { cal.startOfDay(for: $0.start) }
        let symbols = Array(cal.shortWeekdaySymbols[(cal.firstWeekday - 1)...] + cal.shortWeekdaySymbols[..<(cal.firstWeekday - 1)])

        HSplitView {
            VStack(spacing: 4) {
                HStack {
                    Text(month.formatted(.dateTime.month(.wide).year())).font(.title2.bold())
                    Spacer()
                    Button { shift(-1) } label: { Image(systemName: "chevron.left") }
                    Button("Today") {
                        month = cal.date(from: cal.dateComponents([.year, .month], from: Date()))!
                        selectedDay = cal.startOfDay(for: Date())
                    }
                    Button { shift(1) } label: { Image(systemName: "chevron.right") }
                }
                .padding(.horizontal).padding(.top, 8)

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 2) {
                    ForEach(symbols, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                    ForEach(days, id: \.self) { day in
                        DayCell(day: day,
                                inMonth: cal.isDate(day, equalTo: month, toGranularity: .month),
                                selected: cal.isDate(day, inSameDayAs: selectedDay),
                                items: byDay[day] ?? [])
                            .onTapGesture(count: 2) { newEvent(on: day) }
                            .onTapGesture { selectedDay = day }
                    }
                }
                .padding(.horizontal, 8)
                Spacer(minLength: 0)
            }
            .frame(minWidth: 520)

            VStack(alignment: .leading) {
                HStack {
                    Text(Fmt.day(selectedDay)).font(.headline)
                    if let d = weather.forecast?.day(selectedDay) {
                        HStack(spacing: 3) {
                            WeatherSymbol(kind: d.kind, isDay: true)
                            Text("\(celsius(d.maxC)) / \(celsius(d.minC))").monospacedDigit()
                        }
                        .font(.callout).foregroundStyle(.secondary)
                        .help(d.kind.label)
                    }
                    Spacer()
                    Button { newEvent(on: selectedDay) } label: { Label("New event", systemImage: "plus") }
                }
                .padding([.horizontal, .top])
                List {
                    let items = byDay[selectedDay] ?? []
                    if items.isEmpty { Text("No events").foregroundStyle(.secondary) }
                    ForEach(items) { occ in
                        EventRow(occurrence: occ)
                            .onTapGesture(count: 2) { editingEvent = occ.event }
                            .contextMenu {
                                Button("Edit…") { editingEvent = occ.event }
                                Button(occ.event.isRecurring ? "Delete all repeats" : "Delete", role: .destructive) { store.delete(occ.event) }
                            }
                    }
                }
            }
            .frame(minWidth: 260, idealWidth: 300)
        }
        .navigationTitle("Calendar")
        .sheet(item: $editingEvent) { EventEditor(event: $0) }
    }

    private func shift(_ months: Int) {
        month = cal.date(byAdding: .month, value: months, to: month)!
    }

    private func newEvent(on day: Date) {
        let start = cal.date(bySettingHour: 9, minute: 0, second: 0, of: day)!
        editingEvent = CalendarEvent(title: "", start: start, end: start.addingTimeInterval(3600))
    }
}

private struct DayCell: View {
    @EnvironmentObject var store: AppStore
    let day: Date
    let inMonth: Bool
    let selected: Bool
    let items: [Occurrence]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(Calendar.current.component(.day, from: day))")
                .font(.caption.bold())
                .foregroundStyle(Calendar.current.isDateInToday(day) ? Color.white : (inMonth ? .primary : .secondary))
                .padding(3)
                .background(Calendar.current.isDateInToday(day) ? Circle().fill(Color.accentColor) : nil)
            ForEach(items.prefix(3)) { occ in
                Text(occ.event.title)
                    .font(.caption2)
                    .lineLimit(1)
                    .padding(.horizontal, 3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(hex: store.project(occ.event.project)?.color ?? "#3b82f6").opacity(0.25), in: RoundedRectangle(cornerRadius: 3))
            }
            if items.count > 3 { Text("+\(items.count - 3) more").font(.caption2).foregroundStyle(.secondary) }
            Spacer(minLength: 0)
        }
        .padding(4)
        .frame(maxWidth: .infinity, minHeight: 78, alignment: .topLeading)
        .background(selected ? Color.accentColor.opacity(0.12) : Color.gray.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
    }
}

struct EventEditor: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var event: CalendarEvent
    @State private var rule: RecurrenceRule
    @State private var hasEnd: Bool
    @State private var reminder: Int

    private static let reminderChoices = [-1, 0, 5, 10, 15, 30, 60, 120, 1440]

    init(event: CalendarEvent) {
        _event = State(initialValue: event)
        _rule = State(initialValue: event.recurrence ?? RecurrenceRule())
        _hasEnd = State(initialValue: event.recurrence?.endDate != nil)
        _reminder = State(initialValue: event.reminders.first ?? -1)
    }

    var body: some View {
        Form {
            TextField("Title", text: $event.title)
            Toggle("All day", isOn: $event.allDay)
            DatePicker("Starts", selection: $event.start, displayedComponents: event.allDay ? [.date] : [.date, .hourAndMinute])
            DatePicker("Ends", selection: $event.end, in: event.start..., displayedComponents: event.allDay ? [.date] : [.date, .hourAndMinute])
            Picker("Repeat", selection: $rule.frequency) {
                ForEach(Frequency.allCases) { Text($0.label).tag($0) }
            }
            if rule.frequency != .none {
                Stepper("Every \(rule.interval) \(unit)", value: $rule.interval, in: 1...52)
                Toggle("Ends on a date", isOn: $hasEnd)
                if hasEnd {
                    DatePicker("Repeat until", selection: Binding(get: { rule.endDate ?? event.start }, set: { rule.endDate = $0 }), displayedComponents: [.date])
                }
            }
            Picker("Reminder", selection: $reminder) {
                ForEach(Self.reminderChoices, id: \.self) { m in
                    Text(m < 0 ? "Default" : m == 0 ? "At start" : "\(ReminderScheduler.describe(m)) before").tag(m)
                }
            }
            ProjectPicker(selection: $event.project)
            TextField("Notes", text: $event.details, axis: .vertical).lineLimit(3...8)
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            if store.events.contains(where: { $0.id == event.id }) {
                ToolbarItem(placement: .destructiveAction) {
                    Button("Delete", role: .destructive) { store.delete(event); dismiss() }
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save() }.disabled(event.title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private var unit: String {
        let n = rule.interval
        switch rule.frequency {
        case .daily: return n == 1 ? "day" : "days"
        case .weekly: return n == 1 ? "week" : "weeks"
        case .monthly: return n == 1 ? "month" : "months"
        case .none: return ""
        }
    }

    private func save() {
        if event.allDay {
            let cal = Calendar.current
            event.start = cal.startOfDay(for: event.start)
            event.end = cal.date(byAdding: .second, value: -1, to: cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: event.end))!)!
        }
        if event.end < event.start { event.end = event.start }
        if !hasEnd { rule.endDate = nil }
        event.recurrence = rule.frequency == .none ? nil : rule
        event.reminders = reminder < 0 ? [] : [reminder]
        event.timezone = TimeZone.current.identifier
        store.save(event)
        dismiss()
    }
}
