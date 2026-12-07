import SwiftUI

@main
struct StormApp: App {
    @StateObject private var store = AppStore()
    @StateObject private var updater = Updater()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup("Storm", id: "main") {
            RootView()
                .environmentObject(store)
                .environmentObject(updater)
                .frame(minWidth: 960, minHeight: 620)
                .onAppear {
                    store.reminders.requestPermission()
                    updater.start()
                    if store.isSignedIn { store.sync.start() }
                }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, store.isSignedIn { Task { await store.sync.syncNow() } }
        }
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { Task { await updater.checkNow(userInitiated: true) } }
            }
            CommandGroup(after: .newItem) {
                Button("Sync Now") { Task { await store.sync.syncNow() } }
                    .keyboardShortcut("r", modifiers: [.command])
            }
        }

        Settings {
            SettingsView().environmentObject(store).environmentObject(updater)
        }

        MenuBarExtra("Storm", systemImage: "cloud.bolt") {
            QuickAddView().environmentObject(store)
        }
        .menuBarExtraStyle(.window)
    }
}
