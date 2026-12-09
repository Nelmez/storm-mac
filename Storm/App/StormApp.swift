import SwiftUI

@main
struct StormApp: App {
    @StateObject private var store = AppStore()
    @StateObject private var updater = Updater()
    @StateObject private var weather = WeatherStore()
    @StateObject private var nav = Navigator()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup("Storm", id: "main") {
            RootView()
                .environmentObject(store)
                .environmentObject(updater)
                .environmentObject(weather)
                .environmentObject(nav)
                .frame(minWidth: 960, minHeight: 620)
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
                .stormThemed()
                .onAppear {
                    if Demo.isOn {
                        weather.start()
                        if Demo.takeShots { Task { await ScreenshotRunner.run(store: store, nav: nav) } }
                        return
                    }
                    store.reminders.requestPermission()
                    updater.start()
                    weather.start()
                    WidgetBridge.shared.attach(store: store, weather: weather)
                    if store.isSignedIn { store.sync.start() }
                }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, store.isSignedIn { Task { await store.sync.syncNow() } }
            if phase == .active { Task { await weather.refresh() } }
        }
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { Task { await updater.checkNow(userInitiated: true) } }
            }
            CommandGroup(after: .newItem) {
                Button("Sync Now") { Task { await store.sync.syncNow() } }
                    .keyboardShortcut("r", modifiers: [.command])
            }
            CommandGroup(after: .textEditing) {
                Button("Search Storm…") { store.searchOpen = true }
                    .keyboardShortcut("k", modifiers: [.command])
                Button("Find…") { store.searchOpen = true }
                    .keyboardShortcut("f", modifiers: [.command])
            }
        }

        Settings {
            SettingsView().environmentObject(store).environmentObject(updater).environmentObject(weather).stormThemed()
        }

        MenuBarExtra("Storm", systemImage: "cloud.bolt") {
            QuickAddView().environmentObject(store).environmentObject(weather).stormThemed()
        }
        .menuBarExtraStyle(.window)
    }
}
