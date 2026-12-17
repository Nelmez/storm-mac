import SwiftUI

struct TasksView: View {
    @EnvironmentObject var store: AppStore
    let projectID: String?
    @State private var showCompleted = false
    @State private var editing: TaskItem?
    @Environment(\.storm) var t

    init(projectID: String?) { self.projectID = projectID }

    private var scoped: [TaskItem] {
        store.tasks.filter { projectID == nil || $0.project == projectID }
    }

    private var groups: [(String, [TaskItem])] {
        let cal = Calendar.current
        let startOfToday = cal.startOfDay(for: Date())
        let open = scoped.filter { !$0.completed }
        func sorted(_ a: [TaskItem]) -> [TaskItem] {
            a.sorted { ($0.sortKey ?? .distantFuture, $0.title) < ($1.sortKey ?? .distantFuture, $1.title) }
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
        let groups = groups
        StormPage {
            if let p = store.project(projectID) {
                HStack(spacing: 10) {
                    Circle().fill(Color(hex: p.color)).frame(width: 12, height: 12)
                    Text(p.name).font(.system(size: 28, weight: .semibold))
                }
                .padding(.bottom, 14)
            } else {
                Text("Tasks").font(.system(size: 28, weight: .semibold)).padding(.bottom, 14)
            }
            QuickAddField(placeholder: "Add a task and press Return") { title in
                store.addTask(title: title, project: projectID)
            }
            if groups.isEmpty {
                ContentUnavailableView("Nothing to do", systemImage: "checkmark.circle", description: Text("Add a task above."))
                    .padding(.top, 60)
            }
            ForEach(groups, id: \.0) { group in
                SectionTitle(group.0, count: group.1.count, color: group.0 == "Overdue" ? t.danger : nil)
                TaskCard(tasks: group.1) { editing = $0 }
            }
        }
        .animation(Motion.standard, value: groups.map(\.0))
        .navigationTitle(store.project(projectID)?.name ?? "Tasks")
        .toolbar {
            ToolbarItem {
                Toggle(isOn: $showCompleted.animation(Motion.standard)) { Label("Show completed", systemImage: "checkmark.circle") }
                    .help(showCompleted ? "Hide completed tasks" : "Show completed tasks")
            }
        }
        .sheet(item: $editing) { TaskEditor(task: $0) }
    }
}

/// One task: tick, title, notes, then chips for date, priority, project, homework and steps.
struct TaskRow: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.storm) var t
    let task: TaskItem

    var body: some View {
        let startOfToday = Calendar.current.startOfDay(for: Date())
        let overdue = !task.completed && (task.due.map { $0 < startOfToday } ?? false)
        HStack(alignment: .top, spacing: 12) {
            CheckCircle(done: task.completed, ring: task.priority == .high && !task.completed ? t.amber : nil) {
                withAnimation(Motion.standard) { store.toggle(task) }
            }
            .padding(.top, 1)
            VStack(alignment: .leading, spacing: 4) {
                Text(task.title)
                    .strikethrough(task.completed, color: t.onSurfaceVariant)
                    .foregroundStyle(task.completed ? t.onSurfaceVariant : .primary)
                if !task.notes.isEmpty {
                    Text(task.notes).font(.callout).foregroundStyle(t.onSurfaceVariant).lineLimit(1)
                }
                let s = store.subject(task.subject)
                let p = store.project(task.project)
                if task.due != nil || task.priority == .high || p != nil || s != nil || !task.subtasks.isEmpty || task.repeats {
                    HStack(spacing: 6) {
                        if let due = task.due {
                            Chip(text: Fmt.day(due) + (task.dueAt.map { " · " + Fmt.time($0) } ?? ""),
                                 systemImage: task.dueMinute == nil ? "calendar" : "clock",
                                 fg: overdue ? t.danger : nil, bg: overdue ? t.danger.opacity(0.12) : nil)
                        }
                        if task.priority == .high && !task.completed {
                            Chip(text: "High", systemImage: "flag.fill", fg: t.amber, bg: t.amberContainer.opacity(0.6))
                        }
                        if let r = TaskRepeat.label(task.recurrence) {
                            Chip(text: r, systemImage: "repeat").help("Repeats")
                        }
                        if !task.subtasks.isEmpty {
                            let all = task.subtasksDone == task.subtasks.count
                            Chip(text: "\(task.subtasksDone)/\(task.subtasks.count)", systemImage: "checklist",
                                 fg: all ? t.mint : nil, bg: all ? t.mintContainer.opacity(0.5) : nil)
                                .help("Steps done")
                        }
                        if let s {
                            Chip(text: s.name, dot: Color(hex: s.color)).help("Homework")
                        }
                        if let p {
                            HStack(spacing: 4) {
                                Circle().fill(Color(hex: p.color)).frame(width: 6, height: 6)
                                Text(p.name)
                            }
                            .font(.caption).foregroundStyle(t.onSurfaceVariant)
                        }
                    }
                }
            }
            Spacer(minLength: 0)
            if task.priority == .low && !task.completed {
                Image(systemName: "arrow.down").font(.caption).foregroundStyle(t.onSurfaceVariant).help("Low priority")
            }
        }
    }
}

