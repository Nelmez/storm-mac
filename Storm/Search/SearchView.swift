import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Spotlight-style search over tasks, events and Drive files. ⌘K or ⌘F, or the toolbar's magnifier.
struct SearchPalette: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var selected = 0
    @State private var editingTask: TaskItem?
    @State private var editingEvent: CalendarEvent?
    @FocusState private var focused: Bool

    private enum Row: Identifiable {
        case task(Search.TaskHit), event(Search.EventHit), file(Search.FileHit)
        var id: String {
            switch self { case .task(let h): return "t" + h.id; case .event(let h): return "e" + h.id; case .file(let h): return "f" + h.id }
        }
    }

    var body: some View {
        let results = Search.run(query, tasks: store.tasks, events: store.events, files: store.files,
                                 projectName: { store.project($0)?.name })
        let rows: [Row] = results.tasks.map(Row.task) + results.events.map(Row.event) + results.files.map(Row.file)

        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.title2).foregroundStyle(.secondary)
                TextField("Search tasks, events and files", text: $query)
                    .textFieldStyle(.plain)
                    .font(.title2)
                    .focused($focused)
                    .onSubmit { if rows.indices.contains(selected) { open(rows[selected]) } }
                    .onChange(of: query) { _, _ in selected = 0 }
                    .onKeyPress(.downArrow) { selected = min(selected + 1, max(rows.count - 1, 0)); return .handled }
                    .onKeyPress(.upArrow) { selected = max(selected - 1, 0); return .handled }
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain)
                }
            }
            .padding(16)
            Divider()
            ScrollViewReader { proxy in
                List {
                    if query.trimmingCharacters(in: .whitespaces).isEmpty {
                        Text("Type to search. Works offline; accents don't matter (\"zolw\" finds \"żółw\").")
                            .foregroundStyle(.secondary)
                    } else if rows.isEmpty {
                        Text("No matches for \"\(query.trimmingCharacters(in: .whitespaces))\"").foregroundStyle(.secondary)
                    }
                    if !results.tasks.isEmpty {
                        Section("Tasks (\(results.tasks.count))") {
                            ForEach(results.tasks) { h in row(.task(h), rows: rows) }
                        }
                    }
                    if !results.events.isEmpty {
                        Section("Events (\(results.events.count))") {
                            ForEach(results.events) { h in row(.event(h), rows: rows) }
                        }
                    }
                    if !results.files.isEmpty {
                        Section("Files (\(results.files.count))") {
                            ForEach(results.files) { h in row(.file(h), rows: rows) }
                        }
                    }
                }
                .listStyle(.inset)
                .onChange(of: selected) { _, i in if rows.indices.contains(i) { proxy.scrollTo(rows[i].id) } }
            }
        }
        .frame(width: 620, height: 460)
        .onAppear { focused = true }
        .onExitCommand { dismiss() }
        .sheet(item: $editingTask) { TaskEditor(task: $0) }
        .sheet(item: $editingEvent) { EventEditor(event: $0) }
    }

    @ViewBuilder private func row(_ r: Row, rows: [Row]) -> some View {
        let isSelected = rows.firstIndex(where: { $0.id == r.id }) == selected
        Group {
            switch r {
            case .task(let h):
                HStack(spacing: 10) {
                    Button { store.toggle(h.task) } label: {
                        Image(systemName: h.task.completed ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(h.task.completed ? .green : .secondary)
                    }
                    .buttonStyle(.plain)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(h.task.title).strikethrough(h.task.completed)
                        if !h.task.notes.isEmpty { Text(h.task.notes).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    }
                    Spacer()
                    ProjectDot(project: store.project(h.task.project))
                    if let due = h.task.due { Text(Fmt.day(due)).font(.caption).foregroundStyle(.secondary) }
                }
            case .event(let h):
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 2).fill(Color(hex: store.project(h.event.project)?.color ?? "#3b82f6")).frame(width: 4, height: 26)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(h.event.title).foregroundStyle(h.upcoming ? .primary : .secondary)
                        Text((h.upcoming ? "" : "Last: ") + dayLabel(h.at) + (h.event.allDay ? " · all day" : " · \(Fmt.time(h.at))"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if h.event.isRecurring { Image(systemName: "repeat").font(.caption).foregroundStyle(.secondary) }
                }
            case .file(let h):
                HStack(spacing: 10) {
                    Image(nsImage: NSWorkspace.shared.icon(for: .init(filenameExtension: (h.file.name as NSString).pathExtension) ?? .data))
                        .resizable().frame(width: 24, height: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(h.file.name).lineLimit(1).truncationMode(.middle)
                        Text("Drive" + (h.file.folderPath == "/" ? "" : h.file.folderPath)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if store.downloading.contains(h.file.id) { ProgressView().controlSize(.small) }
                }
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .listRowBackground(isSelected ? Color.accentColor.opacity(0.18) : Color.clear)
        .id(r.id)
        .onTapGesture { open(r) }
    }

    private func dayLabel(_ d: Date) -> String {
        Calendar.current.isDate(d, equalTo: Date(), toGranularity: .year)
            ? Fmt.day(d) : d.formatted(.dateTime.day().month(.abbreviated).year())
    }

    private func open(_ r: Row) {
        switch r {
        case .task(let h): editingTask = h.task
        case .event(let h): editingEvent = h.event
        case .file(let h): store.open(h.file)
        }
    }
}
