import SwiftUI
import AppKit

struct ModuleExportView: View {
    @Environment(AppModel.self) private var app
    @State private var exporter: ModuleExporter?
    @State private var options = ModuleOptions()
    @State private var filter = ""
    @State private var files: [ModuleFile] = []
    @State private var previewFile: String?
    @State private var building = false
    @State private var lastExport: (URL, ModuleExporter.WriteResult)?

    var body: some View {
        Group {
            if let exporter {
                SplitPane(.leading, key: "module.settings", defaultWidth: 460, minWidth: 400, maxWidth: 640, mainMinWidth: 440) {
                    output(exporter).frame(maxHeight: .infinity, alignment: .top)
                } side: {
                    settings(exporter).frame(maxHeight: .infinity, alignment: .top)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("Module Export")
        .navigationSubtitle("Turn your content into a drop-in AzerothCore module")
        .task {
            guard exporter == nil else { return }
            loadOptions()
            let e = ModuleExporter(app: app)
            exporter = e
            await e.scan()
        }
    }

    // MARK: Settings & selection

    private func settings(_ e: ModuleExporter) -> some View {
        VStack(spacing: 0) {
            Form {
                Section("Module") {
                    TextField("Folder name", text: $options.name)
                    if !ModuleExporter.isValidName(options.name) {
                        Text("Use lowercase letters, digits and dashes, starting with “mod-” (e.g. mod-my-world).")
                            .font(.caption).foregroundStyle(.red)
                    }
                    TextField("Author", text: $options.author)
                    TextField("Description", text: $options.description)
                }
                Section("Include") {
                    Toggle("Spawns of exported creatures & objects", isOn: $options.includeSpawns)
                    Toggle("Spawns I placed for stock creatures & objects (\(e.placedStockSpawns.creatures + e.placedStockSpawns.objects))", isOn: $options.includePlacedStockSpawns)
                        .disabled(!options.includeSpawns)
                    Toggle("Waypoint paths used by exported content", isOn: $options.includePaths)
                }
            }
            .formStyle(.grouped)
            .frame(height: 330)
            .onChange(of: options.name) { saveOptions() }
            .onChange(of: options.author) { saveOptions() }
            .onChange(of: options.description) { saveOptions() }

            Divider()
            HStack {
                Text("Content").wowHeadline()
                Text("\(e.selected.count) of \(e.candidates.count) selected").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("All") { e.selected = Set(e.candidates.map(\.id)) }.controlSize(.small)
                Button("None") { e.selected = [] }.controlSize(.small)
                Button { Task { await e.scan() } } label: { Image(systemName: "arrow.clockwise") }.controlSize(.small).help("Rescan")
            }
            .padding(.horizontal, 12).padding(.top, 10)
            TextField("Filter", text: $filter).textFieldStyle(.roundedBorder).padding(.horizontal, 12).padding(.vertical, 6)
            if e.isScanning {
                ProgressView("Scanning…").frame(maxHeight: .infinity)
            } else if e.candidates.isEmpty {
                EmptyStateView(symbol: "shippingbox", title: "No custom content found",
                               message: "Records at or above your custom ID ranges (Settings → Custom IDs) appear here, plus stock records you edited in this app.")
            } else {
                List {
                    ForEach(EntityKind.allCases) { kind in
                        let items = e.candidates.filter { $0.kind == kind && (filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter) || String($0.entry) == filter) }
                        if !items.isEmpty {
                            Section {
                                ForEach(items) { c in candidateRow(e, c) }
                            } header: {
                                Label(kind.title, systemImage: kind.icon)
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    private func candidateRow(_ e: ModuleExporter, _ c: ModuleCandidate) -> some View {
        Toggle(isOn: Binding(get: { e.selected.contains(c.id) },
                             set: { if $0 { e.selected.insert(c.id) } else { e.selected.remove(c.id) } })) {
            HStack(spacing: 6) {
                Text(verbatim: "\(c.entry)").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
                Text(c.name.isEmpty ? "Unnamed" : c.name).lineLimit(1)
                if !c.isCustom {
                    Badge(text: "stock edit", color: .orange)
                        .help("A stock record you changed. Including it makes the module override AzerothCore's version of this record.")
                }
                Spacer()
                if c.spawns > 0 { Text("\(c.spawns) spawn\(c.spawns == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary) }
            }
        }
        .toggleStyle(.checkbox)
    }

    // MARK: Output

    private func output(_ e: ModuleExporter) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Image(systemName: "shippingbox.fill").foregroundStyle(.brown).font(.title2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(options.name).font(.title3.weight(.semibold))
                    Text("modules/\(options.name)/").font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    Task { await build(e) }
                } label: { Label("Build Preview", systemImage: "hammer") }
                .disabled(building || e.selected.isEmpty || !ModuleExporter.isValidName(options.name))
                Button {
                    Task { await export(e) }
                } label: { Label("Export to Folder…", systemImage: "square.and.arrow.up") }
                .buttonStyle(WowButtonStyle())
                .disabled(building || e.selected.isEmpty || !ModuleExporter.isValidName(options.name))
            }
            .padding(14)

            if building {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: e.progress)
                    Text(e.progressText).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .padding(.horizontal, 14).padding(.bottom, 10)
            }
            if let (url, r) = lastExport { exportResult(url, r) }
            Divider()

            if files.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    Text("What you get").wowHeadline()
                    tree
                    Text("Installing: copy the folder into **azerothcore-wotlk/modules/**, rebuild (Docker: `docker compose up -d --build`), and the database updater applies the SQL on the next start.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Text("Shared stock data — stock loot tables, gossip menus, trainers and paths — is referenced but never copied, so the module won't override AzerothCore's own updates.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .padding(16)
                Spacer()
            } else {
                HSplitView {
                    List(files, selection: $previewFile) { f in
                        HStack {
                            Image(systemName: f.path.hasSuffix(".sql") ? "cylinder.split.1x2" : (f.path.hasSuffix(".cpp") ? "chevron.left.forwardslash.chevron.right" : "doc.text"))
                                .foregroundStyle(.secondary).frame(width: 18)
                            VStack(alignment: .leading, spacing: 1) {
                                Text((f.path as NSString).lastPathComponent).lineLimit(1)
                                Text("\(f.lineCount) lines · \(ByteCountFormatter.string(fromByteCount: Int64(f.content.utf8.count), countStyle: .file))")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        .tag(f.path)
                    }
                    .listStyle(.inset)
                    .frame(minWidth: 230, idealWidth: 260)
                    Group {
                        if let f = files.first(where: { $0.path == previewFile }) {
                            SQLTextView(text: f.content.count > 200_000 ? String(f.content.prefix(200_000)) + "\n-- … truncated in preview" : f.content)
                                .padding(10)
                        } else {
                            EmptyStateView(symbol: "doc.text.magnifyingglass", title: "Select a file", message: "Preview the generated SQL and scaffold files.")
                        }
                    }
                    .frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    private var tree: some View {
        let n = options.name
        let lines = [
            ("folder", "\(n)/"),
            ("doc.text", "  README.md — contents & install steps"),
            ("folder", "  data/sql/db-world/"),
            ("cylinder.split.1x2", "    \(n)_1_items.sql … \(n)_6_paths.sql"),
            ("folder", "  src/"),
            ("chevron.left.forwardslash.chevron.right", "    \(ModuleExporter.loaderName(n))_loader.cpp — required stub"),
            ("folder", "  conf/"),
        ]
        return VStack(alignment: .leading, spacing: 4) {
            ForEach(lines, id: \.1) { icon, text in
                Label(text, systemImage: icon).font(.system(.callout, design: .monospaced))
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.5)))
    }

    private func exportResult(_ url: URL, _ r: ModuleExporter.WriteResult) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.title3)
            VStack(alignment: .leading, spacing: 3) {
                Text("Exported to \(url.path)").font(.callout).textSelection(.enabled)
                Text("\(r.written.count) file(s) written" + (r.kept.isEmpty ? "" : ", \(r.kept.count) kept (your edits)") + (r.removed.isEmpty ? "" : ", \(r.removed.count) stale removed"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }.controlSize(.small)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.green.opacity(0.08)))
        .padding(.horizontal, 14).padding(.bottom, 10)
    }

    // MARK: Actions

    private func build(_ e: ModuleExporter) async {
        building = true; defer { building = false }
        do {
            files = try await e.build(options)
            previewFile = files.first { $0.path.hasSuffix(".sql") }?.path ?? files.first?.path
        } catch { app.show(.error, error.localizedDescription) }
    }

    private func export(_ e: ModuleExporter) async {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        panel.message = "Choose your AzerothCore “modules” folder (a folder named \(options.name) is created inside), or an existing \(options.name) folder to update it."
        guard panel.runModal() == .OK, let chosen = panel.url else { return }
        let target = chosen.lastPathComponent == options.name ? chosen : chosen.appendingPathComponent(options.name)
        building = true; defer { building = false }
        do {
            files = try await e.build(options)
            previewFile = files.first { $0.path.hasSuffix(".sql") }?.path
            let r = try e.write(files, to: target, moduleName: options.name)
            lastExport = (target, r)
            app.journal.add(ChangeEntry(title: "Exported module \(options.name) (\(e.selected.count) records)", sql: "-- Written to \(target.path)", database: app.activeProfile.worldDatabase))
            app.show(.success, "Module exported to \(target.lastPathComponent)")
        } catch {
            app.show(.error, error.localizedDescription)
        }
    }

    private func loadOptions() {
        let d = UserDefaults.standard
        if let n = d.string(forKey: "module.name") { options.name = n }
        if let a = d.string(forKey: "module.author") { options.author = a }
        if let s = d.string(forKey: "module.description") { options.description = s }
    }

    private func saveOptions() {
        let d = UserDefaults.standard
        d.set(options.name, forKey: "module.name")
        d.set(options.author, forKey: "module.author")
        d.set(options.description, forKey: "module.description")
    }
}
