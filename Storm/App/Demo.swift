import SwiftUI
import AppKit

/// Demo mode, for screenshots on the build server: `Storm -StormDemo` opens a throwaway database
/// filled with sample tasks and events, and never syncs. With `-StormShots` it also walks through
/// the screens and themes, saves a PNG of each, and quits. Normal launches never touch any of this.
enum Demo {
    static let isOn = ProcessInfo.processInfo.arguments.contains("-StormDemo")
    static let takeShots = ProcessInfo.processInfo.arguments.contains("-StormShots")

    static func databaseURL() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("StormDemo-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("storm.sqlite")
    }

    static func seed(_ db: LocalDatabase) {
        let cal = Calendar.current
        let now = Date()
        let today = cal.startOfDay(for: now)
        func day(_ offset: Int, _ hour: Int = 12, _ minute: Int = 0) -> Date {
            cal.date(bySettingHour: hour, minute: minute, second: 0, of: cal.date(byAdding: .day, value: offset, to: today)!)!
        }
        func put<T: SyncModel>(_ item: T) {
            var json = item.fields
            json["id"] = item.id
            try? db.putServerRecord(T.collection, json)
        }

        let school = Project(name: "School", color: "#8B97FF")
        let home = Project(name: "Home", color: "#5EE0B0")
        let gym = Project(name: "Training", color: "#FFB547")
        for x in [school, home, gym] { put(x) }

        let physics = Subject(name: "Physics", color: "#60A5FA")
        let maths = Subject(name: "Maths", color: "#F472B6")
        let english = Subject(name: "English", color: "#A3E635")
        for x in [physics, maths, english] { put(x) }
        let wd = Lesson.isoWeekday(now)
        put(Lesson(subject: maths.id, weekday: wd, start: ClockTime(hour: 8, minute: 0), end: ClockTime(hour: 8, minute: 45)))
        put(Lesson(subject: physics.id, weekday: wd, start: ClockTime(hour: 8, minute: 55), end: ClockTime(hour: 9, minute: 40)))
        put(Lesson(subject: english.id, weekday: wd, start: ClockTime(hour: 9, minute: 50), end: ClockTime(hour: 10, minute: 35)))

        // An event happening now, then two later ones, so "Next up" has something to show.
        let h = cal.component(.hour, from: now)
        var lab = CalendarEvent(title: "Physics lab", start: day(0, h, 0), end: day(0, h, 0).addingTimeInterval(90 * 60))
        lab.project = school.id
        var lunch = CalendarEvent(title: "Lunch with Kuba", start: day(0, min(h + 2, 22)), end: day(0, min(h + 3, 23)))
        lunch.project = home.id
        var training = CalendarEvent(title: "Gym", start: day(0, min(h + 3, 22), 30), end: day(0, min(h + 3, 22), 30).addingTimeInterval(90 * 60))
        training.project = gym.id
        training.recurrence = RecurrenceRule(frequency: .weekly)
        training.reminders = [30]
        var trip = CalendarEvent(title: "Class trip", start: day(4, 0), end: day(4, 23, 59))
        trip.allDay = true
        trip.project = school.id
        let dentist = CalendarEvent(title: "Dentist", start: day(2, 15), end: day(2, 16))
        var concert = CalendarEvent(title: "Concert", start: day(9, 19), end: day(9, 22))
        concert.project = home.id
        for x in [lab, lunch, training, trip, dentist, concert] { put(x) }

        var report = TaskItem(title: "Finish physics lab report", due: day(-1), project: school.id, subject: physics.id)
        report.priority = .high
        var essay = TaskItem(title: "English essay draft", due: day(0), project: school.id, subject: english.id)
        essay.subtasks = [Subtask(title: "Outline", done: true), Subtask(title: "Intro"), Subtask(title: "Body"), Subtask(title: "Conclusion")]
        var groceries = TaskItem(title: "Buy groceries", due: day(0), project: home.id)
        groceries.notes = "Milk, eggs, bread"
        groceries.dueMinute = 17 * 60 + 30
        var laundry = TaskItem(title: "Laundry", due: day(0), project: home.id)
        laundry.completed = true
        var stretch = TaskItem(title: "Stretching routine", due: day(0), project: gym.id)
        stretch.completed = true
        var maths1 = TaskItem(title: "Maths exercises p. 112", due: day(1), project: school.id, subject: maths.id)
        maths1.priority = .high
        var bike = TaskItem(title: "Fix bike brakes", due: day(3))
        bike.priority = .low
        let gift = TaskItem(title: "Birthday gift for Ola")
        for x in [report, essay, groceries, laundry, stretch, maths1, bike, gift] { put(x) }
    }
}

