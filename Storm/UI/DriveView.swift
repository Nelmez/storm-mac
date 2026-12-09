import SwiftUI
import UniformTypeIdentifiers
import AppKit

struct DriveView: View {
    @EnvironmentObject var store: AppStore
    @State private var path = "/"
    @State private var selection: Set<String> = []
    @State private var newFolderName = ""
    @State private var showNewFolder = false
    @State private var renaming: FileItem?
    @State private var renameText = ""
    @State private var dropTargeted = false

    var body: some View {
        let folders = store.subfolders(of: path)
        let files = store.files(in: path)

        VStack(spacing: 0) {
            breadcrumb
            Divider()
            List(selection: $selection) {
                ForEach(folders, id: \.self) { folder in
                    Label((folder as NSString).lastPathComponent, systemImage: "folder.fill")
                        .foregroundStyle(.primary)
                        .onTapGesture(count: 2) { path = folder; selection = [] }
                        .contextMenu {
                            Button("Open") { path = folder }
                            let pinned = store.extras.isFolderPinned(folder)
                            Button(pinned ? "Don't keep on this Mac" : "Keep on this Mac") { store.extras.setFolderPinned(folder, !pinned) }
                        }
                }
                ForEach(files) { file in
                    FileRow(file: file)
                        .tag(file.id)
                        .onTapGesture(count: 2) { store.open(file) }
                        .contextMenu {
                            Button("Open") { store.open(file) }
                            Button("Save a copy…") { store.saveCopy(of: file) }
                            let pinned = store.extras.isPinned(file)
                            Button(pinned ? "Don't keep on this Mac" : "Keep on this Mac") { store.extras.setPinned(file, !pinned) }
                            Button("Rename…") { renameText = file.name; renaming = file }
                            Menu("Move to") {
                                ForEach(store.allFolderPaths.sorted(), id: \.self) { target in
                                    Button(target) { var f = file; f.folderPath = target; store.save(f) }
                                        .disabled(target == file.folderPath)
                                }
                            }
                            Divider()
                            Button("Delete", role: .destructive) { store.delete(file) }
                        }
                }
            }
            .overlay {
                if folders.isEmpty && files.isEmpty {
                    ContentUnavailableView("Empty folder", systemImage: "tray", description: Text("Drop files here or use Upload."))
                }
            }
            .overlay {
                if dropTargeted { RoundedRectangle(cornerRadius: 8).stroke(Color.accentColor, lineWidth: 3).padding(4) }
            }
            .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
                let target = path
                for provider in providers {
                    _ = provider.loadObject(ofClass: URL.self) { url, _ in
                        guard let url else { return }
                        Task { @MainActor in store.importFile(from: url, into: target) }
                    }
                }
                return true
            }
        }
        .stormListBackground()
        .navigationTitle("Drive")
        .toolbar {
            ToolbarItemGroup {
                Button { showNewFolder = true } label: { Label("New folder", systemImage: "folder.badge.plus") }
                Button { pickFiles() } label: { Label("Upload", systemImage: "square.and.arrow.up") }
                if path != "/" {
                    let pinned = store.extras.isFolderPinned(path)
                    Button { store.extras.setFolderPinned(path, !pinned) } label: {
                        Label(pinned ? "Don't keep on this Mac" : "Keep on this Mac", systemImage: pinned ? "pin.slash" : "pin")
                    }
                    .help(pinned ? "Stop keeping this folder's files on this Mac" : "Keep every file in this folder on this Mac, even offline")
                }
            }
        }
        .alert("New folder", isPresented: $showNewFolder) {
            TextField("Name", text: $newFolderName)
            Button("Create") { store.createFolder(named: newFolderName, in: path); newFolderName = "" }
            Button("Cancel", role: .cancel) { newFolderName = "" }
        }
        .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameText)
            Button("Rename") {
                if var f = renaming, !renameText.trimmingCharacters(in: .whitespaces).isEmpty {
                    f.name = renameText
                    store.save(f)
                }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
    }

    private var breadcrumb: some View {
        HStack(spacing: 4) {
            ForEach(AppStore.ancestors(of: path), id: \.self) { crumb in
                if crumb != "/" { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary) }
                Button(crumb == "/" ? "Drive" : (crumb as NSString).lastPathComponent) { path = crumb; selection = [] }
                    .buttonStyle(.plain)
                    .fontWeight(crumb == path ? .semibold : .regular)
            }
            Spacer()
        }
        .padding(10)
    }

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        if panel.runModal() == .OK {
            panel.urls.forEach { store.importFile(from: $0, into: path) }
        }
    }
}

private struct FileRow: View {
    @EnvironmentObject var store: AppStore
    let file: FileItem

    var body: some View {
        HStack {
            Image(nsImage: NSWorkspace.shared.icon(for: UTType(filenameExtension: (file.name as NSString).pathExtension) ?? .data))
                .resizable().frame(width: 20, height: 20)
            Text(file.name)
            Spacer()
            if store.downloading.contains(file.id) || store.extras.downloadingPins.contains(file.id) {
                ProgressView().controlSize(.small)
            } else if store.pendingUploadIDs.contains(file.id) {
                Image(systemName: "icloud.and.arrow.up").foregroundStyle(.secondary).help("Waiting to upload")
            } else if let url = store.localURL(for: file) {
                if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize {
                    Text(Fmt.bytes(Int64(size))).font(.caption).foregroundStyle(.secondary)
                }
                if store.extras.isPinned(file) {
                    Image(systemName: "pin.circle.fill").foregroundStyle(.green).help("Kept on this Mac")
                } else {
                    Image(systemName: "checkmark.circle").foregroundStyle(.secondary).help("On this Mac")
                }
            } else {
                Image(systemName: "icloud").foregroundStyle(.secondary).help("On the server; opens after a download")
            }
        }
    }
}
