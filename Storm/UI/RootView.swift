import SwiftUI
import AppKit

enum SidebarItem: Hashable {
    case today, tasks, calendar, timetable, drive, photos
    case project(String)
}

/// Which sidebar page is showing. Kept apart from AppStore so that clicking in the sidebar only
/// redraws the sidebar and the page, not every row that watches the data.
@MainActor
final class Navigator: ObservableObject {
    @Published var section: SidebarItem? = .today
}

struct RootView: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var updater: Updater
    @EnvironmentObject var nav: Navigator
    @State private var editingProject: Project?
    @Environment(\.storm) var t

    var body: some View {
        if !store.hasAccount {
            LoginView()
        } else {
            let badges = counts
            NavigationSplitView {
                List(selection: $nav.section) {
                    Section {
                        // .badge must come before .tag: a tag that isn't outermost is lost and the row can't be selected.
                        Label("Today", systemImage: "sun.max").badge(badges.today).tag(SidebarItem.today)
                        Label("Tasks", systemImage: "checklist").badge(badges.open).tag(SidebarItem.tasks)
                        Label("Calendar", systemImage: "calendar").tag(SidebarItem.calendar)
                        Label("Timetable", systemImage: "graduationcap").tag(SidebarItem.timetable)
                        Label("Drive", systemImage: "externaldrive").tag(SidebarItem.drive)
                        Label("Photos", systemImage: "photo.on.rectangle").tag(SidebarItem.photos)
                    }
                    Section("Projects") {
                        ForEach(store.projects) { p in
                            Label { Text(p.name) } icon: { Image(systemName: "circle.fill").foregroundStyle(Color(hex: p.color)) }
                                .badge(badges.byProject[p.id] ?? 0)
                                .tag(SidebarItem.project(p.id))
                                .contextMenu {
                                    Button("Edit…") { editingProject = p }
                                    Button("Delete", role: .destructive) { store.delete(p) }
                                }
                        }
                        Button { editingProject = Project(name: "") } label: {
                            Label("New project", systemImage: "plus")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                    }
                }
                .navigationSplitViewColumnWidth(min: 190, ideal: 220)
                .safeAreaInset(edge: .bottom) {
                    VStack(alignment: .leading, spacing: 8) {
                        UpdateBanner()
                        SyncStatusView()
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } detail: {
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(t.surface)
                    .toolbar {
                        ToolbarItem {
                            Button { store.searchOpen = true } label: { Label("Search", systemImage: "magnifyingglass") }
                                .help("Search tasks, events and files (⌘K)")
                        }
                        ToolbarItem {
                            Button { Task { await store.sync.syncNow() } } label: { Label("Sync", systemImage: "arrow.triangle.2.circlepath") }
                                .help("Sync now (⌘R)")
                        }
                    }
            }
            .sheet(item: $editingProject) { p in ProjectEditor(project: p) }
            .sheet(isPresented: $store.searchOpen) { SearchPalette() }
            .sheet(item: $store.newTask) { TaskEditor(task: $0) }
            .onOpenURL { url in
                // storm:// links from the desktop widgets.
                switch url.host {
                case "new-task":
                    store.newTask = TaskItem(title: "", due: Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date()))
                case "search": store.searchOpen = true
                case "calendar": nav.section = .calendar
                default: nav.section = .today
                }
            }
            .overlay(alignment: .bottom) { banner.animation(Motion.standard, value: store.lastError) }
            .alert("Updates", isPresented: Binding(get: { updater.notice != nil }, set: { if !$0 { updater.notice = nil } })) {
                Button("OK") { updater.notice = nil }
            } message: {
                Text(updater.notice ?? "")
            }
        }
    }

    @ViewBuilder private var detail: some View {
        switch nav.section ?? .today {
        case .today: TodayView()
        case .tasks: TasksView(projectID: nil)
        case .calendar: CalendarView()
        case .timetable: TimetableView()
        case .drive: DriveView()
        case .photos: PhotosView()
        case .project(let id): TasksView(projectID: id)
        }
    }

    /// Sidebar badges, worked out in one pass over the tasks.
    private var counts: (today: Int, open: Int, byProject: [String: Int]) {
        let end = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: Date()))!
        var today = 0, open = 0
        var byProject: [String: Int] = [:]
        for t in store.tasks where !t.completed {
            open += 1
            if (t.due ?? .distantFuture) < end { today += 1 }
            if let p = t.project { byProject[p, default: 0] += 1 }
        }
        return (today, open, byProject)
    }

    @ViewBuilder private var banner: some View {
        if case .needsSignIn(let msg) = store.syncState {
            HStack {
                Text(msg)
                Spacer()
                SettingsLink { Text("Sign in…") }
            }
            .padding(10)
            .padding(.horizontal, 4)
            .padding(10)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(t.amber.opacity(0.5)))
            .padding()
            .transition(.move(edge: .bottom).combined(with: .opacity))
        } else if let err = store.lastError {
            HStack {
                Image(systemName: "exclamationmark.triangle")
                Text(err).lineLimit(2)
                Spacer()
                Button("Dismiss") { store.lastError = nil }
            }
            .padding(10)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(t.amber.opacity(0.5)))
            .padding()
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

struct LoginView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.storm) var t
    @State private var email = ""
    @State private var password = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 88, height: 88)
            Text("Storm").font(.system(size: 30, weight: .semibold))
            Text("Sign in to your own PocketBase server.").foregroundStyle(.secondary)
            Form {
                TextField("Server", text: $store.serverURL, prompt: Text("http://127.0.0.1:8090"))
                TextField("Email", text: $email).textContentType(.username)
                SecureField("Password", text: $password).textContentType(.password)
            }
            .formStyle(.grouped)
            .frame(width: 380)
            if let error { Text(error).foregroundStyle(.red).font(.callout).frame(width: 380) }
            Button {
                busy = true; error = nil
                Task {
                    do { try await store.signIn(email: email, password: password) } catch { self.error = error.localizedDescription }
                    busy = false
                }
            } label: {
                if busy { ProgressView().controlSize(.small).frame(width: 120) } else { Text("Sign in").frame(width: 120) }
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .disabled(busy || email.isEmpty || password.isEmpty)
            Text("On this Mac the server is usually http://127.0.0.1:8090.\nFrom elsewhere, use your Mac's Tailscale address.")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(t.surface)
    }
}

struct ProjectEditor: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var project: Project
    @State private var color: Color = .blue

    init(project: Project) { _project = State(initialValue: project) }

    var body: some View {
        Form {
            TextField("Name", text: $project.name)
            ColorPicker("Colour", selection: $color, supportsOpacity: false)
        }
        .formStyle(.grouped)
        .frame(width: 340)
        .onAppear { color = Color(hex: project.color) }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    project.color = color.hex
                    project.name = project.name.trimmingCharacters(in: .whitespaces)
                    store.save(project)
                    dismiss()
                }
                .disabled(project.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }
}
