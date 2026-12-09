import SwiftUI
import AppKit

/// Photos backed up from the phone (Drive's /Photos folder), newest first and grouped by month,
/// plus the Mac's own folder backup. Same rules as the Android Photos screen.
struct PhotosView: View {
    @EnvironmentObject var store: AppStore
    @State private var showFolders = false

    private static let root = "/Photos"
    private static let month: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("LLLL yyyy")
        return f
    }()

    private var photos: [FileItem] {
        store.files
            .filter { ($0.isImage || $0.isVideo) && DriveExtras.isInside($0.folderPath, Self.root) }
            .sorted { ($0.takenAt ?? $0.created ?? .distantPast, $0.id) > ($1.takenAt ?? $1.created ?? .distantPast, $1.id) }
    }

    private struct MonthGroup: Identifiable {
        let id: String
        let title: String
        let items: [FileItem]
    }

    private func groups(_ list: [FileItem]) -> [MonthGroup] {
        var out: [MonthGroup] = []
        let cal = Calendar.current
        for f in list {
            let d = f.takenAt ?? f.created ?? .distantPast
            let c = cal.dateComponents([.year, .month], from: d)
            let key = "\(c.year ?? 0)-\(c.month ?? 0)"
            if out.last?.id == key {
                out[out.count - 1] = MonthGroup(id: key, title: out[out.count - 1].title, items: out[out.count - 1].items + [f])
            } else {
                out.append(MonthGroup(id: key, title: Self.month.string(from: d).capitalized, items: [f]))
            }
        }
        return out
    }

    var body: some View {
        let list = photos
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                summary(list)
                if list.isEmpty {
                    ContentUnavailableView(
                        "No photos yet", systemImage: "photo.on.rectangle",
                        description: Text("Turn on Photo backup in Storm on your phone (Drive → Photos). Photos show up here as they arrive.")
                    )
                    .frame(maxWidth: .infinity, minHeight: 260)
                }
                ForEach(groups(list)) { group in
                    HStack(alignment: .firstTextBaseline) {
                        Text(group.title).font(.title3.weight(.semibold))
                        Text("\(group.items.count)").foregroundStyle(.secondary)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 130, maximum: 220), spacing: 4)], spacing: 4) {
                        ForEach(group.items) { f in PhotoTile(file: f) }
                    }
                }
            }
            .padding(20)
        }
        .navigationTitle("Photos")
        .toolbar {
            ToolbarItem {
                Button { showFolders = true } label: { Label("Back up folders", systemImage: "externaldrive.badge.timemachine") }
                    .help("Copy folders from this Mac into Drive")
            }
        }
        .sheet(isPresented: $showFolders) { BackupFoldersView().environmentObject(store) }
    }

    @ViewBuilder private func summary(_ list: [FileItem]) -> some View {
        let latest = list.filter { !$0.source.isEmpty }.max { ($0.created ?? .distantPast) < ($1.created ?? .distantPast) }
        let bytes = list.reduce(Int64(0)) { $0 + ($1.size ?? 0) }
        HStack(spacing: 14) {
            Image(systemName: "photo.stack").font(.title).foregroundStyle(.tint)
                .frame(width: 48, height: 48).background(.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 2) {
                Text(list.isEmpty ? "Photo backup" : "\(list.count) photos and videos" + (bytes > 0 ? " · \(Fmt.bytes(bytes))" : ""))
                    .font(.headline)
                if let latest, let when = latest.created {
                    Text("Last from \(latest.source): \(when.formatted(date: .abbreviated, time: .shortened))")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    Text("Your phone backs up camera photos here. Turn it on in Storm on the phone.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
        .padding(14)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 14))
    }
}

private struct PhotoTile: View {
    @EnvironmentObject var store: AppStore
    let file: FileItem
    @State private var image: NSImage?

    var body: some View {
        Color.secondary.opacity(0.12)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: file.isVideo ? "video" : "photo").foregroundStyle(.tertiary)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if file.isVideo {
                    Image(systemName: "play.fill").font(.caption).foregroundStyle(.white)
                        .padding(6).background(.black.opacity(0.55), in: Circle()).padding(6)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { store.open(file) }
            .help(file.name)
            .contextMenu {
                Button("Open") { store.open(file) }
                Button("Save a copy…") { store.saveCopy(of: file) }
                let pinned = store.extras.isPinned(file)
                Button(pinned ? "Don't keep on this Mac" : "Keep on this Mac") { store.extras.setPinned(file, !pinned) }
                Divider()
                Button("Delete", role: .destructive) { store.delete(file) }
            }
            .task(id: file.id + file.file) {
                image = store.extras.cachedThumb(file)
                if image == nil { image = await store.extras.thumbnail(for: file) }
            }
    }
}

/// The Mac's side of backup: folders copied into Drive under "Mac backup".
struct BackupFoldersView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let extras = store.extras
        VStack(alignment: .leading, spacing: 14) {
            Text("Back up folders").font(.title2.weight(.semibold))
            Text("Files in these folders are copied into Drive under “Mac backup” every 15 minutes, so your phone can reach them. Changed files are uploaded again; nothing is deleted from Drive when you delete it here.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

            List {
                ForEach(extras.backupFolders) { folder in
                    HStack {
                        Image(systemName: "folder.fill").foregroundStyle(.tint)
                        VStack(alignment: .leading) {
                            Text(folder.name)
                            Text(folder.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        Button { extras.removeBackupFolder(folder) } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).help("Stop backing up this folder (files in Drive stay)")
                    }
                }
            }
            .frame(minHeight: 140)
            .overlay {
                if extras.backupFolders.isEmpty { Text("No folders yet").foregroundStyle(.secondary) }
            }

            HStack {
                if extras.backupRunning { ProgressView().controlSize(.small) }
                Text(statusLine(extras)).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                Spacer()
            }

            HStack {
                Button("Add folder…") { extras.addBackupFolder() }
                Button("Back up now") { Task { await extras.runBackup() } }
                    .disabled(extras.backupFolders.isEmpty || extras.backupRunning)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520, height: 420)
    }

    private func statusLine(_ e: DriveExtras) -> String {
        var parts: [String] = []
        if !e.backupMessage.isEmpty { parts.append(e.backupMessage) }
        if !e.backupRunning, let last = e.lastBackup { parts.append("Last check \(last.formatted(date: .omitted, time: .shortened))") }
        return parts.joined(separator: " · ")
    }
}
