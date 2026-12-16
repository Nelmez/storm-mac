import SwiftUI

/// How the Calendar lays out events. Raw values match Android's CalendarView names.
enum CalendarLayout: String, CaseIterable, Identifiable {
    case week = "Week", month = "Month", agenda = "Agenda"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .week: return "calendar.day.timeline.left"
        case .month: return "calendar"
        case .agenda: return "list.bullet"
        }
    }
}

/// One day of the week view: header with weekday and number, then that day's events as small cards.
struct WeekColumn: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.storm) var t
    let day: Date
    let selected: Bool
    let items: [Occurrence]
    let onSelect: () -> Void
    let onNew: () -> Void
    let onOpen: (Occurrence) -> Void
    @State var hover = false

    var body: some View {
        let cal = Calendar.current
        let today = cal.isDateInToday(day)
        let sunday = cal.component(.weekday, from: day) == 1
        VStack(alignment: .leading, spacing: 6) {
            VStack(spacing: 4) {
                Text(day.formatted(.dateTime.weekday(.abbreviated)).uppercased())
                    .font(.caption2.weight(.semibold)).foregroundStyle(sunday ? Color.red.opacity(0.85) : t.onSurfaceVariant)
                Text("\(cal.component(.day, from: day))")
                    .font(.title3.weight(today ? .bold : .medium)).monospacedDigit()
                    .foregroundStyle(today ? t.onPrimary : .primary)
                    .frame(width: 32, height: 32)
                    .background(today ? RoundedRectangle(cornerRadius: 8, style: .continuous).fill(t.primary) : nil)
            }
            .frame(maxWidth: .infinity)
            .padding(.bottom, 4)

            ForEach(items) { occ in
                let c = store.projectColor(occ.event.project, fallback: t.primary)
                let past = occ.end <= Date()
                Button { onOpen(occ) } label: {
                    HStack(alignment: .top, spacing: 6) {
                        RoundedRectangle(cornerRadius: 1.5).fill(c.opacity(past ? 0.45 : 1)).frame(width: 3)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(occ.event.title).font(.caption.weight(.semibold)).lineLimit(2)
                                .foregroundStyle(past ? t.onSurfaceVariant : .primary)
                            Text(occ.event.allDay ? "All day" : Fmt.time(occ.start))
                                .font(.caption2).foregroundStyle(t.onSurfaceVariant).monospacedDigit()
                        }
                        Spacer(minLength: 0)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(c.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle())
                .contextMenu { EventMenu(event: occ.event, onEdit: { onOpen(occ) }) }
            }
            Spacer(minLength: 0)
        }
        .padding(6)
        .frame(maxWidth: .infinity, minHeight: 420, maxHeight: .infinity, alignment: .top)
        .background(selected ? t.primaryContainer.opacity(0.55) : (hover ? t.surfaceContainerHigh : t.surfaceContainer),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture(count: 2, perform: onNew)
        .onTapGesture(perform: onSelect)
        .onHover { hover = $0 }
        .animation(Motion.quick, value: selected)
    }
}

/// Agenda: every day that has events, under a date heading, newest further down. Loads more as you scroll.
struct AgendaListView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.storm) var t
    let onOpen: (Occurrence) -> Void
    let onNew: (Date) -> Void
    @State private var back = 30
    @State private var ahead = 120
    @State private var jumpToToday = 0
    private let cal = Calendar.current

    private struct DayEntry: Identifiable {
        let day: Date
        let items: [Occurrence]
        var id: Date { day }
    }

    /// Puts each occurrence on every day it touches; keeps days with events, plus today.
    private func entries(today: Date, from: Date, to: Date) -> [DayEntry] {
        var byDay: [Date: [Occurrence]] = [:]
        for occ in Recurrence.expand(store.events, from: from, to: to.addingTimeInterval(-1)) {
            var d = max(cal.startOfDay(for: occ.start), from)
            // An event ending exactly at midnight does not spill onto the next day.
            let last = cal.startOfDay(for: max(occ.start, occ.end.addingTimeInterval(-1)))
            while d <= last && d < to {
                byDay[d, default: []].append(occ)
                d = cal.date(byAdding: .day, value: 1, to: d)!
            }
        }
        if byDay[today] == nil { byDay[today] = [] }
        return byDay.keys.sorted().map { day in
            DayEntry(day: day, items: byDay[day]!.sorted { ($0.event.allDay ? 0 : 1, $0.start) < ($1.event.allDay ? 0 : 1, $1.start) })
        }
    }

    var body: some View {
        let today = cal.startOfDay(for: Date())
        let from = cal.date(byAdding: .day, value: -back, to: today)!
        let to = cal.date(byAdding: .day, value: ahead, to: today)!
        let days = entries(today: today, from: from, to: to)

        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Agenda").font(.system(size: 26, weight: .semibold))
                    Spacer()
                    Button("Today") { withAnimation(Motion.standard) { proxy.scrollTo(today, anchor: .top) } }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                }
                .padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 10)
                Divider()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if back < 3650 {
                            Button("Show earlier") { back += 90 }
                                .buttonStyle(.borderless)
                                .padding(.vertical, 12)
                                .frame(maxWidth: .infinity)
                        }
                        ForEach(days) { entry in
                            AgendaDaySection(day: entry.day, items: entry.items, isToday: entry.day == today,
                                             onOpen: onOpen, onNew: { onNew(entry.day) })
                                .id(entry.day)
                        }
                        // Reaching the bottom loads the next four months.
                        Color.clear.frame(height: 1)
                            .onAppear { if ahead < 3650 { ahead += 120 } }
                    }
                    .frame(maxWidth: 760)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 24)
                }
                .scrollContentBackground(.hidden)
                .onAppear { proxy.scrollTo(today, anchor: .top) }
            }
        }
    }
}

