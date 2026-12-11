import WidgetKit
import SwiftUI

/// Desktop / Notification Centre widgets: today's agenda with the weather, and a quick-add bar.
/// Data comes from WidgetSnapshot, written by the app (see Shared/WidgetSnapshot.swift).
@main
struct StormWidgets: WidgetBundle {
    var body: some Widget {
        AgendaWidget()
        QuickAddWidget()
    }
}

struct AgendaEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot?
}

struct AgendaProvider: TimelineProvider {
    func placeholder(in context: Context) -> AgendaEntry { AgendaEntry(date: Date(), snapshot: .sample) }

    func getSnapshot(in context: Context, completion: @escaping (AgendaEntry) -> Void) {
        completion(AgendaEntry(date: Date(), snapshot: context.isPreview ? (WidgetSnapshot.load() ?? .sample) : WidgetSnapshot.load()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<AgendaEntry>) -> Void) {
        let snap = WidgetSnapshot.load()
        let now = Date()
        // A new entry whenever an event ends, so finished events drop off without waiting for the app.
        var dates = [now]
        for item in (snap?.items ?? []) + (snap?.lessons ?? []) {
            if let end = item.end, end > now, end < now.addingTimeInterval(24 * 3600) { dates.append(end) }
        }
        let midnight = Calendar.current.startOfDay(for: now.addingTimeInterval(24 * 3600))
        dates.append(midnight)
        let entries = Array(Set(dates)).sorted().prefix(20).map { AgendaEntry(date: $0, snapshot: snap) }
        completion(Timeline(entries: entries, policy: .after(min(midnight, now.addingTimeInterval(30 * 60)))))
    }
}

struct AgendaWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "app.storm.agenda", provider: AgendaProvider()) { entry in
            AgendaView(entry: entry)
                .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Storm today")
        .description("Today's events and tasks, with the weather.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct AgendaView: View {
    @Environment(\.widgetFamily) private var family
    let entry: AgendaEntry

    var body: some View {
        let now = entry.date
        let cal = Calendar.current
        let items = (entry.snapshot?.items ?? []).filter { item in
            guard let end = item.end, let start = item.start else { return true }
            return cal.isDate(start, inSameDayAs: now) && (item.allDay || end > now)
        }
        let tomorrow = (entry.snapshot?.items ?? []).first { $0.start.map { cal.isDate($0, inSameDayAs: now.addingTimeInterval(86400)) } ?? false }
        let limit = family == .systemSmall ? 2 : family == .systemMedium ? 3 : 9

        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(now.formatted(.dateTime.weekday(.wide))).font(.caption2.weight(.semibold)).foregroundStyle(.tint).textCase(.uppercase)
                    Text(now.formatted(.dateTime.day().month(family == .systemSmall ? .abbreviated : .wide))).font(.headline)
                }
                Spacer(minLength: 4)
                if let w = entry.snapshot?.weather {
                    HStack(spacing: 3) {
                        Image(systemName: w.symbol).symbolRenderingMode(.multicolor)
                        Text(w.temp).monospacedDigit()
                    }
                    .font(family == .systemSmall ? .callout : .title3)
                }
                if family != .systemSmall {
                    Link(destination: URL(string: "storm://new-task")!) {
                        Image(systemName: "plus.circle.fill").font(.title2)
                    }
                }
            }
            if entry.snapshot == nil {
                Text("Open Storm once to fill this widget.").font(.caption).foregroundStyle(.secondary)
            } else if items.isEmpty, let snap = entry.snapshot {
                Text(snap.emptyHeadline(at: now)).font(.subheadline.weight(.medium))
                if let lesson = snap.lessonsLeft(at: now).first { row(lesson) }
                else if let t = tomorrow { row(t, prefix: "Tomorrow · ") }
            } else {
                ForEach(items.prefix(limit)) { row($0) }
                if items.count > limit {
                    Text("+\(items.count - limit) more").font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .widgetURL(URL(string: "storm://today"))
    }

    @ViewBuilder private func row(_ item: WidgetSnapshot.Item, prefix: String = "") -> some View {
        HStack(spacing: 6) {
            if item.isTask {
                Image(systemName: "circle").foregroundStyle(item.overdue ? Color.red : Color(hex: item.colorHex)).font(.caption)
            } else {
                RoundedRectangle(cornerRadius: 1.5).fill(Color(hex: item.colorHex)).frame(width: 3, height: family == .systemSmall ? 22 : 26)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(item.title).font(.caption.weight(.medium)).lineLimit(1)
                Text(prefix + detail(item)).font(.caption2).foregroundStyle(item.overdue ? Color.red : Color.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if family != .systemSmall, let w = item.weather {
                HStack(spacing: 2) {
                    Image(systemName: w.symbol).symbolRenderingMode(.multicolor)
                    Text(w.temp).monospacedDigit()
                }
                .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private func detail(_ item: WidgetSnapshot.Item) -> String {
        if item.isTask { return item.overdue ? "Overdue" : "Today" }
        if item.allDay { return "All day" }
        guard let s = item.start, let e = item.end else { return "" }
        if s <= entry.date { return "Now · until \(e.formatted(date: .omitted, time: .shortened))" }
        return "\(s.formatted(date: .omitted, time: .shortened)) – \(e.formatted(date: .omitted, time: .shortened))"
    }
}

struct QuickAddWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "app.storm.quickadd", provider: AgendaProvider()) { _ in
            QuickAddView()
                .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Storm quick add")
        .description("Add a task or search Storm in one click.")
        .supportedFamilies([.systemSmall])
    }
}

struct QuickAddView: View {
    var body: some View {
        VStack(spacing: 8) {
            Link(destination: URL(string: "storm://new-task")!) {
                Label("New task", systemImage: "plus")
                    .font(.headline)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.tint.opacity(0.18), in: RoundedRectangle(cornerRadius: 14))
            }
            Link(destination: URL(string: "storm://search")!) {
                Label("Search", systemImage: "magnifyingglass")
                    .font(.subheadline)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 14))
            }
        }
    }
}

extension WidgetSnapshot {
    static var sample: WidgetSnapshot {
        let cal = Calendar.current
        let nine = cal.date(bySettingHour: 9, minute: 0, second: 0, of: Date())!
        return WidgetSnapshot(
            generatedAt: Date(), place: "Warsaw",
            weather: .init(symbol: "cloud.sun.fill", temp: "2°", label: "Partly cloudy"),
            items: [
                .init(id: "1", isTask: false, title: "Physics lab", start: nine, end: nine.addingTimeInterval(5400), colorHex: "#6D7BFF"),
                .init(id: "2", isTask: true, title: "Read chapter 7", colorHex: "#5EE0B0"),
            ])
    }
}

extension Color {
    init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        let v = UInt64(s, radix: 16) ?? 0x6D7BFF
        self.init(red: Double((v >> 16) & 0xff) / 255, green: Double((v >> 8) & 0xff) / 255, blue: Double(v & 0xff) / 255)
    }
}
