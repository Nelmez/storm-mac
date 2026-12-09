import SwiftUI
import AppKit

struct SettingsView: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var updater: Updater
    @State private var githubToken = ""
    @State private var password = ""
    @State private var email = ""
    @State private var testResult: String?
    @State private var busy = false
    @AppStorage(ReminderPrefs.enabledKey) private var remindersOn = true
    @AppStorage(ReminderPrefs.eventMinutesKey) private var eventMinutes = 10
    @AppStorage(ReminderPrefs.dailyMinuteKey) private var dailyMinute = 8 * 60

    var body: some View {
        Form {
            Section("Server") {
                TextField("Address", text: $store.serverURL, prompt: Text("http://127.0.0.1:8090"))
                HStack {
                    Button("Test connection") {
                        testResult = "Checking…"
                        Task {
                            do { try await PocketBaseClient(baseURL: store.serverURLValue).health(); testResult = "Connected" }
                            catch { testResult = error.localizedDescription }
                        }
                    }
                    if let testResult { Text(testResult).font(.caption).foregroundStyle(.secondary) }
                }
            }

            Section("Account") {
                if store.isSignedIn {
                    LabeledContent("Signed in as", value: store.accountEmail)
                    Button("Sign out") { store.signOut() }
                } else {
                    TextField("Email", text: $email)
                    SecureField("Password", text: $password)
                    Button(busy ? "Signing in…" : "Sign in") {
                        busy = true
                        Task {
                            do { try await store.signIn(email: email, password: password); password = "" }
                            catch { testResult = error.localizedDescription }
                            busy = false
                        }
                    }
                    .disabled(busy || email.isEmpty || password.isEmpty)
                }
            }

            Section("Sync") {
                LabeledContent("Status", value: store.syncState.label)
                if let detail = store.syncState.detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                LabeledContent("Changes waiting", value: "\(store.pendingChanges)")
                if let last = store.lastSync {
                    LabeledContent("Last sync", value: last.formatted(date: .abbreviated, time: .shortened))
                }
                HStack {
                    Button("Sync now") { Task { await store.sync.syncNow() } }
                    Button("Download everything again") { store.resyncEverything() }
                        .help("Keeps your unsent changes")
                }
            }

            Section("Reminders") {
                Toggle("Reminders on this Mac", isOn: $remindersOn)
                if remindersOn {
                    Picker("Before events", selection: $eventMinutes) {
                        Text("Off").tag(-1)
                        ForEach([5, 10, 15, 30, 60], id: \.self) { Text("\(ReminderPlanner.describe($0)) before").tag($0) }
                    }
                    Picker("Tasks due today and all-day events", selection: $dailyMinute) {
                        Text("Off").tag(-1)
                        ForEach([7, 8, 9, 12, 18], id: \.self) { h in Text(String(format: "%02d:00", h)).tag(h * 60) }
                    }
                    Text("Events with their own reminder use that instead. Reminders are scheduled on this Mac, so they show even when the server is off. Your phone has its own setting.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Notification settings…") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
                    }
                }
            }
            .onChange(of: remindersOn) { store.rescheduleReminders() }
            .onChange(of: eventMinutes) { store.rescheduleReminders() }
            .onChange(of: dailyMinute) { store.rescheduleReminders() }

            WeatherSettingsSection()

            Section("Updates") {
                LabeledContent("Version", value: "\(Updater.currentVersion) (\(Updater.currentBuild))")
                Toggle("Check for updates automatically", isOn: $updater.autoCheck)
                TextField("Releases from", text: $updater.repo, prompt: Text("owner/name"))
                if updater.hasToken {
                    LabeledContent("GitHub token", value: "Saved")
                    Button("Remove token") { updater.setGithubToken(nil) }
                } else {
                    SecureField("GitHub token (optional)", text: $githubToken, prompt: Text("github_pat_…"))
                    HStack {
                        Button("Save token") { updater.setGithubToken(githubToken); githubToken = "" }
                            .disabled(githubToken.trimmingCharacters(in: .whitespaces).isEmpty)
                        Link("Create one", destination: URL(string: "https://github.com/settings/personal-access-tokens/new")!)
                    }
                    Text("Not needed while the repository is public. If it is ever made private, add a fine-grained token with only “Contents: Read-only”. It is stored on this Mac in Storm's own folder.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                LabeledContent("Status", value: statusText)
                HStack {
                    Button("Check now") { Task { await updater.checkNow(userInitiated: true) } }
                    if case .available(let r) = updater.state {
                        Button("Download \(r.version)") { Task { await updater.download(r) } }
                    }
                    if case .ready = updater.state {
                        Button("Restart to update") { Task { await updater.installAndRestart() } }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .onAppear { email = store.accountEmail }
    }

    private var statusText: String {
        switch updater.state {
        case .idle: return updater.lastChecked.map { "Last checked \($0.formatted(date: .omitted, time: .shortened))" } ?? "Not checked yet"
        case .checking: return "Checking…"
        case .upToDate: return "Up to date"
        case .available(let r): return "\(r.version) available"
        case .downloading(let r, let f): return "Downloading \(r.version) (\(Int(f * 100))%)"
        case .ready(let r): return "\(r.version) ready to install"
        case .installing: return "Installing…"
        case .failed(let m): return m
        }
    }
}

/// Menu bar: today's agenda with the weather, a quick-add field and search. The Mac's counterpart of the
/// Android home screen widgets (agenda + quick add).
struct QuickAddView: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var weather: WeatherStore
    @State private var title = ""
    @State private var dueToday = true
    @FocusState private var focused: Bool
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let cal = Calendar.current
        let now = Date()
        let startOfDay = cal.startOfDay(for: now)
        let endOfDay = cal.date(byAdding: .day, value: 1, to: startOfDay)!
        let events = Recurrence.expand(store.events, from: startOfDay, to: endOfDay.addingTimeInterval(-1))
            .filter { $0.event.allDay || $0.end > now }
            .sorted { ($0.event.allDay ? 0 : 1, $0.start) < ($1.event.allDay ? 0 : 1, $1.start) }
        let tasks = store.tasks.filter { !$0.completed && ($0.due.map { $0 < endOfDay } ?? false) }
            .sorted { ($0.due ?? .distantPast) < ($1.due ?? .distantPast) }

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(now.formatted(.dateTime.weekday(.wide))).font(.caption).foregroundStyle(.secondary).textCase(.uppercase)
                    Text(now.formatted(.dateTime.day().month(.wide))).font(.title3.weight(.semibold))
                }
                Spacer()
                if weather.enabled, let w = weather.forecast?.now() {
                    HStack(spacing: 4) {
                        WeatherSymbol(kind: w.kind, isDay: w.isDay)
                        Text(celsius(w.tempC)).monospacedDigit()
                    }
                    .font(.title3)
                    .help("\(w.kind.label) in \(weather.place.name)")
                }
            }
            TextField("New task", text: $title)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit(add)
            Toggle("Due today", isOn: $dueToday).font(.caption)
            Divider()
            if events.isEmpty && tasks.isEmpty {
                Text("Nothing left today").foregroundStyle(.secondary)
            }
            ForEach(events.prefix(5)) { occ in
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 2).fill(Color(hex: store.project(occ.event.project)?.color ?? "#3b82f6")).frame(width: 3, height: 26)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(occ.event.title).lineLimit(1)
                        Text(occ.event.allDay ? "All day" : (occ.start <= now ? "Now · until \(Fmt.time(occ.end))" : "\(Fmt.time(occ.start)) – \(Fmt.time(occ.end))"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let w = weather.forEvent(start: occ.start, allDay: occ.event.allDay), !occ.event.allDay { WeatherTag(hour: w) }
                }
            }
            ForEach(tasks.prefix(6)) { task in
                Button { store.toggle(task) } label: {
                    HStack {
                        Image(systemName: "circle")
                        Text(task.title).lineLimit(1)
                        Spacer()
                        if let due = task.due, due < startOfDay { Text("Overdue").font(.caption).foregroundStyle(.red) }
                    }
                }
                .buttonStyle(.plain)
            }
            Divider()
            HStack {
                SyncStatusView()
                Spacer()
                Button { openMain(); store.searchOpen = true } label: { Image(systemName: "magnifyingglass") }
                    .help("Search Storm (⌘K)")
                Button("Open Storm") { openMain() }
            }
        }
        .padding(12)
        .frame(width: 320)
        .onAppear { focused = true }
    }

    private func openMain() {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }

    private func add() {
        let due = dueToday ? Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date()) : nil
        store.addTask(title: title, due: due)
        title = ""
    }
}
