import Foundation
import SwiftUI
import AppKit

/// Single source of truth for the UI. Reads come from the local database only, so
/// the app works the same with or without a connection.
@MainActor
final class AppStore: ObservableObject {
    @Published private(set) var projects: [Project] = []
    @Published private(set) var folders: [Folder] = []
    @Published private(set) var tasks: [TaskItem] = []
    @Published private(set) var events: [CalendarEvent] = []
    @Published private(set) var files: [FileItem] = []
    @Published private(set) var subjects: [Subject] = []
    @Published private(set) var lessons: [Lesson] = []
    @Published private(set) var pendingUploadIDs: Set<String> = []
    @Published private(set) var pendingChanges = 0

    @Published var syncState: SyncState = .idle
    @Published var lastSync: Date?
    @Published var lastError: String?
    @Published var downloading: Set<String> = []
    /// The ⌘K search palette (opened from the menu, toolbar or menu bar).
    @Published var searchOpen = false
    /// A new task being written (opened by the desktop widget's "New task").
    @Published var newTask: TaskItem?

    @Published var serverURL: String = UserDefaults.standard.string(forKey: "serverURL") ?? "http://127.0.0.1:8090" {
        didSet { UserDefaults.standard.set(serverURL, forKey: "serverURL") }
    }
    @Published var accountEmail: String = UserDefaults.standard.string(forKey: "accountEmail") ?? "" {
        didSet { UserDefaults.standard.set(accountEmail, forKey: "accountEmail") }
    }

    let db: LocalDatabase
    private(set) lazy var sync = SyncEngine(store: self)
    let reminders = ReminderScheduler()
    /// Keep-on-this-Mac pins, folder backup and photo thumbnails.
    private(set) lazy var extras = DriveExtras(store: self)

    var isSignedIn: Bool { TokenStore.token != nil }
    var hasAccount: Bool { !accountEmail.isEmpty }

    var serverURLValue: URL {
        var s = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !s.lowercased().hasPrefix("http") { s = "http://" + s }
        while s.hasSuffix("/") { s.removeLast() }
        return URL(string: s) ?? URL(string: "http://127.0.0.1:8090")!
    }