struct TaskEditor: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var task: TaskItem
    @State private var hasDue = false
    @State private var due = Date()
    @State private var rule = RecurrenceRule()
    @State private var hasTime = false
    @State private var time = Date()
    @State private var reminder = 0
    @State private var initialReminder = 0

    private static let reminderChoices = [0, 5, 10, 15, 30, 60, 120, 1440]

    init(task: TaskItem) { _task = State(initialValue: task) }

    private var unitName: String {
        let one = rule.interval == 1
        switch rule.frequency {
        case .daily: return one ? "day" : "days"
        case .weekly: return one ? "week" : "weeks"
        case .monthly: return one ? "month" : "months"
        case .none: return ""
        }
    }

    var body: some View {
        Form {
            TextField("Title", text: $task.title)
            TextField("Notes", text: $task.notes, axis: .vertical).lineLimit(3...8)
            Toggle("Due date", isOn: $hasDue)
            if hasDue { DatePicker("Due", selection: $due, displayedComponents: [.date]) }
            if hasDue {
                Toggle("Due time", isOn: $hasTime)
                if hasTime {
                    DatePicker("At", selection: $time, displayedComponents: [.hourAndMinute])
                    Picker("Reminder", selection: $reminder) {
                        ForEach(Self.reminderChoices, id: \.self) { m in
                            Text(m == 0 ? "At time" : "\(ReminderScheduler.describe(m)) before").tag(m)
                        }
                    }
                }
            }
            Picker("Priority", selection: $task.priority) {
                ForEach(Priority.allCases) { Text($0.label).tag($0) }
            }
            Picker("Repeat", selection: $rule.frequency) {
                ForEach(Frequency.allCases) { Text($0.label).tag($0) }
            }
            if rule.frequency != .none {
                Stepper("Every \(rule.interval) \(unitName)", value: $rule.interval, in: 1...99)
                Text("Ticking it off brings the next one back\(hasDue ? "" : ", starting from today").")
                    .font(.caption).foregroundStyle(.secondary)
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
            rule = task.recurrence ?? RecurrenceRule()
            hasTime = task.dueMinute != nil
            let m = task.dueMinute ?? 9 * 60
            time = Calendar.current.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: Date()) ?? Date()
            reminder = task.reminders.first ?? 0
            initialReminder = reminder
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
                    task.recurrence = rule.frequency == .none ? nil : rule
                    if hasDue && hasTime {
                        let c = Calendar.current.dateComponents([.hour, .minute], from: time)
                        task.dueMinute = (c.hour ?? 9) * 60 + (c.minute ?? 0)
                    } else {
                        task.dueMinute = nil
                    }
                    // The picker shows one reminder; leave a list made on the phone alone unless it was changed here.
                    if reminder != initialReminder { task.reminders = reminder == 0 ? [] : [reminder] }
                    store.saveTask(task)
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
                CheckCircle(done: item.done, size: 16) { withAnimation(Motion.quick) { item.done.toggle() } }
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
