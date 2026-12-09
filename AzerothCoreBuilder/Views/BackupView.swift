import SwiftUI

struct BackupView: View {
    @Environment(AppModel.self) private var app
    @State private var manager: BackupManager?
    @AppStorage("backup.world") private var doWorld = true
    @AppStorage("backup.characters") private var doCharacters = true
    @AppStorage("backup.auth") private var doAuth = false
    @AppStorage("backup.authName") private var authName = "acore_auth"
    @State private var restoreFile: BackupFile?

    var body: some View {
        Group {
            if let manager { content(manager) } else { ProgressView() }
        }
        .navigationTitle("Backups")
        .navigationSubtitle("Back up and restore your databases")
        .task { if manager == nil { manager = BackupManager(app: app) } }
        .sheet(item: $restoreFile) { f in
            if let manager { RestoreSheet(manager: manager, file: f) }
        }
    }

    private var databases: [String] {
        var d: [String] = []
        if doWorld { d.append(app.activeProfile.worldDatabase) }
        if doCharacters { d.append(app.activeProfile.charactersDatabase) }
        if doAuth, !authName.isEmpty { d.append(authName) }
        return d
    }

    private func content(_ m: BackupManager) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Folder
                HStack(spacing: 12) {
                    IconTile(symbol: "externaldrive.fill", color: .blue, size: 34)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Backup Folder").wowHeadline(15)
                        Text(m.folder?.path ?? "Not chosen yet").font(.callout).foregroundStyle(m.folder == nil ? .orange : .secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    if let f = m.folder { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([f]) } }
                    Button(m.folder == nil ? "Choose Folder…" : "Change…") { m.chooseFolder() }
                }
                .card()

                // Back up now
                VStack(alignment: .leading, spacing: 10) {
                    Text("Back Up Now").wowHeadline(15)
                    Text("Writes one .sql file per database — readable, and restorable here or with any MySQL client. The server can keep running.")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 18) {
                        Toggle("World (\(app.activeProfile.worldDatabase))", isOn: $doWorld)
                        Toggle("Characters (\(app.activeProfile.charactersDatabase))", isOn: $doCharacters)
                        Toggle("Accounts", isOn: $doAuth)
                        if doAuth { TextField("", text: $authName).textFieldStyle(.roundedBorder).frame(width: 130) }
                    }
                    .toggleStyle(.checkbox)
                    HStack {
                        Button(m.running ? "Working…" : "Back Up \(databases.count) Database\(databases.count == 1 ? "" : "s")") {
                            Task {
                                for db in databases {
                                    do { try await m.backup(db) } catch { m.lastError = "\(db): \(error.localizedDescription)"; break }
                                }
                                if m.lastError == nil { app.show(.success, "Backup finished") }
                            }
                        }
                        .buttonStyle(WowButtonStyle())
                        .disabled(m.running || m.folder == nil || databases.isEmpty)
                        if m.running {
                            ProgressView(value: m.progress).frame(width: 220)
                            Text(m.status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    if let e = m.lastError { Label(e, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.callout) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .card()

                // List
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Your Backups").wowHeadline(15)
                        Spacer()
                        Button("Restore from File…") {
                            let panel = NSOpenPanel()
                            panel.allowedContentTypes = [.init(filenameExtension: "sql")!]
                            panel.message = "Choose an SQL backup to restore (from this app or e.g. mysqldump)."
                            if panel.runModal() == .OK, let url = panel.url, let info = BackupManager.info(url) { restoreFile = info }
                        }
                        Button { m.refresh() } label: { Image(systemName: "arrow.clockwise") }
                    }
                    if m.backups.isEmpty {
                        Text(m.folder == nil ? "Choose a folder to start." : "No backups in this folder yet.").foregroundStyle(.secondary).padding(.vertical, 8)
                    }
                    ForEach(m.backups) { b in
                        HStack(spacing: 12) {
                            Image(systemName: "cylinder.split.1x2.fill").foregroundStyle(Wow.goldSoft).font(.title3)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(b.database).font(.body.weight(.semibold))
                                Text("\(b.created.formatted(date: .abbreviated, time: .shortened)) · \(ByteCountFormatter.string(fromByteCount: b.size, countStyle: .file))\(b.tables > 0 ? " · \(b.tables) tables · \(b.rows.formatted()) rows" : "")")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Restore…") { restoreFile = b }.disabled(m.running)
                            Menu {
                                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([b.url]) }
                                Divider()
                                Button("Move to Trash", role: .destructive) { m.trash(b) }
                            } label: { Image(systemName: "ellipsis.circle") }
                            .menuStyle(.borderlessButton).fixedSize()
                        }
                        .padding(.vertical, 4)
                        Divider()
                    }
                }
                .card()
            }
            .padding(20)
            .frame(maxWidth: 1000, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }
}

private struct RestoreSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let manager: BackupManager
    let file: BackupFile
    @State private var target = ""
    @State private var safety = true
    @State private var confirmText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                IconTile(symbol: "arrow.counterclockwise.circle.fill", color: .red, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Restore Backup").font(Wow.font(18)).foregroundStyle(Wow.gold)
                    Text(file.url.lastPathComponent).font(.caption).foregroundStyle(.secondary)
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("Into database").foregroundStyle(Wow.muted)
                    TextField("", text: $target).textFieldStyle(.roundedBorder).frame(width: 240)
                }
                GridRow {
                    Text("")
                    Toggle("Back up the current \(target.isEmpty ? "database" : target) first", isOn: $safety).toggleStyle(.checkbox)
                }
            }
            Label("Every table in the backup replaces the table of the same name in \(target.isEmpty ? "the database" : target). Stop the worldserver first — it keeps data in memory and would overwrite the restore or crash.",
                  systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange).font(.callout).fixedSize(horizontal: false, vertical: true)
            HStack {
                Text("Type the database name to confirm:").font(.callout)
                TextField(target, text: $confirmText).textFieldStyle(.roundedBorder).frame(width: 200)
            }
            if manager.running {
                ProgressView(value: manager.progress)
                Text(manager.status).font(.caption).foregroundStyle(.secondary)
            }
            if let e = manager.lastError { Text(e).foregroundStyle(.red).font(.callout) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(manager.running)
                Button(manager.running ? "Restoring…" : "Restore") {
                    Task {
                        do {
                            try await manager.restore(file.url, into: target, safetyBackup: safety)
                            app.show(.success, "\(target) restored from \(file.url.lastPathComponent)")
                            dismiss()
                        } catch {
                            manager.lastError = error.localizedDescription
                        }
                    }
                }
                .buttonStyle(WowButtonStyle())
                .disabled(manager.running || target.isEmpty || confirmText != target || (safety && manager.folder == nil))
            }
        }
        .padding(20)
        .frame(width: 560)
        .background(WowBackground())
        .onAppear { target = file.database; manager.lastError = nil }
    }
}
