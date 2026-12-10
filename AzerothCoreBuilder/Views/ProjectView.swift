import SwiftUI

/// Project mode: your work as a folder with git history, and deploying changes to another server (test → live).
struct ProjectView: View {
    @Environment(AppModel.self) private var app
    @State private var folder: URL?
    @State private var isRepo = false
    @State private var log: [(hash: String, date: String, message: String)] = []
    @State private var selectedCommit: String?
    @State private var commitDetail = ""
    @State private var status = ""
    @State private var message = ""
    @State private var busy = false
    @AppStorage("project.moduleName") private var moduleName = "mod-my-world"
    @AppStorage("project.author") private var author = "AzerothCore Builder"
    // Deploy
    @State private var target: UUID?
    @State private var targetPassword = ""
    @State private var confirmDeploy = false
    @State private var deployResult: String?

    static let bookmarkKey = "project.bookmark"

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Project").font(Wow.font(26)).foregroundStyle(Wow.gold)
                Text("Keep everything you make in a folder with a history (git): every saved change as SQL, a server module, and the client patch. Snapshots let you see what changed and when; Deploy sends your changes to another server — for example from a test server to the live one.")
                    .foregroundStyle(Wow.cream).fixedSize(horizontal: false, vertical: true)
                folderSection
                if folder != nil {
                    snapshotSection
                    historySection
                }
                deploySection
                if !status.isEmpty { Text(status).font(.callout).foregroundStyle(Wow.muted).textSelection(.enabled) }
            }
            .padding(24)
            .frame(maxWidth: 900, alignment: .leading)
        }
        .task { restore(); await refresh() }
        .confirmationDialog("Deploy to \(targetProfile?.name ?? "")?", isPresented: $confirmDeploy) {
            Button("Deploy \(pending.count) Change\(pending.count == 1 ? "" : "s")", role: .destructive) { Task { await deploy() } }
        } message: {
            Text("Runs your changes on \(targetProfile.map { "\($0.host):\($0.port) / \($0.worldDatabase)" } ?? ""). Restart that server afterwards.")
        }
    }

    // MARK: Folder

    private var folderSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            label("FOLDER")
            HStack {
                if let folder {
                    Image(systemName: "folder.fill").foregroundStyle(Wow.goldSoft)
                    Text(folder.path).foregroundStyle(Wow.cream).lineLimit(1).truncationMode(.middle)
                    if !isRepo { Badge(text: "NO HISTORY YET", color: .orange) }
                } else {
                    Text("No project folder yet.").foregroundStyle(Wow.muted)
                }
                Spacer()
                Button(folder == nil ? "Choose Folder…" : "Change…") { choose() }.buttonStyle(WowSecondaryButtonStyle())
                if let folder { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }.buttonStyle(WowSecondaryButtonStyle()) }
            }
            HStack(spacing: 14) {
                HStack(spacing: 4) { Text("Module name").foregroundStyle(Wow.muted); TextField("", text: $moduleName).textFieldStyle(.roundedBorder).frame(width: 180) }
                HStack(spacing: 4) { Text("Author").foregroundStyle(Wow.muted); TextField("", text: $author).textFieldStyle(.roundedBorder).frame(width: 180) }
            }
            .font(.callout)
            if Git.executable == nil {
                Label("Git isn't installed — snapshots need it. Install the Xcode Command Line Tools (run xcode-select --install in Terminal). Exporting files and Deploy work without it.",
                      systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Snapshot

    private var snapshotSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            label("SNAPSHOT")
            HStack {
                TextField("What did you change? (e.g. \"Darkmoon Faire rework\")", text: $message).textFieldStyle(.roundedBorder)
                    .onSubmit { Task { await snapshot() } }
                Button { Task { await snapshot() } } label: { Label("Save Snapshot", systemImage: "camera.on.rectangle") }
                    .buttonStyle(WowButtonStyle()).disabled(busy)
                if busy { ProgressView().controlSize(.small) }
            }
            Text("Writes the current state into the folder and records it in the history.").font(.caption).foregroundStyle(Wow.muted)
        }
    }

    private var historySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            label("HISTORY")
            if log.isEmpty { Text("No snapshots yet.").foregroundStyle(Wow.muted) }
            ForEach(log, id: \.hash) { c in
                VStack(alignment: .leading, spacing: 4) {
                    Button {
                        selectedCommit = selectedCommit == c.hash ? nil : c.hash
                        Task { await loadDetail() }
                    } label: {
                        HStack {
                            Image(systemName: selectedCommit == c.hash ? "chevron.down" : "chevron.right").font(.caption).foregroundStyle(Wow.muted).frame(width: 12)
                            Text(c.message).foregroundStyle(Wow.cream)
                            Spacer()
                            Text(c.date).font(.caption).foregroundStyle(Wow.muted)
                            Text(c.hash).font(.caption.monospaced()).foregroundStyle(Wow.muted)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if selectedCommit == c.hash {
                        Text(commitDetail).font(.caption.monospaced()).foregroundStyle(Wow.cream.opacity(0.85)).textSelection(.enabled)
                            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 6).fill(.black.opacity(0.3)))
                    }
                }
            }
        }
    }

    // MARK: Deploy

    private var targetProfile: ConnectionProfile? { app.profiles.first { $0.id == target } }
    private var pending: [DeployLog.Step] {
        guard let t = target, let db = app.db else { return [] }
        return DeployLog.pending(app.journal, profile: t, database: db.worldName)
    }

    private var deploySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            label("DEPLOY TO ANOTHER SERVER")
            let others = app.profiles.filter { $0.id != app.activeProfile.id }
            if others.isEmpty {
                Text("Add a second connection (for example your live server) in Settings → Connections; then you can send your changes there.")
                    .font(.callout).foregroundStyle(Wow.muted).fixedSize(horizontal: false, vertical: true)
            } else {
                HStack {
                    Picker("Server", selection: $target) {
                        Text("Choose…").tag(UUID?.none)
                        ForEach(others) { p in Text("\(p.name) (\(p.host):\(String(p.port)) / \(p.worldDatabase))").tag(UUID?.some(p.id)) }
                    }
                    .fixedSize()
                    SecureField("Its password", text: $targetPassword).textFieldStyle(.roundedBorder).frame(width: 160)
                }
                if target != nil {
                    let p = pending
                    if p.isEmpty {
                        Label("Up to date — nothing to send.", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                    } else {
                        Text("\(p.count) change\(p.count == 1 ? "" : "s") not sent yet:").foregroundStyle(Wow.cream)
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(p.prefix(12)) { s in Text("• " + s.title).font(.callout).foregroundStyle(Wow.cream.opacity(0.85)) }
                            if p.count > 12 { Text("… and \(p.count - 12) more").font(.callout).foregroundStyle(Wow.muted) }
                        }
                        HStack {
                            Button { confirmDeploy = true } label: { Label("Deploy…", systemImage: "arrow.up.forward.app") }
                                .buttonStyle(WowButtonStyle()).disabled(busy)
                            Button("Mark as Sent") { DeployLog.mark(p.map(\.id), profile: target!); deployResult = "Marked \(p.count) as already on that server." }
                                .buttonStyle(WowSecondaryButtonStyle())
                                .help("For changes you already put on that server another way")
                        }
                    }
                }
                if let deployResult { Text(deployResult).font(.callout).foregroundStyle(Wow.cream).textSelection(.enabled) }
                Text("Changes are sent in the order you made them, each in its own transaction; it stops at the first one that fails. Client patch changes still need the patch rebuilt and shared.")
                    .font(.caption).foregroundStyle(Wow.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func label(_ t: String) -> some View { Text(t).font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim) }

    // MARK: Actions

    private func restore() {
        guard folder == nil, let d = UserDefaults.standard.data(forKey: Self.bookmarkKey) else { return }
        var stale = false
        if let url = try? URL(resolvingBookmarkData: d, options: .withSecurityScope, bookmarkDataIsStale: &stale) {
            _ = url.startAccessingSecurityScopedResource()
            folder = url
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.message = "Choose (or create) a folder for your project"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let d = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(d, forKey: Self.bookmarkKey)
        }
        folder?.stopAccessingSecurityScopedResource()
        _ = url.startAccessingSecurityScopedResource()
        folder = url
        Task { await refresh() }
    }

    func refresh() async {
        guard let folder else { return }
        isRepo = FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path)
        guard isRepo, Git.executable != nil else { log = []; return }
        let out = (try? await Git(folder: folder).run(["log", "--pretty=format:%h\t%ad\t%s", "--date=format:%Y-%m-%d %H:%M", "-n", "100"])) ?? ""
        log = out.split(separator: "\n").compactMap { l in
            let p = l.split(separator: "\t", maxSplits: 2).map(String.init)
            return p.count == 3 ? (p[0], p[1], p[2]) : nil
        }
    }

    private func loadDetail() async {
        guard let folder, let h = selectedCommit else { return }
        commitDetail = "…"
        commitDetail = (try? await Git(folder: folder).run(["show", "--stat", "--format=%an, %ad%n", "--date=format:%Y-%m-%d %H:%M", h])) ?? ""
    }

    func snapshot() async {
        guard let folder else { return }
        busy = true; defer { busy = false }
        do {
            let n = try await ProjectRepo.export(app: app, to: folder, moduleName: moduleName)
            guard Git.executable != nil else { status = "Wrote \(n) file\(n == 1 ? "" : "s"). Install git for a history."; return }
            let git = Git(folder: folder)
            if !FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path) { try await git.run(["init", "-q", "-b", "main"]) }
            try await git.run(["add", "-A"])
            let changed = try await git.run(["status", "--porcelain"])
            if changed.isEmpty { status = "Nothing changed since the last snapshot."; return }
            let msg = message.isEmpty ? "Snapshot \(Date().formatted(date: .abbreviated, time: .shortened))" : message
            try await git.run(["commit", "-q", "-m", msg], author: author)
            message = ""
            status = "Saved snapshot: \(msg) (\(changed.split(separator: "\n").count) files changed)."
            await refresh()
        } catch { status = error.localizedDescription }
    }

    func deploy() async {
        guard let p = targetProfile else { return }
        busy = true; defer { busy = false }
        let steps = pending
        let conn = MySQLConnection(config: .init(host: p.host, port: p.port, user: p.user, password: targetPassword, database: p.worldDatabase))
        do {
            try await conn.open()
            let db = WorldDatabase(connection: conn, worldName: p.worldDatabase, charactersName: p.charactersDatabase)
            var sent: [String] = []
            var failure: String?
            for s in steps {
                do {
                    try await db.transaction(s.statements, captureUndo: false)
                    sent.append(s.id)
                } catch {
                    failure = "Sent \(sent.count) of \(steps.count). Stopped at \"\(s.title)\": \(error.localizedDescription)"
                    break
                }
            }
            DeployLog.mark(sent, profile: p.id)
            await conn.close()
            if let failure { deployResult = failure; return }
            deployResult = "Sent \(sent.count) change\(sent.count == 1 ? "" : "s") to \(p.name). Restart that server to load them."
            app.show(.success, "Deployed to \(p.name)")
        } catch {
            deployResult = "Couldn't connect to \(p.name): \(error.localizedDescription)"
        }
    }
}