/// Walks the screens and themes and saves window snapshots (build server only).
@MainActor
enum ScreenshotRunner {
    static func run(store: AppStore, nav: Navigator) async {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("StormShots", isDirectory: true)
        try? FileManager.default.removeItem(at: out)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        print("StormShots: \(out.path)")
        fflush(stdout)
        let d = UserDefaults.standard

        try? await Task.sleep(for: .seconds(3))
        guard let window = mainWindow() else { print("StormShots: no window"); NSApp.terminate(nil); return }
        window.setFrame(NSRect(x: 40, y: 40, width: 1280, height: 860), display: true)

        let screens: [(String, SidebarItem)] = [("today", .today), ("tasks", .tasks), ("calendar", .calendar),
                                                ("timetable", .timetable), ("drive", .drive)]
        let looks: [(name: String, palette: StormPalette, mode: AppearanceMode, black: Bool, all: Bool)] = [
            ("indigo-light", .indigo, .light, false, true),
            ("indigo-dark", .indigo, .dark, false, true),
            ("forest-light", .forest, .light, false, false),
            ("sunset-dark", .sunset, .dark, false, false),
            ("rose-light", .rose, .light, false, false),
            ("graphite-black", .graphite, .dark, true, false),
            ("macaccent-light", .system, .light, false, false),
        ]
        for look in looks {
            d.set(look.palette.rawValue, forKey: ThemeKeys.palette)
            d.set(look.mode.rawValue, forKey: ThemeKeys.mode)
            d.set(look.black, forKey: ThemeKeys.pureBlack)
            StormThemed.applyAppearance(look.mode.rawValue)
            for (name, item) in screens where look.all || item == .today {
                nav.section = item
                try? await Task.sleep(for: .seconds(1.2))
                await save(window, to: out.appendingPathComponent("\(look.name)-\(name).png"))
            }
        }

        // The other calendar layouts (Month is the default above).
        d.set(StormPalette.indigo.rawValue, forKey: ThemeKeys.palette)
        d.set(AppearanceMode.dark.rawValue, forKey: ThemeKeys.mode)
        d.set(false, forKey: ThemeKeys.pureBlack)
        StormThemed.applyAppearance(AppearanceMode.dark.rawValue)
        nav.section = .calendar
        for layout in [CalendarLayout.week, .agenda] {
            d.set(layout.rawValue, forKey: "calendar.view")
            try? await Task.sleep(for: .seconds(1.2))
            await save(window, to: out.appendingPathComponent("indigo-dark-calendar-\(layout.rawValue.lowercased()).png"))
        }
        d.set(CalendarLayout.month.rawValue, forKey: "calendar.view")

        // Settings > Appearance, light and dark.
        d.set("appearance", forKey: "settings.tab")
        d.set(StormPalette.indigo.rawValue, forKey: ThemeKeys.palette)
        d.set(false, forKey: ThemeKeys.pureBlack)
        // Same as choosing Storm > Settings… in the menu.
        if let item = NSApp.mainMenu?.items.first?.submenu?.items.first(where: { $0.keyEquivalent == "," }), let action = item.action {
            NSApp.sendAction(action, to: item.target, from: item)
        } else {
            NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        }
        for mode in [AppearanceMode.light, .dark] {
            d.set(mode.rawValue, forKey: ThemeKeys.mode)
            StormThemed.applyAppearance(mode.rawValue)
            try? await Task.sleep(for: .seconds(1.5))
            print("StormShots: windows \(NSApp.windows.map { "\($0.title) \(Int($0.frame.width)) \($0.isVisible)" })")
            if let w = NSApp.windows.first(where: { $0.isVisible && $0 !== window && $0.frame.width > 300 }) {
                await save(w, to: out.appendingPathComponent("settings-appearance-\(mode.rawValue).png"))
            }
        }
        print("StormShots: done")
        NSApp.terminate(nil)
    }

    private static func mainWindow() -> NSWindow? {
        NSApp.windows.filter { $0.isVisible && $0.canBecomeMain }.max { $0.frame.width < $1.frame.width }
    }

    /// Asks the build script to take the picture with `screencapture` (which renders the sidebar and
    /// toolbar glass properly), and falls back to drawing the window ourselves after 8 seconds.
    private static func save(_ window: NSWindow, to url: URL) async {
        print("StormShots: capture \(window.windowNumber) \(url.path)")
        fflush(stdout)
        for _ in 0..<80 {
            if FileManager.default.fileExists(atPath: url.path) { print("StormShots: saved \(url.lastPathComponent)"); return }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard let view = window.contentView?.superview ?? window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        print("StormShots: saved \(url.lastPathComponent) (fallback)")
    }
}
