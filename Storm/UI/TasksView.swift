import SwiftUI

struct TasksView: View {
    @EnvironmentObject var store: AppStore
    let projectID: String?
    @State private var newTitle = ""
    @State private var showCompleted = false
    @State private var editing: TaskItem?

    init(projectID: String?) { self.projectID = projectID }

    private var scoped: [TaskItem] {
        store.tasks.filter { projectID == nil || $0.project == projectID }
    }

    private var groups: [(String, [TaskItem])] {
        let cal = Calendar.current
        let startOfToday = cal.startOfDay(for: Date())
        let open = scoped.filter { !$0.completed }
        func sorted(_ a: [TaskItem]) -> [TaskItem] {
            a.sorted { ($0.due ?? .distantFuture, $0.title) < ($1.due ?? .distantFuture, $1.title) }
        }
        var out: [(String, [TaskItem])] = [
            ("Overdue", sorted(open.filter { ($0.due ?? .distantFuture) < startOfToday })),
            ("Today", sorted(open.filter { $0.due.map(cal.isDateInToday) ?? false })),
            ("Upcoming", sorted(open.filter { ($0.due ?? .distantPast) >= cal.date(byAdding: .day, value: 1, to: startOfToday)! })),
            ("No date", sorted(open.filter { $0.due == nil })),
        ]
        if showCompleted {
            out.append(("Completed", scoped.filter(\.completed).sorted { $0.title < $1.title }))
        }
        return out.filter { !$0.1.isEmpty }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "plus.circle").foregroundStyle(.secondary)
                TextField("Add a task and press Return", text: $newTitle)
                    .textFieldStyle(.plain)
                    .onSubmit {
                        store.addTask(title: newTitle, project: projectID)
                        newTitle = ""
                    }
            }
            .padding(12)
            Divider()
            List {
                ForEach(groups, id: \.0) { group in
                    Section(group.0) {
                        ForEach(group.1) { task in
                            TaskRow(task: task).onTapGesture(count: 2) { editing = task }
                                .contextMenu {
                                    Button("Edit…") { editing = task }
                                    Button("Delete", role: .destructive) { store.delete(task) }
                                }
                        }
                    }
                }
            }
            .overlay {
                if groups.isEmpty { ContentUnavailableView("Nothing to do", systemImage: "checkmark.circle", description: Text("Add a task above.")) }
            }
        }
        .navigationTitle(store.project(projectID)?.name ?? "Tasks")
        .toolbar {
            ToolbarItem { Toggle(isOn: $showCompleted) { Label("Show completed", systemImage: "checkmark.circle") } }
        }
        .sheet(item: $editing) { TaskEditor(task: $0) }
    }
}

struct TaskRow: View {
    @EnvironmentObject var store: AppStore
    let task: TaskItem

    var body: some View {
        HStack(spacing: 10) {
            Button { store.toggle(task) } label: {
                Image(systemName: task.completed ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(task.completed ? .green : priorityColor)
                    .font(.title3)
            }
            .buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 2) {
                Text(task.title).strikethrough(task.completed).foregroundStyle(task.completed ? .secondary : .primary)
                if !task.notes.isEmpty { Text(task.notes).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer()
            if !task.subtasks.isEmpty {
                Label("\(task.subtasksDone)/\(task.subtasks.count)", systemImage: "checklist")
                    .font(.caption)
                    .foregroundStyle(task.subtasksDone == task.subtasks.count ? Color.green : Color.secondary)
                    .help("Steps done")
            }
            if let s = store.subject(task.subject) {
                Text(s.name)
                    .font(.caption)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Color(hex: s.color).opacity(0.2), in: Capsule())
                    .help("Homework")
            }
            ProjectDot(project: store.project(task.project))
            if let due = task.due {
                Text(Fmt.day(due))
                    .font(.caption)
                    .foregroundStyle(!task.completed && due < Calendar.current.startOfDay(for: Date()) ? Color.red : Color.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private var priorityColor: Color {
        switch task.priority { case .high: return .red; case .medium: return .secondary; case .low: return .blue }
    }
}

struct TaskEditor: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var task: TaskItem
    @State private var hasDue = false
    @State private var due = Date()

    init(task: TaskItem) { _task = State(initialValue: task) }

    var body: some View {
        Form {
            TextField("Title", text: $task.title)
            TextField("Notes", text: $task.notes, axis: .vertical).lineLimit(3...8)
            Toggle("Due date", isOn: $hasDue)
            if hasDue { DatePicker("Due", selection: $due, displayedComponents: [.date]) }
            Picker("Priority", selection: $task.priority) {
                ForEach(Priority.allCases) { Text($0.label).tag($0) }
            }
            ProjectPicker(selection: $task.project)
            if !store.subjects.isEmpty || task.subject != nil {
                Picker("Homework for", selection: $task.subject) {
                    Text("None").tag(String?.none)
                    ForEach(store.subjects) { s in
                        Label(s.name, systemImage: "circle.fill").tag(String?.some(s.id))
                    }
                }
            }
            Toggle("Completed", isOn: $task.completed)
            Section(task.subtasks.isEmpty ? "Steps" : "Steps · \(task.subtasksDone)/\(task.subtasks.count)") {
                SubtaskList(items: $task.subtasks)
            }
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .onAppear {
            hasDue = task.due != nil
            due = task.due ?? Date()
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .destructiveAction) {
                Button("Delete", role: .destructive) { store.delete(task); dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    // Guess: due dates are stored at local noon so they land on the same day in any time zone.
                    task.due = hasDue ? Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: due) : nil
                    store.save(task)
                    dismiss()
                }
                .disabled(task.title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }
}

/// Checklist editor inside a task: tick, rename in place, remove, add with Return.
struct SubtaskList: View {
    @Binding var items: [Subtask]
    @State private var draft = ""

    var body: some View {
        ForEach($items) { $item in
            HStack(spacing: 8) {
                Button { item.done.toggle() } label: {
                    Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(item.done ? Color.green : Color.secondary)
                }
                .buttonStyle(.plain)
                TextField("Step", text: $item.title)
                    .textFieldStyle(.plain)
                    .strikethrough(item.done)
                    .foregroundStyle(item.done ? .secondary : .primary)
                Button { items.removeAll { $0.id == item.id } } label: { Image(systemName: "xmark.circle") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Remove step")
            }
        }
        .onMove { items.move(fromOffsets: $0, toOffset: $1) }
        HStack(spacing: 8) {
            Image(systemName: "plus.circle").foregroundStyle(.secondary)
            TextField("Add a step and press Return", text: $draft)
                .textFieldStyle(.plain)
                .onSubmit {
                    let t = draft.trimmingCharacters(in: .whitespaces)
                    if !t.isEmpty { items.append(Subtask(title: t)) }
                    draft = ""
                }
        }
    }
}
