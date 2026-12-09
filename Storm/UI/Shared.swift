import SwiftUI
import AppKit

extension Color {
    init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        let v = UInt64(s, radix: 16) ?? 0x3b82f6
        self.init(red: Double((v >> 16) & 0xff) / 255, green: Double((v >> 8) & 0xff) / 255, blue: Double(v & 0xff) / 255)
    }

    var hex: String {
        let c = NSColor(self).usingColorSpace(.sRGB) ?? .systemBlue
        return String(format: "#%02x%02x%02x", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
    }
}

/// Toolbar chip that shows sync state and pending changes.
struct SyncStatusView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.storm) var t

    var body: some View {
        HStack(spacing: 6) {
            switch store.syncState {
            case .syncing: ProgressView().controlSize(.small)
            case .idle: Image(systemName: "checkmark.icloud").foregroundStyle(t.mint)
            case .offline: Image(systemName: "icloud.slash").foregroundStyle(.secondary)
            case .needsSignIn: Image(systemName: "person.crop.circle.badge.exclamationmark").foregroundStyle(t.amber)
            case .error: Image(systemName: "exclamationmark.icloud").foregroundStyle(t.amber)
            }
            Text(store.pendingChanges > 0 ? "\(store.syncState.label) · \(store.pendingChanges) waiting" : store.syncState.label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .help(store.syncState.detail ?? (store.lastSync.map { "Last synced \($0.formatted(date: .omitted, time: .shortened))" } ?? ""))
    }
}

/// "Today", "Tomorrow", or a short date, in the user's locale (24-hour clock where that's the norm).
enum Fmt {
    static func day(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "Today" }
        if cal.isDateInTomorrow(d) { return "Tomorrow" }
        if cal.isDateInYesterday(d) { return "Yesterday" }
        return d.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    }

    static func time(_ d: Date) -> String { d.formatted(date: .omitted, time: .shortened) }

    /// "45 min", "1 h", "1 h 30 min".
    static func duration(_ seconds: TimeInterval) -> String {
        let m = Int((seconds / 60).rounded())
        if m < 60 { return "\(m) min" }
        return m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60) min"
    }

    static func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
}

struct ProjectDot: View {
    let project: Project?
    var body: some View {
        if let project {
            Circle().fill(Color(hex: project.color)).frame(width: 8, height: 8).help(project.name)
        }
    }
}

struct ProjectPicker: View {
    @EnvironmentObject var store: AppStore
    @Binding var selection: String?

    var body: some View {
        Picker("Project", selection: $selection) {
            Text("None").tag(String?.none)
            ForEach(store.projects) { p in
                Label(p.name, systemImage: "circle.fill").tag(String?.some(p.id))
            }
        }
    }
}

/// Sidebar card that appears when a newer Storm is found, downloading, or ready.
struct UpdateBanner: View {
    @EnvironmentObject var updater: Updater

    var body: some View {
        switch updater.state {
        case .available(let r):
            card(icon: "arrow.down.circle", title: "Storm \(r.version) is available") {
                Button("Download") { Task { await updater.download(r) } }
            }
        case .downloading(let r, let fraction):
            card(icon: "arrow.down.circle", title: "Downloading Storm \(r.version)…") {
                ProgressView(value: fraction).frame(maxWidth: .infinity)
            }
        case .ready(let r):
            card(icon: "arrow.triangle.2.circlepath.circle.fill", title: "Storm \(r.version) is ready") {
                Button("Restart to update") { Task { await updater.installAndRestart() } }
                    .buttonStyle(.borderedProminent)
            }
        case .installing:
            card(icon: "arrow.triangle.2.circlepath", title: "Installing…") { ProgressView().controlSize(.small) }
        default:
            EmptyView()
        }
    }

    private func card<Content: View>(icon: String, title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon).font(.caption.bold())
            content().controlSize(.small)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
