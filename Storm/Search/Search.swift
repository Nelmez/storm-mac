import Foundation

/// Search across tasks, events and Drive files, entirely on this Mac (works offline).
/// Same rules as Android (core/.../Search.kt): every word of the query must appear somewhere in the item;
/// case and Polish accents don't matter ("zolw" finds "Żółw"); title matches rank above notes.
enum Search {
    static let limit = 30

    struct TaskHit: Identifiable { let task: TaskItem; let score: Int; var id: String { task.id } }
    /// `at` is the next occurrence from now, or the last one if the event is over.
    struct EventHit: Identifiable { let event: CalendarEvent; let at: Date; let upcoming: Bool; let score: Int; var id: String { event.id } }
    struct FileHit: Identifiable { let file: FileItem; let score: Int; var id: String { file.id } }

    struct Results {
        var tasks: [TaskHit] = []
        var events: [EventHit] = []
        var files: [FileHit] = []
        var isEmpty: Bool { tasks.isEmpty && events.isEmpty && files.isEmpty }
        var total: Int { tasks.count + events.count + files.count }
    }

    static func normalize(_ s: String) -> String {
        s.lowercased().replacingOccurrences(of: "ł", with: "l")
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    static func words(_ query: String) -> [String] {
        normalize(query).split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    /// nil when a word is missing. Title start > a title word starts with it > title contains it > other text only.
    static func score(_ words: [String], title: String, other: [String] = []) -> Int? {
        guard !words.isEmpty else { return nil }
        let t = normalize(title)
        let rest = other.map(normalize).joined(separator: "\n")
        var score = 0
        for w in words {
            if t.hasPrefix(w) { score += 30 }
            else if startsWord(w, in: t) { score += 20 }
            else if t.contains(w) { score += 10 }
            else if rest.contains(w) { score += 3 }
            else { return nil }
        }
        if t == words.joined(separator: " ") { score += 50 }
        return score
    }

    private static func startsWord(_ w: String, in text: String) -> Bool {
        var searchStart = text.startIndex
        while let r = text.range(of: w, range: searchStart..<text.endIndex) {
            if r.lowerBound == text.startIndex { return true }
            let before = text[text.index(before: r.lowerBound)]
            if !(before.isLetter || before.isNumber) { return true }
            searchStart = text.index(after: r.lowerBound)
        }
        return false
    }

    static func run(_ query: String, tasks: [TaskItem], events: [CalendarEvent], files: [FileItem],
                    projectName: (String?) -> String? = { _ in nil }, now: Date = Date()) -> Results {
        let ws = words(query)
        guard !ws.isEmpty else { return Results() }

        let taskHits = tasks.compactMap { t in
            score(ws, title: t.title, other: [t.notes, projectName(t.project) ?? "", t.subtasks.map(\.title).joined(separator: "\n")]).map { TaskHit(task: t, score: $0) }
        }.sorted { a, b in
            if a.task.completed != b.task.completed { return !a.task.completed }
            if a.score != b.score { return a.score > b.score }
            return (a.task.due ?? .distantFuture) < (b.task.due ?? .distantFuture)
        }

        let eventHits: [EventHit] = events.compactMap { e in
            guard let s = score(ws, title: e.title, other: [e.details, projectName(e.project) ?? ""]) else { return nil }
            let ahead = Recurrence.expand([e], from: now, to: now.addingTimeInterval(400 * 86400))
            if let next = ahead.first(where: { $0.end > now }) { return EventHit(event: e, at: next.start, upcoming: true, score: s) }
            let past = Recurrence.expand([e], from: now.addingTimeInterval(-366 * 86400), to: now)
            return EventHit(event: e, at: past.last?.start ?? e.start, upcoming: false, score: s)
        }.sorted { a, b in
            if a.upcoming != b.upcoming { return a.upcoming }
            if a.score != b.score { return a.score > b.score }
            return a.upcoming ? a.at < b.at : a.at > b.at
        }

        let fileHits = files.compactMap { f in
            score(ws, title: f.name, other: [f.folderPath]).map { FileHit(file: f, score: $0) }
        }.sorted { a, b in
            a.score != b.score ? a.score > b.score : a.file.name.localizedStandardCompare(b.file.name) == .orderedAscending
        }

        return Results(tasks: Array(taskHits.prefix(limit)), events: Array(eventHits.prefix(limit)), files: Array(fileHits.prefix(limit)))
    }
}
