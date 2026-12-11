import Foundation
import Combine
import WidgetKit

/// Keeps the desktop widgets current: after any change to tasks, events or weather, writes a fresh
/// WidgetSnapshot and asks WidgetKit to reload.
@MainActor
final class WidgetBridge {
    static let shared = WidgetBridge()
    private var bag = Set<AnyCancellable>()
    private weak var store: AppStore?
    private weak var weather: WeatherStore?
    private var midnight: Timer?
    private var lastPublished: Data?
    private var lastPublishedAt = Date.distantPast

    func attach(store: AppStore, weather: WeatherStore) {
        guard self.store == nil else { return }
        self.store = store
        self.weather = weather
        Publishers.Merge(store.objectWillChange.map { _ in () }, weather.objectWillChange.map { _ in () })
            .debounce(for: .seconds(2), scheduler: RunLoop.main)
            .sink { [weak self] in self?.publish() }
            .store(in: &bag)
        publish()
        // Roll over to the new day even if nothing changes.
        midnight = Timer.scheduledTimer(withTimeInterval: 15 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.publish() }
        }
    }

    func publish() {
        guard let store, let weather else { return }
        let snapshot = Self.snapshot(store: store, weather: weather)
        // Skip the write and widget reload when nothing the widgets show has changed.
        var comparable = snapshot
        comparable.generatedAt = .distantPast
        let key = try? JSONEncoder().encode(comparable)
        if let key, key == lastPublished, Date().timeIntervalSince(lastPublishedAt) < 15 * 60 { return }
        lastPublished = key
        lastPublishedAt = Date()
        do {
            try snapshot.save()
            WidgetCenter.shared.reloadAllTimelines()
        } catch {
            NSLog("Storm: couldn't write the widget snapshot: \(error.localizedDescription)")
        }
    }

    static func snapshot(store: AppStore, weather: WeatherStore, now: Date = Date()) -> WidgetSnapshot {
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        let dayAfterTomorrow = cal.date(byAdding: .day, value: 2, to: today)!
        let color = { (project: String?) in store.project(project)?.color ?? "#6D7BFF" }

        func w(_ h: WeatherHour?) -> WidgetSnapshot.Weather? {
            h.map { .init(symbol: $0.kind.symbol(isDay: $0.isDay), temp: celsius($0.tempC), label: $0.kind.label) }
        }

        let events = Recurrence.expand(store.events, from: today, to: dayAfterTomorrow.addingTimeInterval(-1))
            .filter { $0.event.allDay || $0.end > now }
            .sorted { $0.start < $1.start }
            .prefix(30)
            .map { o in
                WidgetSnapshot.Item(id: o.id, isTask: false, title: o.event.title, start: o.start, end: o.end, allDay: o.event.allDay,
                                    colorHex: color(o.event.project),
                                    weather: o.event.allDay ? nil : w(weather.forEvent(start: o.start, allDay: false)))
            }
        let tomorrow = cal.date(byAdding: .day, value: 1, to: today)!
        let tasks = store.tasks.filter { !$0.completed && ($0.due.map { $0 < tomorrow } ?? false) }
            .sorted { ($0.due ?? .distantPast) < ($1.due ?? .distantPast) }
            .prefix(20)
            .map { t in
                WidgetSnapshot.Item(id: t.id, isTask: true, title: t.title, colorHex: color(t.project), overdue: (t.due ?? now) < today)
            }
        let lessons = Timetable.lessons(store.lessons, on: today).map { l in
            let subject = store.subject(l.subject)
            return WidgetSnapshot.Item(id: "lesson-" + l.id, isTask: false, title: subject.map(\.name).flatMap { $0.isEmpty ? nil : $0 } ?? "Lesson",
                                       start: l.start.on(today), end: l.end.on(today), colorHex: subject?.color ?? "#6D7BFF")
        }
        let doneToday = store.tasks.filter { $0.completed && ($0.due.map { cal.isDate($0, inSameDayAs: today) } ?? false) }.count
        return WidgetSnapshot(generatedAt: now, place: weather.place.name,
                              weather: weather.enabled ? w(weather.forecast?.now(now)) : nil,
                              items: Array(events) + Array(tasks), lessons: lessons, doneToday: doneToday)
    }
}
