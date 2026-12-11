import SwiftUI

/// Weekly school timetable: lessons per day, homework, and subjects. Same data and rules as the phone.
struct TimetableView: View {
    @EnvironmentObject var store: AppStore
    @State private var day = Lesson.isoWeekday(Date())
    @State private var editingLesson: Lesson?
    @State private var editingSubject: Subject?
    @State private var homeworkFor: Lesson?
    @State private var editingTask: TaskItem?
    @Environment(\.storm) var t

    var body: some View {
        let date = Timetable.nextDate(weekday: day)
        let dayLessons = Timetable.lessons(store.lessons, on: date)
        let homework = store.tasks.filter { t in !t.completed && store.subject(t.subject) != nil }
            .sorted { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }

        StormPage {
            HStack(alignment: .firstTextBaseline) {
                Text("Timetable").font(.system(size: 28, weight: .semibold))
                Spacer()
                Picker("Day", selection: $day.animation(Motion.standard)) {
                    ForEach(Timetable.schoolDays(store.lessons), id: \.self) { d in
                        Text(Lesson.dayName(d, short: true)).tag(d)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            KredaCard(imported: store.lessons.filter(\.fromKreda).count)
            if store.subjects.isEmpty {
                ContentUnavailableView {
                    Label("Set up your timetable", systemImage: "graduationcap")
                } description: {
                    Text("Add your subjects, then each lesson of the week. Homework you add to a subject shows up here and on your phone.")
                } actions: {
                    Button("Add a subject") { newSubject() }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                }
                .padding(.top, 60)
            } else {
                SectionTitle(sectionTitle(date), count: dayLessons.count)
                StormCard(padding: 6) {
                    VStack(spacing: 0) {
                        if dayLessons.isEmpty {
                            Text("No lessons").foregroundStyle(t.onSurfaceVariant).padding(10)
                        }
                        ForEach(dayLessons) { l in
                            LessonRow(lesson: l, date: date)
                                .padding(.horizontal, 8).padding(.vertical, 6)
                                .contentShape(Rectangle())
                                .hoverHighlight()
                                .onTapGesture(count: 2) { editingLesson = l }
                                .contextMenu {
                                    Button("Add homework…") { homeworkFor = l }
                                    Button("Edit lesson…") { editingLesson = l }
                                    Button("Delete lesson", role: .destructive) { store.delete(l) }
                                }
                        }
                    }
                }
                .id(day)
                .transition(.opacity)
                if !homework.isEmpty {
                    SectionTitle("Homework", count: homework.count)
                    TaskCard(tasks: homework) { editingTask = $0 }
                }
                SectionTitle(title: "Subjects", count: store.subjects.count) { TextLink("New subject") { newSubject() } }
                StormCard(padding: 6) {
                    VStack(spacing: 0) {
                        ForEach(store.subjects) { s in
                            SubjectRow(subject: s)
                                .padding(.horizontal, 10).padding(.vertical, 8)
                                .contentShape(Rectangle())
                                .hoverHighlight()
                                .onTapGesture(count: 2) { editingSubject = s }
                                .contextMenu {
                                    Button("Edit…") { editingSubject = s }
                                    Button("Delete subject and its lessons", role: .destructive) { store.deleteSubject(s) }
                                }
                        }
                    }
                }
            }
        }
        .navigationTitle("Timetable")
        .toolbar {
            ToolbarItem {
                Button { newSubject() } label: { Label("New subject", systemImage: "graduationcap") }
                    .help("New subject")
            }
            ToolbarItem {
                Button { newLesson() } label: { Label("New lesson", systemImage: "plus") }
                    .help("New lesson on \(Lesson.dayName(day))")
            }
        }
        .sheet(item: $editingLesson) { LessonEditor(lesson: $0) }
        .sheet(item: $editingSubject) { SubjectEditor(subject: $0) }
        .sheet(item: $homeworkFor) { HomeworkSheet(lesson: $0) }
        .sheet(item: $editingTask) { TaskEditor(task: $0) }
    }

    private func sectionTitle(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "Today" }
        if cal.isDateInTomorrow(date) { return "Tomorrow" }
        return date.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }

    private func newSubject() {
        editingSubject = Subject(name: "", color: Subject.palette[store.subjects.count % Subject.palette.count])
    }

    private func newLesson() {
        if store.subjects.isEmpty { newSubject(); return }
        let existing = Timetable.lessons(store.lessons, on: Timetable.nextDate(weekday: day))
        let start = existing.last?.end.adding(10) ?? ClockTime(hour: 8, minute: 0)
        editingLesson = Lesson(subject: store.subjects.count == 1 ? store.subjects[0].id : "", weekday: day, start: start, end: start.adding(45))
    }
}

struct LessonRow: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.storm) var t
    let lesson: Lesson
    let date: Date

