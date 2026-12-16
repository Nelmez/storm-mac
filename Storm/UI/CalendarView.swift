import SwiftUI

struct CalendarView: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var weather: WeatherStore
    @Environment(\.storm) var t
    @State private var month = Calendar.current.date(from: Calendar.current.dateComponents([.year, .month], from: Date()))!
    @State private var selectedDay = Calendar.current.startOfDay(for: Date())
    @State private var editingEvent: CalendarEvent?
    /// +1 / -1: which way the month grid slides.
    @State private var direction = 1
    /// Week / Month / Agenda, remembered on this Mac (same names as Android's Settings.calendarView).
    @AppStorage("calendar.view") private var layout: CalendarLayout = .month

    private let cal = Calendar.current

    private var gridDays: [Date] {
        let firstWeekday = cal.component(.weekday, from: month)
        let lead = (firstWeekday - cal.firstWeekday + 7) % 7
        let gridStart = cal.date(byAdding: .day, value: -lead, to: month)!
        return (0..<42).map { cal.date(byAdding: .day, value: $0, to: gridStart)! }
    }

    var body: some View {
        Group {
            switch layout {
            case .agenda:
                AgendaListView(onOpen: { editingEvent = $0.event }, onNew: { newEvent(on: $0) })
            case .week, .month:
                HStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 10) {
                        header
                        if layout == .month { monthGrid } else { weekGrid }
                        Spacer(minLength: 0)
                    }
                    .padding(20)
                    .frame(minWidth: 520)
                    .clipped()

                    dayPanel(occurrences(on: selectedDay))
                        .frame(width: 300)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .background(t.surfaceContainer.opacity(0.6))
                }
            }
        }
        .background(t.surface)
        .navigationTitle("Calendar")
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("View", selection: $layout) {
                    ForEach(CalendarLayout.allCases) { Label($0.rawValue, systemImage: $0.symbol).tag($0) }
                }
                .pickerStyle(.segmented)
                .help("Week, month or agenda")
            }
            ToolbarItem {
                Button { newEvent(on: selectedDay) } label: { Label("New event", systemImage: "plus") }
                    .help("New event on \(Fmt.day(selectedDay))")
            }
        }
        .sheet(item: $editingEvent) { EventEditor(event: $0) }
    }

    private var weekStart: Date { cal.dateInterval(of: .weekOfYear, for: selectedDay)?.start ?? selectedDay }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text((layout == .week ? weekStart : month).formatted(.dateTime.month(.wide).year()))
                .font(.system(size: 26, weight: .semibold))
                .contentTransition(.numericText(countsDown: direction < 0))
            if layout == .week {
                Text("Week \(cal.component(.weekOfYear, from: weekStart))")
                    .font(.callout).foregroundStyle(t.onSurfaceVariant)
            }
            Spacer()
            HStack(spacing: 2) {
                RoundIconButton(systemImage: "chevron.left", help: layout == .week ? "Previous week" : "Previous month") { shift(-1) }
                Button("Today") {
                    let target = cal.date(from: cal.dateComponents([.year, .month], from: Date()))!
                    direction = target < month || cal.startOfDay(for: Date()) < selectedDay ? -1 : 1
                    withAnimation(Motion.standard) {
                        month = target
                        selectedDay = cal.startOfDay(for: Date())
                    }
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                RoundIconButton(systemImage: "chevron.right", help: layout == .week ? "Next week" : "Next month") { shift(1) }
            }
        }
    }

    private func occurrences(on day: Date) -> [Occurrence] {
        let start = cal.startOfDay(for: day)
        let end = cal.date(byAdding: .day, value: 1, to: start)!
        return Recurrence.expand(store.events, from: start, to: end.addingTimeInterval(-1)).filter { $0.start < end && ($0.end > start || $0.start >= start) }
    }

    private var monthGrid: some View {
        let days = gridDays
        let occurrences = Recurrence.expand(store.events, from: days.first!, to: cal.date(byAdding: .day, value: 1, to: days.last!)!)
        let byDay = Dictionary(grouping: occurrences) { cal.startOfDay(for: $0.start) }
        let symbols = Array(cal.shortWeekdaySymbols[(cal.firstWeekday - 1)...] + cal.shortWeekdaySymbols[..<(cal.firstWeekday - 1)])
        return VStack(spacing: 10) {
            HStack(spacing: 4) {
                ForEach(symbols, id: \.self) {
                    Text($0.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(t.onSurfaceVariant)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 8)
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 4) {
                ForEach(days, id: \.self) { day in
                    DayCell(day: day,
                            inMonth: cal.isDate(day, equalTo: month, toGranularity: .month),
                            selected: cal.isDate(day, inSameDayAs: selectedDay),
                            items: byDay[day] ?? [])
                        .onTapGesture(count: 2) { newEvent(on: day) }
                        .onTapGesture { withAnimation(Motion.quick) { selectedDay = day } }
                }
            }
            .id(month)
            .transition(.asymmetric(
                insertion: .move(edge: direction > 0 ? .trailing : .leading).combined(with: .opacity),
                removal: .opacity))
        }
    }

    /// Seven columns, one per day, each listing that day's events (the Mac take on Android's week strip).
    private var weekGrid: some View {
        let start = weekStart
        let days = (0..<7).map { cal.date(byAdding: .day, value: $0, to: start)! }
        let end = cal.date(byAdding: .day, value: 7, to: start)!
        let all = Recurrence.expand(store.events, from: start, to: end.addingTimeInterval(-1))
        return HStack(alignment: .top, spacing: 6) {
            ForEach(days, id: \.self) { day in
                let next = cal.date(byAdding: .day, value: 1, to: day)!
                let items = all.filter { $0.start < next && ($0.end > day || $0.start >= day) }
                    .sorted { ($0.event.allDay ? 0 : 1, $0.start) < ($1.event.allDay ? 0 : 1, $1.start) }
                WeekColumn(day: day, selected: cal.isDate(day, inSameDayAs: selectedDay), items: items,
                           onSelect: { withAnimation(Motion.quick) { selectedDay = day } },
                           onNew: { newEvent(on: day) },
                           onOpen: { editingEvent = $0.event })
            }
        }
        .id(start)
        .transition(.asymmetric(
            insertion: .move(edge: direction > 0 ? .trailing : .leading).combined(with: .opacity),
            removal: .opacity))
    }

    private func dayPanel(_ items: [Occurrence]) -> some View {
        let sorted = items.sorted { ($0.event.allDay ? 0 : 1, $0.start) < ($1.event.allDay ? 0 : 1, $1.start) }
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(selectedDay.formatted(.dateTime.weekday(.wide)).uppercased())
                    .font(.caption.weight(.semibold)).tracking(0.6).foregroundStyle(t.primary)
                HStack(alignment: .firstTextBaseline) {
                    Text(selectedDay.formatted(.dateTime.day().month(.wide))).font(.title2.weight(.semibold))
                    Spacer()
                    if let d = weather.forecast?.day(selectedDay) {
                        HStack(spacing: 4) {
                            WeatherSymbol(kind: d.kind, isDay: true)
                            Text("\(celsius(d.maxC)) / \(celsius(d.minC))").monospacedDigit()
                        }
                        .font(.callout).foregroundStyle(t.onSurfaceVariant)
                        .help(d.kind.label)
                    }
                }
            }
            ScrollView {
                VStack(spacing: 8) {
                    if sorted.isEmpty {
                        VStack(spacing: 10) {
                            IconTile(systemImage: "calendar", color: t.primary)
                            Text("No events").font(.headline)
                            Button("New event") { newEvent(on: selectedDay) }
                                .buttonStyle(.borderedProminent)
                                .buttonBorderShape(.capsule)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 40)
                    }
                    ForEach(sorted) { occ in
                        EventCardRow(occurrence: occ, showTime: true) { editingEvent = occ.event }
                            .transition(.opacity.combined(with: .scale(scale: 0.97)))
                    }
                }
                .animation(Motion.standard, value: sorted.map(\.id))
            }
            .scrollContentBackground(.hidden)
        }
        .padding(18)
        .id(selectedDay)
        .transition(.opacity)
    }

    private func shift(_ steps: Int) {
        direction = steps
        withAnimation(Motion.standard) {
            if layout == .week {
                selectedDay = cal.date(byAdding: .day, value: 7 * steps, to: selectedDay)!
                month = cal.date(from: cal.dateComponents([.year, .month], from: selectedDay))!
            } else {
                month = cal.date(byAdding: .month, value: steps, to: month)!
            }
        }
    }

    private func newEvent(on day: Date) {
        let start = cal.date(bySettingHour: 9, minute: 0, second: 0, of: day)!
        editingEvent = CalendarEvent(title: "", start: start, end: start.addingTimeInterval(3600))
    }
}

