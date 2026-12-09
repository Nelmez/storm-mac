import SwiftUI

enum SidebarItem: Hashable {
    case today, tasks, calendar, timetable, drive, photos
    case project(String)
}

struct RootView: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var updater: Updater
    @State private var selection: SidebarItem? = .today
    @State private var editingProject: Project?

    var body: some View {
        if !store.hasAccount {
            LoginView()
        } else {
            NavigationSplitView {
                List(selection: $selection) {
                    Section {
                        Label("Today", systemImage: "sun.max").tag(SidebarItem.today)
                        Label("Tasks", systemImage: "checklist").tag(SidebarItem.tasks)
                        Label("Calendar", systemImage: "calendar").tag(SidebarItem.calendar)
                        Label("Timetable", systemImage: "graduationcap").tag(SidebarItem.timetable)
                        Label("Drive", systemImage: "externaldrive").tag(SidebarItem.drive)
                        Label("Photos", systemImage: "photo.on.rectangle").tag(SidebarItem.photos)
                    }
                    Section("Projects") {
                        ForEach(store.projects) { p in
                            Label { Text(p.name) } icon: { Image(systemName: "circle.fill").foregroundStyle(Color(hex: p.color)) }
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
                case "calendar": selection = .calendar
                default: selection = .today
                }
            }
            .overlay(alignment: .bottom) { banner }
            .alert("Updates", isPresented: Binding(get: { updater.notice != nil }, set: { if !$0 { updater.notice = nil } })) {
                Button("OK") { updater.notice = nil }
            } message: {
                Text(updater.notice ?? "")
            }
        }
    }

    @ViewBuilder private var detail: some View {
        switch selection ?? .today {
        case .today: TodayView()
        case .tasks: TasksView(projectID: nil)
        case .calendar: CalendarView()
        case .timetable: TimetableView()
        case .drive: DriveView()
        case .photos: PhotosView()
        case .project(let id): TasksView(projectID: id)
        }
    }

    @ViewBuilder private var banner: some View {
        if case .needsSignIn(let msg) = store.syncState {
            HStack {
                Text(msg)
                Spacer()
                SettingsLink { Text("Sign in…") }
            }
            .padding(10)
            .background(.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
            .padding()
        } else if let err = store.lastError {
            HStack {
                Image(systemName: "exclamationmark.triangle")
                Text(err).lineLimit(2)
                Spacer()
                Button("Dismiss") { store.lastError = nil }
            }
            .padding(10)
            .background(.yellow.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
            .padding()
        }
    }
}

struct LoginView: View {
    @EnvironmentObject var store: AppStore
    @State private var email = ""
    @State private var password = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "cloud.bolt.fill").font(.system(size: 48)).foregroundStyle(.blue)
            Text("Storm").font(.largeTitle.bold())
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
                if busy { ProgressView().controlSize(.small) } else { Text("Sign in").frame(width: 120) }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(busy || email.isEmpty || password.isEmpty)
            Text("On this Mac the server is usually http://127.0.0.1:8090.\nFrom elsewhere, use your Mac's Tailscale address.")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