    var body: some View {
        let s = store.subject(lesson.subject)
        let now = ClockTime.from(Date())
        let today = Calendar.current.isDateInToday(date)
        let on = today && lesson.start <= now && now < lesson.end
        let past = today && lesson.end <= now
        let room = lesson.room.isEmpty ? (s?.room ?? "") : lesson.room
        let due = store.homeworkDue(subject: lesson.subject, on: date).count
        HStack(spacing: 10) {
            VStack(alignment: .trailing, spacing: 1) {
                Text(lesson.start.text).font(.body.monospacedDigit())
                Text(lesson.end.text).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .frame(width: 48, alignment: .trailing)
            RoundedRectangle(cornerRadius: 2)
                .fill(Color(hex: s?.color ?? "#4c57ae").opacity(past ? 0.4 : 1))
                .frame(width: 4, height: 32)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(s?.name ?? "Unknown subject").foregroundStyle(past ? .secondary : .primary)
                    if on { Text("NOW").font(.caption2.bold()).foregroundStyle(Color(hex: s?.color ?? "#4c57ae")) }
                }
                let parts: [String?] = [room.isEmpty ? nil : "Room \(room)", s?.teacher.isEmpty == false ? s?.teacher : nil]
                let details = parts.compactMap { $0 }
                if !details.isEmpty { Text(details.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            if due > 0 {
                Label(due == 1 ? "Homework due" : "\(due) homework due", systemImage: "checklist")
                    .font(.caption.weight(.medium)).foregroundStyle(t.amber)
            }
        }
        .padding(.vertical, 2)
        .background(on ? Color(hex: s?.color ?? "#4c57ae").opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 6))
    }
}

private struct SubjectRow: View {
    @EnvironmentObject var store: AppStore
    let subject: Subject