private struct AgendaDaySection: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.storm) var t
    let day: Date
    let items: [Occurrence]
    let isToday: Bool
    let onOpen: (Occurrence) -> Void
    let onNew: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                if isToday {
                    Text("Today").font(.callout.weight(.semibold)).foregroundStyle(t.onPrimary)
                        .padding(.horizontal, 10).padding(.vertical, 3)
                        .background(t.primary, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                Text(day.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))
                    .font(.callout.weight(.semibold)).foregroundStyle(isToday ? .primary : t.onSurfaceVariant)
                Spacer()
            }
            .padding(.horizontal, 24).padding(.top, 18).padding(.bottom, 6)
            .contentShape(Rectangle())
            .onTapGesture(count: 2, perform: onNew)

            if items.isEmpty {
                Text("Nothing planned").font(.callout).foregroundStyle(t.onSurfaceVariant)
                    .padding(.horizontal, 24).padding(.vertical, 10)
            }
            ForEach(items) { occ in AgendaRow(occurrence: occ, day: day) { onOpen(occ) } }
            Divider().padding(.horizontal, 24).padding(.top, 8)
        }
    }
}

/// Start time, colour bar, title and "start – end", like a phone agenda.
private struct AgendaRow: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.storm) var t
    let occurrence: Occurrence
    let day: Date
    let onOpen: () -> Void
    @State var hover = false

    var body: some View {
        let cal = Calendar.current
        let e = occurrence.event
        let past = occurrence.end <= Date()
        let startsToday = cal.isDate(occurrence.start, inSameDayAs: day)
        let endsToday = cal.isDate(occurrence.end, inSameDayAs: day)
        let left = e.allDay ? "All day" : (startsToday ? Fmt.time(occurrence.start) : "…")
        let range: String = {
            if e.allDay { return "All day" }
            if startsToday && endsToday { return "\(Fmt.time(occurrence.start)) – \(Fmt.time(occurrence.end))" }
            if startsToday { return "\(Fmt.time(occurrence.start)) – \(Fmt.day(occurrence.end)) \(Fmt.time(occurrence.end))" }
            return "Until \(endsToday ? Fmt.time(occurrence.end) : Fmt.day(occurrence.end))"
        }()
        Button(action: onOpen) {
            HStack(alignment: .top, spacing: 14) {
                Text(left).font(.callout.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(past ? t.onSurfaceVariant : .primary)
                    .frame(width: 64, alignment: .leading)
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(store.projectColor(e.project, fallback: t.primary).opacity(past ? 0.45 : 1))
                    .frame(width: 4)
                    .padding(.vertical, 2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(e.title).font(.title3.weight(.medium)).foregroundStyle(past ? t.onSurfaceVariant : .primary).lineLimit(2)
                    HStack(spacing: 5) {
                        Text(range)
                        if let p = store.project(e.project) { Text("·"); Text(p.name) }
                        if e.isRecurring { Image(systemName: "repeat") }
                    }
                    .font(.callout).foregroundStyle(t.onSurfaceVariant).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(hover ? t.surfaceContainer : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(.horizontal, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(Motion.quick) { hover = h } }
        .contextMenu { EventMenu(event: e, onEdit: onOpen) }
    }
}