    init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Storm", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        do {
            db = try LocalDatabase(url: Demo.isOn ? Demo.databaseURL() : dir.appendingPathComponent("storm.sqlite"))
            if Demo.isOn { Demo.seed(db); accountEmail = "demo@example.com" }
        } catch {
            fatalError("Storm could not open its local database: \(error)")
        }
        reminders.onTaskDone = { [weak self] id in
            Task { @MainActor in
                guard let self, let task = self.tasks.first(where: { $0.id == id }), !task.completed else { return }
                self.toggle(task)
            }
        }
        reload()
    }

    /// After a change in Settings > Reminders.
    func rescheduleReminders() {
        reminders.reschedule(events: events, tasks: tasks)
    }

    /// Re-reads everything from the local database. Only values that really changed are published, so
    /// a sync that brings nothing new doesn't redraw every screen (that made the app feel slow).
    func reload() {
        let newProjects = db.load(Project.self).filter { $0.deleted == nil }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let newFolders = db.load(Folder.self).filter { $0.deleted == nil }
        let newTasks = db.load(TaskItem.self).filter { $0.deleted == nil }
        let newEvents = db.load(CalendarEvent.self).filter { $0.deleted == nil }
        let newFiles = db.load(FileItem.self).filter { $0.deleted == nil }
        let newSubjects = db.load(Subject.self).filter { $0.deleted == nil }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let newLessons = db.load(Lesson.self).filter { $0.deleted == nil && $0.isValid }
        let newPendingUploads = db.pendingFileIDs()
        let newPending = db.pendingCount

        let remindersChanged = newTasks != tasks || newEvents != events || !remindersPlanned
        let filesChanged = newFiles != files || !remindersPlanned
        if newProjects != projects {
            projects = newProjects
            projectByID = Dictionary(newProjects.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        }
        if newFolders != folders { folders = newFolders }
        if newTasks != tasks { tasks = newTasks }
        if newEvents != events { events = newEvents }
        if newFiles != files { files = newFiles }
        if newSubjects != subjects {
            subjects = newSubjects
            subjectByID = Dictionary(newSubjects.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        }
        if newLessons != lessons { lessons = newLessons }
        if newPendingUploads != pendingUploadIDs { pendingUploadIDs = newPendingUploads }
        if newPending != pendingChanges { pendingChanges = newPending }
        if remindersChanged { reminders.reschedule(events: events, tasks: tasks) }
        if filesChanged { extras.filesChanged() }
        remindersPlanned = true
    }

    private var remindersPlanned = false
    private(set) var projectByID: [String: Project] = [:]
    private(set) var subjectByID: [String: Subject] = [:]

    /// Sets the sync state only when it differs, so the screens aren't redrawn for nothing.
    func setSync(_ state: SyncState) {
        if syncState != state { syncState = state }
    }

    // MARK: Account

    func signIn(email: String, password: String) async throws {
        let client = PocketBaseClient(baseURL: serverURLValue)
        let result = try await client.authWithPassword(email: email, password: password)
        if hasAccount && accountEmail.lowercased() != email.lowercased() {
            // Different person on this Mac: start from a clean slate for cursors.
            db.resetCursors()
        }
        TokenStore.set(result.token)
        db.setMeta("auth.refreshedAt", String(Date().timeIntervalSince1970))
        accountEmail = email
        objectWillChange.send()
        sync.start()
    }

    func signOut() {
        TokenStore.set(nil)
        sync.stop()
        setSync(.needsSignIn("Signed out. Your data stays on this Mac."))
        objectWillChange.send()
    }

    /// Re-download everything from the server on the next sync (local edits are kept).
    func resyncEverything() {
        db.resetCursors()
        Task { await sync.syncNow() }
    }

    // MARK: Generic save/delete

    func save<T: SyncModel>(_ item: T) {
        do {
            try db.saveLocal(T.collection, id: item.id, fields: item.fields)
        } catch {
            lastError = error.localizedDescription
        }
        reload()
        sync.syncSoon()
    }

    func delete<T: SyncModel>(_ item: T) {
        if !db.isServerKnown(T.collection, item.id) {
            // Never reached the server: just forget it.
            let staged = (try? db.purgeUnsent(T.collection, item.id)) ?? []
            for path in staged { try? FileManager.default.removeItem(atPath: path) }
            reload()
            return
        }
        var copy = item
        copy.deleted = Date()
        do {
            try db.saveLocal(T.collection, id: item.id, fields: ["deleted": PBDate.format(copy.deleted)])
        } catch {
            lastError = error.localizedDescription
        }
        reload()
        sync.syncSoon()
    }

    // MARK: Tasks

    func addTask(title: String, due: Date? = nil, project: String? = nil) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        save(TaskItem(title: trimmed, due: due, project: project))
    }

    func toggle(_ task: TaskItem) {
        var t = task
        t.completed.toggle()
        saveTask(t)
    }

    /// Saves a task; when this ticks off a repeating task, the done one loses its rule and the next one is
    /// created (see TaskRepeat). Every tick (list, editor, notification) comes through here.
    func saveTask(_ task: TaskItem) {
        let wasDone = tasks.first(where: { $0.id == task.id })?.completed ?? false
        guard task.completed, !wasDone, task.repeats else { save(task); return }
        let next = TaskRepeat.nextTask(after: task)
        var done = task
        done.recurrence = nil
        save(done)
        if let next { save(next) }
    }

    // MARK: Timetable

    func subject(_ id: String?) -> Subject? {
        guard let id else { return nil }
        return subjectByID[id]
    }

    /// Deleting a subject deletes its lessons; its homework stays as ordinary tasks.
    func deleteSubject(_ s: Subject) {
        for l in lessons where l.subject == s.id { delete(l) }
        delete(s)
    }

    /// Open homework for a subject, due on [day].
    func homeworkDue(subject: String, on day: Date) -> [TaskItem] {
        tasks.filter { $0.subject == subject && !$0.completed && ($0.due.map { Calendar.current.isDate($0, inSameDayAs: day) } ?? false) }
    }

    /// Adds a homework task due at the subject's next lesson (noon, like every due date).
    func addHomework(title: String, subject: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let day = Timetable.nextLessonDay(lessons, subject: subject, after: Date())
        let due = day.flatMap { Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: $0) }
        save(TaskItem(title: trimmed, due: due, subject: subject))
    }

    /// A project's colour, or `fallback` for no project.
    func projectColor(_ id: String?, fallback: Color) -> Color {
        project(id).map { Color(hex: $0.color) } ?? fallback
    }

    func project(_ id: String?) -> Project? {
        guard let id else { return nil }
        return projectByID[id]
    }

    // MARK: Drive

    /// All folder paths: real folder records plus any path a file sits in.
    var allFolderPaths: Set<String> {
        var set: Set<String> = ["/"]
        for f in folders { set.formUnion(Self.ancestors(of: f.path)) }
        for f in files { set.formUnion(Self.ancestors(of: f.folderPath)) }
        return set
    }

    static func ancestors(of path: String) -> [String] {
        let parts = path.split(separator: "/").map(String.init)
        var out = ["/"]
        var current = ""
        for p in parts { current += "/" + p; out.append(current) }
        return out
    }

    func subfolders(of path: String) -> [String] {
        let prefix = path == "/" ? "/" : path + "/"
        return allFolderPaths
            .filter { $0 != path && $0.hasPrefix(prefix) && !$0.dropFirst(prefix.count).contains("/") }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func files(in path: String) -> [FileItem] {
        files.filter { $0.folderPath == path }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func createFolder(named name: String, in parent: String) {
        let clean = name.replacingOccurrences(of: "/", with: "-").trimmingCharacters(in: .whitespaces)
        guard !clean.isEmpty else { return }
        let path = parent == "/" ? "/" + clean : parent + "/" + clean
        guard !allFolderPaths.contains(path) else { return }
        save(Folder(path: path))
    }

    /// Copies the file into Storm's own storage, then queues the upload.
    func importFile(from source: URL, into folderPath: String) {
        let item = FileItem(name: source.lastPathComponent, folderPath: folderPath)
        let staging = FileCache.pendingUploads.appendingPathComponent(item.id, isDirectory: true)
        let dest = staging.appendingPathComponent(source.lastPathComponent)
        do {
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            try FileManager.default.copyItem(at: source, to: dest)
            try db.saveLocal(FileItem.collection, id: item.id, fields: item.fields, filePath: dest.path)
        } catch {
            lastError = "Couldn't add \(source.lastPathComponent): \(error.localizedDescription)"
        }
        reload()
        sync.syncSoon()
    }

    /// Local copy of a file: the cached download, or the staged copy waiting to upload.
    func localURL(for file: FileItem) -> URL? {
        if let kept = extras.offlineURL(for: file) { return kept }
        if file.isUploaded {
            let cached = FileCache.url(recordID: file.id, fileName: file.file)
            if FileManager.default.fileExists(atPath: cached.path) { return cached }
        }
        let staging = FileCache.pendingUploads.appendingPathComponent(file.id, isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: staging.path)) ?? []
        return names.first.map { staging.appendingPathComponent($0) }
    }

    func ensureLocal(_ file: FileItem) async -> URL? {
        if let url = localURL(for: file) { return url }
        guard file.isUploaded else { return nil }
        downloading.insert(file.id)
        defer { downloading.remove(file.id) }
        let dest = FileCache.url(recordID: file.id, fileName: file.file)
        do {
            try await sync.client.download(collection: FileItem.collection, recordID: file.id, fileName: file.file, to: dest)
            return dest
        } catch {
            lastError = "Couldn't download \(file.name): \(error.localizedDescription)"
            return nil
        }
    }

    func open(_ file: FileItem) {
        Task {
            if let url = await ensureLocal(file) { NSWorkspace.shared.open(url) }
        }
    }

    func saveCopy(of file: FileItem) {
        Task {
            guard let url = await ensureLocal(file) else { return }
            let panel = NSSavePanel()
            panel.nameFieldStringValue = file.name
            if panel.runModal() == .OK, let target = panel.url {
                try? FileManager.default.removeItem(at: target)
                do { try FileManager.default.copyItem(at: url, to: target) } catch { lastError = error.localizedDescription }
            }
        }
    }
}