    var body: some View {
        let perWeek = store.lessons.filter { $0.subject == subject.id }.count
        let open = store.tasks.filter { $0.subject == subject.id && !$0.completed }.count
        HStack(spacing: 10) {
            Circle().fill(Color(hex: subject.color)).frame(width: 10, height: 10)
            Text(subject.name)
            Spacer()
            let parts: [String?] = [
                perWeek == 1 ? "1 lesson a week" : "\(perWeek) lessons a week",
                subject.teacher.isEmpty ? nil : subject.teacher,
                subject.room.isEmpty ? nil : "Room \(subject.room)",
                open > 0 ? "\(open) homework" : nil,
            ]
            Text(parts.compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct LessonEditor: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var lesson: Lesson
    @State private var newSubjectName = ""

    private static let newSubjectTag = "__new__"

    init(lesson: Lesson) { _lesson = State(initialValue: lesson) }

    private var isNew: Bool { !store.lessons.contains { $0.id == lesson.id } }
    private var creatingSubject: Bool { lesson.subject == Self.newSubjectTag }

    var body: some View {
        Form {
            Picker("Subject", selection: $lesson.subject) {
                if lesson.subject.isEmpty { Text("Choose…").tag("") }
                ForEach(store.subjects) { s in
                    Label(s.name, systemImage: "circle.fill").tag(s.id)
                }
                Divider()
                Text("New subject…").tag(Self.newSubjectTag)
            }
            if creatingSubject {
                TextField("New subject name", text: $newSubjectName, prompt: Text("e.g. Maths"))
            }
            Picker("Day", selection: $lesson.weekday) {
                ForEach(1...7, id: \.self) { Text(Lesson.dayName($0)).tag($0) }
            }
            DatePicker("Starts", selection: timeBinding(\.start), displayedComponents: [.hourAndMinute])
            DatePicker("Ends", selection: timeBinding(\.end), displayedComponents: [.hourAndMinute])
            Picker("Length", selection: Binding(get: { lesson.end.minutes - lesson.start.minutes }, set: { lesson.end = lesson.start.adding($0) })) {
                ForEach([30, 45, 60, 90], id: \.self) { Text("\($0) min").tag($0) }
                if ![30, 45, 60, 90].contains(lesson.end.minutes - lesson.start.minutes) {
                    Text("\(lesson.end.minutes - lesson.start.minutes) min").tag(lesson.end.minutes - lesson.start.minutes)
                }
            }
            TextField("Room", text: $lesson.room, prompt: Text(store.subject(lesson.subject)?.room.isEmpty == false ? "Usually \(store.subject(lesson.subject)!.room)" : "e.g. 204"))
            if lesson.fromKreda {
                Text("This lesson comes from Kreda on your phone. Changes are replaced at the next import, so fix it in the school diary.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if lesson.end <= lesson.start {
                Text("The lesson ends before it starts.").foregroundStyle(.red).font(.callout)
            }
        }
        .formStyle(.grouped)
        .frame(width: 400)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            if !isNew {
                ToolbarItem(placement: .destructiveAction) {
                    Button("Delete", role: .destructive) { store.delete(lesson); dismiss() }
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save() }.disabled(!valid)
            }
        }
    }

    private var valid: Bool {
        lesson.end > lesson.start && (creatingSubject ? !newSubjectName.trimmingCharacters(in: .whitespaces).isEmpty : store.subject(lesson.subject) != nil)
    }

    /// Edits a ClockTime with a DatePicker; moving the start keeps the lesson's length.
    private func timeBinding(_ key: WritableKeyPath<Lesson, ClockTime>) -> Binding<Date> {
        Binding(
            get: { lesson[keyPath: key].on(Date()) },
            set: { d in
                let t = ClockTime.from(d)
                if key == \Lesson.start {
                    let length = lesson.end.minutes - lesson.start.minutes
                    lesson.start = t
                    lesson.end = t.adding(max(length, 5))
                } else {
                    lesson[keyPath: key] = t
                }
            }
        )
    }

    private func save() {
        if creatingSubject {
            let s = Subject(name: newSubjectName.trimmingCharacters(in: .whitespaces),
                            color: Subject.palette[store.subjects.count % Subject.palette.count])
            store.save(s)
            lesson.subject = s.id
        }
        lesson.room = lesson.room.trimmingCharacters(in: .whitespaces)
        store.save(lesson)
        dismiss()
    }
}

struct SubjectEditor: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var subject: Subject

    init(subject: Subject) { _subject = State(initialValue: subject) }

    private var isNew: Bool { !store.subjects.contains { $0.id == subject.id } }

    var body: some View {
        Form {
            TextField("Name", text: $subject.name, prompt: Text("e.g. Maths"))
            LabeledContent("Colour") {
                HStack(spacing: 6) {
                    ForEach(Subject.palette, id: \.self) { hex in
                        Circle().fill(Color(hex: hex)).frame(width: 18, height: 18)
                            .overlay(Circle().stroke(Color.primary, lineWidth: hex.lowercased() == subject.color.lowercased() ? 2 : 0))
                            .onTapGesture { subject.color = hex }
                    }
                }
            }
            TextField("Teacher", text: $subject.teacher, prompt: Text("Optional"))
            TextField("Usual room", text: $subject.room, prompt: Text("Optional"))
            if !isNew {
                Text("Deleting a subject deletes its lessons too. Homework stays in your tasks.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 380)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            if !isNew {
                ToolbarItem(placement: .destructiveAction) {
                    Button("Delete", role: .destructive) { store.deleteSubject(subject); dismiss() }
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    subject.name = subject.name.trimmingCharacters(in: .whitespaces)
                    subject.teacher = subject.teacher.trimmingCharacters(in: .whitespaces)
                    subject.room = subject.room.trimmingCharacters(in: .whitespaces)
                    store.save(subject)
                    dismiss()
                }
                .disabled(subject.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }
}

/// Quick "add homework" for a lesson: due at the subject's next lesson.
private struct HomeworkSheet: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    let lesson: Lesson
    @State private var title = ""

    var body: some View {
        let s = store.subject(lesson.subject)
        let due = Timetable.nextLessonDay(store.lessons, subject: lesson.subject, after: Date())
        Form {
            TextField("\(s?.name ?? "Subject") homework", text: $title, prompt: Text("e.g. Exercises 5.1 to 5.6"))
                .onSubmit(add)
            if let due { LabeledContent("Due", value: Fmt.day(due)) }
        }
        .formStyle(.grouped)
        .frame(width: 380)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Add", action: add).disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private func add() {
        store.addHomework(title: title, subject: lesson.subject)
        dismiss()
    }
}

/// Kreda (the eduVULCAN app) only runs on the phone, so the import is started there; the Mac shows where it stands.
private struct KredaCard: View {
    @Environment(\.storm) var t
    let imported: Int

    var body: some View {
        StormCard(padding: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .foregroundStyle(imported > 0 ? t.mint : t.onSurfaceVariant)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(imported > 0 ? "From Kreda" : "Import from Kreda")
                    Text(imported > 0
                         ? "\(imported) lessons come from the school diary through Kreda on your phone, and update by themselves. Change them there; edits here are replaced at the next import."
                         : "Kreda runs on your phone. In Storm on Android, open Calendar, then Timetable, and tap Import from Kreda. The lessons show up here after the next sync.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }
        }
    }
}