/// Small round icon button (month arrows).
struct RoundIconButton: View {
    @Environment(\.storm) var t
    let systemImage: String
    let help: String
    let action: () -> Void
    @State var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage).font(.callout.weight(.semibold))
                .frame(width: 28, height: 28)
                .background(hover ? t.surfaceContainerHigh : .clear, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(Motion.quick) { hover = h } }
        .help(help)
    }
}

private struct DayCell: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.storm) var t
    let day: Date
    let inMonth: Bool
    let selected: Bool
    let items: [Occurrence]
    @State var hover = false

    var body: some View {
        let today = Calendar.current.isDateInToday(day)
        VStack(alignment: .leading, spacing: 3) {
            Text("\(Calendar.current.component(.day, from: day))")
                .font(.callout.weight(today ? .bold : .medium)).monospacedDigit()
                .foregroundStyle(today ? t.onPrimary : (inMonth ? Color.primary : t.onSurfaceVariant.opacity(0.6)))
                .frame(width: 24, height: 24)
                .background(today ? Circle().fill(t.primary) : nil)
            ForEach(items.prefix(3)) { occ in
                let c = store.projectColor(occ.event.project, fallback: t.primary)
                HStack(spacing: 4) {
                    if !occ.event.allDay { Circle().fill(c).frame(width: 5, height: 5) }
                    Text(occ.event.title).lineLimit(1)
                }
                .font(.caption2.weight(.medium))
                .padding(.horizontal, 5).padding(.vertical, 1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(occ.event.allDay ? c.opacity(0.22) : .clear, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            }
            if items.count > 3 { Text("+\(items.count - 3) more").font(.caption2).foregroundStyle(t.onSurfaceVariant).padding(.leading, 5) }
            Spacer(minLength: 0)
        }
        .padding(5)
        .frame(maxWidth: .infinity, minHeight: 84, alignment: .topLeading)
        .background(selected ? t.primaryContainer : (hover ? t.surfaceContainerHigh : (inMonth ? t.surfaceContainer : .clear)),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .animation(Motion.quick, value: selected)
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
