import SwiftUI
import UniformTypeIdentifiers

/// Custom icons and item looks, built into an MPQ patch for players' clients.
struct ClientPatchView: View {
    @Environment(AppModel.self) private var app
    @State private var selected: UUID?
    /// Look to open first (tests / links)
    var initial: UUID? = nil
    @State private var newLook = false
    @State private var busy = false
    @State private var status: String?

    private var patch: ClientPatch { app.clientPatch }

    var body: some View {
        SplitPane(.leading, key: "patch.list", defaultWidth: 330, minWidth: 280, maxWidth: 480) {
            if let i = patch.project.looks.firstIndex(where: { $0.id == selected }) {
                LookEditor(lookIndex: i).id(patch.project.looks[i].id)
            } else {
                intro
            }
        } side: {
            sidebar
        }
        .onAppear { syncIcons(); if selected == nil { selected = initial } }
        .sheet(isPresented: $newLook) {
            DisplayPicker(catalog: .item, current: 0) { base in
                let maxID = app.client.map { patch.maxDisplayID(chain: $0) } ?? 0
                let look = CustomLook(displayID: patch.nextDisplayID(existingMax: maxID), baseDisplayID: Int(base),
                                      label: "New look \(patch.project.looks.count + 1)")
                patch.project.looks.append(look)
                patch.save()
                selected = look.id
            }
        }
    }

    private var intro: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Client Patch").font(Wow.font(24)).foregroundStyle(Wow.gold)
                Text("New icons and new looks for items need files in the players' game client. This page makes them: add icons from your own images, create item looks by copying an existing look with another icon and recoloured or replaced textures, then build a patch file (\(patch.project.patchName)) that players copy into their World of Warcraft Data folder.")
                    .foregroundStyle(Wow.cream).fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 6) {
                    step("1", "Import icons (PNG or JPG, any size; they become 64 × 64).")
                    step("2", "New Look: pick an existing look to start from, then change its icon and textures.")
                    step("3", "Use on Item: give an item the new look (sets its Display ID).")
                    step("4", "Install in My Client to try it, then Build Patch… to share it with players.")
                }
                Text("New 3D models aren't supported yet — looks reuse existing models with new textures and icons. The server doesn't need the patch for item looks.")
                    .font(.callout).foregroundStyle(Wow.muted).fixedSize(horizontal: false, vertical: true)
                if let chain = app.client {
                    let others = patch.otherPatches(chain: chain)
                    if !others.isEmpty {
                        Label("Your client already has custom patches that change item looks (\(others.joined(separator: ", "))). This patch includes their looks too, so players need both — and rebuild this patch whenever those change.",
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    }
                }
                buildButtons
                versionSection
                if let status { Text(status).font(.callout).foregroundStyle(Wow.cream).textSelection(.enabled) }
            }
            .padding(24)
            .frame(maxWidth: 760, alignment: .leading)
        }
    }

    private var versionSection: some View {
        @Bindable var p = app.clientPatch
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("VERSIONS").font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
                Spacer()
                Button { exportNotes() } label: { Label("Players' Notes…", systemImage: "doc.text") }
                    .buttonStyle(WowSecondaryButtonStyle()).controlSize(.small)
                    .disabled((patch.project.history ?? []).isEmpty)
                    .help("A \"what's new\" text for players, with every version")
            }
            if patch.hasUnbuiltChanges {
                Label(patch.version == 0 ? "Not built yet — players don't have any of this." : "Changed since version \(patch.version) — players with the old patch won't see the new things until you build and share it again.",
                      systemImage: "exclamationmark.arrow.circlepath")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                Text("What's new in version \(patch.version + 1) (for players)").font(.caption).foregroundStyle(Wow.muted)
                TextEditor(text: Binding(get: { p.project.draftNotes ?? "" }, set: { p.project.draftNotes = $0 }))
                    .font(.body).frame(height: 70).scrollContentBackground(.hidden)
                    .padding(4).background(RoundedRectangle(cornerRadius: 6).fill(.black.opacity(0.3)))
                    .onDisappear { patch.save() }
            } else if patch.version > 0 {
                Label("Version \(patch.version) is up to date.", systemImage: "checkmark.seal.fill").font(.callout).foregroundStyle(.green)
            }
            ForEach((patch.project.history ?? []).reversed(), id: \.version) { v in
                VStack(alignment: .leading, spacing: 2) {
                    Text("Version \(v.version) · \(v.date.formatted(date: .abbreviated, time: .shortened))").foregroundStyle(Wow.cream)
                    if !v.notes.isEmpty { Text(v.notes).font(.callout).foregroundStyle(Wow.cream.opacity(0.85)) }
                    Text(v.summary).font(.caption).foregroundStyle(Wow.muted)
                }
            }
        }
    }

    private func exportNotes() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(patch.project.patchName) - what's new.md"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try Data(patch.playerNotes.utf8).write(to: url, options: .atomic); status = "Saved \(url.lastPathComponent)." } catch { status = error.localizedDescription }
    }

    /// Builds the archive with a version info file, and records the version.
    private func archive(_ b: ClientPatch.Built) async -> Data {
        let changed = patch.hasUnbuiltChanges
        var files = b.files
        let info = patch.infoFile(nextVersion: changed ? patch.version + 1 : patch.version, notes: patch.project.draftNotes ?? "")
        files.append((info.name, info.data))
        let list = files
        return await Task.detached { MPQWriter.archive(list) }.value
    }

    private func step(_ n: String, _ t: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(n).font(.caption.weight(.bold)).foregroundStyle(.black).frame(width: 20, height: 20).background(Circle().fill(Wow.goldSoft))
            Text(t).foregroundStyle(Wow.cream)
        }
    }

    private var buildButtons: some View {
        @Bindable var p = app.clientPatch
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Patch file name").foregroundStyle(Wow.muted)
                TextField("patch-A.MPQ", text: $p.project.patchName).textFieldStyle(.roundedBorder).frame(width: 160)
                    .onSubmit { patch.save() }
                    .help("patch-4 … patch-9 or patch-A … patch-Z: loaded after the game's own patches. Pick one no other custom patch uses.")
            }
            HStack(spacing: 8) {
                Button { Task { await install() } } label: { Label("Install in My Client", systemImage: "arrow.down.app") }
                    .buttonStyle(WowButtonStyle())
                    .disabled(app.client == nil || busy || patch.project.isEmpty)
                    .help("Writes the patch into your client's Data folder (restart the game to see it)")
                Button { Task { await export() } } label: { Label("Build Patch…", systemImage: "shippingbox") }
                    .disabled(app.client == nil || busy || patch.project.isEmpty)
                Button { Task { await exportServerDBC() } } label: { Label("Server DBC…", systemImage: "server.rack") }
                    .disabled(app.client == nil || busy || patch.project.looks.isEmpty)
                    .help("ItemDisplayInfo.dbc with the new looks, for the server's dbc folder (only needed if your server checks display IDs)")
                if busy { ProgressView().controlSize(.small) }
            }
            .buttonStyle(WowSecondaryButtonStyle())
        }
    }

    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("ICONS (\(patch.project.icons.count))").font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
                    Spacer()
                    Button { importIcons() } label: { Label("Import…", systemImage: "plus") }
                        .buttonStyle(WowSecondaryButtonStyle()).controlSize(.small)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 62), spacing: 8)], spacing: 8) {
                    ForEach(patch.project.icons) { icon in
                        VStack(spacing: 2) {
                            WowIconSlot(image: patch.image(icon.file), symbol: "photo", tint: .pink, size: 46)
                            Text(icon.name.replacingOccurrences(of: "ACB_", with: "")).font(.caption2).foregroundStyle(Wow.muted).lineLimit(1)
                        }
                        .help(icon.name)
                        .contextMenu {
                            Button("Copy Name") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(icon.name, forType: .string) }
                            Button("Remove", role: .destructive) {
                                patch.project.icons.removeAll { $0.id == icon.id }; patch.save(); syncIcons()
                            }
                        }
                    }
                }
                Divider()
                HStack {
                    Text("ITEM LOOKS (\(patch.project.looks.count))").font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
                    Spacer()
                    Button { newLook = true } label: { Label("New Look…", systemImage: "plus") }
                        .buttonStyle(WowSecondaryButtonStyle()).controlSize(.small)
                        .disabled(app.models == nil)
                }
                ForEach(patch.project.looks) { look in
                    Button { selected = look.id } label: {
                        HStack(spacing: 8) {
                            LookIcon(look: look, size: 30)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(look.label).foregroundStyle(selected == look.id ? Wow.gold : Wow.cream).lineLimit(1)
                                Text("Display \(String(look.displayID)) · from \(String(look.baseDisplayID))").font(.caption).foregroundStyle(Wow.muted)
                            }
                            Spacer()
                        }
                        .padding(4)
                        .background(RoundedRectangle(cornerRadius: 4).fill(selected == look.id ? Wow.red.opacity(0.35) : .clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Divider()
                Button { selected = nil } label: { Label("Build & Install", systemImage: "shippingbox") }
                    .buttonStyle(WowSecondaryButtonStyle())
                if patch.hasUnbuiltChanges {
                    Label("Changes not built yet", systemImage: "exclamationmark.arrow.circlepath").font(.caption).foregroundStyle(.orange)
                }
            }
            .padding(12)
        }
    }

    private func syncIcons() {
        var o: [String: NSImage] = [:]
        for i in patch.project.icons { if let img = patch.image(i.file) { o[i.name.lowercased()] = img } }
        app.icons.overrides = o
    }

    private func importIcons() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .tiff, .bmp, .heic]
        panel.allowsMultipleSelection = true
        panel.message = "Choose images for new icons (square images look best)"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { patch.importIcon(url) }
        syncIcons()
    }

    // MARK: Build

    private func built() async -> ClientPatch.Built? {
        guard let chain = app.client else { return nil }
        do { return try patch.build(chain: chain) } catch { status = error.localizedDescription; return nil }
    }

    private func install() async {
        guard let chain = app.client else { return }
        busy = true; defer { busy = false }
        guard let b = await built() else { return }
        let url = chain.folder.appendingPathComponent(patch.project.patchName)
        let data = await archive(b)
        do {
            try data.write(to: url, options: .atomic)
            patch.markBuilt(notes: patch.project.draftNotes ?? "")
            status = "Installed \(url.path) (\(ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)), \(b.files.count) files)." + (b.notes.isEmpty ? "" : "\n" + b.notes.joined(separator: "\n")) + "\nRestart the game to see it."
            app.show(.success, "Patch installed — restart the game")
            if let path = app.clientFolderPath { app.loadClient(URL(fileURLWithPath: path)) }
        } catch {
            status = "Couldn't write into the client folder: \(error.localizedDescription). Use Build Patch… and copy the file yourself."
        }
    }

    private func export() async {
        busy = true; defer { busy = false }
        guard let b = await built() else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = patch.project.patchName
        panel.message = "Players copy this file into World of Warcraft/Data"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let data = await archive(b)
        do {
            try data.write(to: url, options: .atomic)
            patch.markBuilt(notes: patch.project.draftNotes ?? "")
            status = "Saved \(url.lastPathComponent) (\(ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file))). Players copy it into World of Warcraft/Data and restart the game." + (b.notes.isEmpty ? "" : "\n" + b.notes.joined(separator: "\n"))
        } catch { status = error.localizedDescription }
    }

    private func exportServerDBC() async {
        busy = true; defer { busy = false }
        guard let b = await built() else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "ItemDisplayInfo.dbc"
        panel.message = "For the server's data/dbc folder"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try b.dbc.write(to: url, options: .atomic); status = "Saved \(url.path)." } catch { status = error.localizedDescription }
    }
}

/// The icon a look will have.
struct LookIcon: View {
    @Environment(AppModel.self) private var app
    let look: CustomLook
    var size: CGFloat = 36
    var body: some View {
        let name = look.icon.isEmpty ? (app.dbc.itemIcons[Int64(look.baseDisplayID)] ?? "") : look.icon
        WowIconSlot(image: app.icons.icon(name), symbol: "shield.lefthalf.filled", tint: .pink, size: size)
    }
}

// MARK: - Look editor

private struct LookEditor: View {
    @Environment(AppModel.self) private var app
    let lookIndex: Int
    @State private var preview: NSImage?
    @State private var previewNote: String?
    @State private var originals: [Int: NSImage] = [:]
    @State private var fields: [(Int, String)] = []
    @State private var recoloring: Int?
    @State private var pickBase = false
    @State private var pickItem = false
    @State private var iconName = ""

    private var patch: ClientPatch { app.clientPatch }
    private var look: CustomLook { patch.project.looks[lookIndex] }
    private func update(_ f: (inout CustomLook) -> Void) { f(&patch.project.looks[lookIndex]); patch.save() }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    LookIcon(look: look, size: 52)
                    VStack(alignment: .leading, spacing: 4) {
                        TextField("Name", text: Binding(get: { look.label }, set: { v in update { $0.label = v } }))
                            .font(Wow.font(20)).textFieldStyle(.plain).foregroundStyle(Wow.gold)
                        Text("Display ID \(String(look.displayID)) · copied from \(String(look.baseDisplayID))").font(.callout).foregroundStyle(Wow.muted)
                    }
                    Spacer()
                    Button { pickItem = true } label: { Label("Use on Item…", systemImage: "arrow.right.square") }.buttonStyle(WowButtonStyle())
                    Menu {
                        Button("Change Base Look…") { pickBase = true }
                        Button("Duplicate") {
                            var copy = look; copy.id = UUID(); copy.label += " copy"
                            copy.displayID = patch.nextDisplayID(existingMax: app.client.map { patch.maxDisplayID(chain: $0) } ?? 0)
                            patch.project.looks.append(copy); patch.save()
                        }
                        Divider()
                        Button("Delete Look", role: .destructive) { patch.project.looks.remove(at: lookIndex); patch.save() }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .fixedSize()
                }
                HStack(alignment: .top, spacing: 20) {
                    VStack(alignment: .leading, spacing: 16) {
                        iconSection
                        texturesSection
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    VStack(spacing: 6) {
                        if let preview {
                            Image(nsImage: preview).resizable().interpolation(.high).frame(width: 300, height: 300)
                                .background(RoundedRectangle(cornerRadius: 8).fill(.black.opacity(0.3)))
                        } else {
                            RoundedRectangle(cornerRadius: 8).fill(.black.opacity(0.3)).frame(width: 300, height: 300)
                                .overlay { if previewNote == nil { ProgressView() } }
                        }
                        Text(previewNote ?? "Preview, rendered from the patch files").font(.caption).foregroundStyle(Wow.muted)
                            .frame(width: 300).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(20)
        }
        .task(id: look) { await loadFields(); await renderPreview() }
        .sheet(isPresented: $pickBase) {
            DisplayPicker(catalog: .item, current: Int64(look.baseDisplayID)) { base in update { $0.baseDisplayID = Int(base); $0.textures = [:] } }
        }
        .sheet(isPresented: $pickItem) {
            EntityPickerSheet(kind: .item) { id in Task { await assign(to: id) } }
        }
        .sheet(item: Binding(get: { recoloring.map(FieldID.init) }, set: { recoloring = $0?.field })) { f in
            RecolorSheet(original: originalCG(f.field)) { img in
                if let file = patch.store(img, name: "look\(look.displayID)_\(f.field)") { update { $0.textures[String(f.field)] = file } }
            }
        }
    }

    private struct FieldID: Identifiable { let field: Int; var id: Int { field } }

    private var iconSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("ICON").font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
            HStack(spacing: 8) {
                Menu {
                    Button("Same as the base look") { update { $0.icon = "" } }
                    if !patch.project.icons.isEmpty {
                        Section("Your icons") {
                            ForEach(patch.project.icons) { i in Button(i.name) { update { $0.icon = i.name } } }
                        }
                    }
                } label: { Text(look.icon.isEmpty ? "Same as the base look" : look.icon) }
                .fixedSize()
                Text("or a game icon:").font(.caption).foregroundStyle(Wow.muted)
                TextField("INV_Sword_39", text: $iconName).textFieldStyle(.roundedBorder).frame(width: 170)
                    .onSubmit { if !iconName.isEmpty { update { $0.icon = iconName } } }
            }
        }
    }

    private var texturesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("TEXTURES").font(Wow.font(11)).tracking(1.2).foregroundStyle(Wow.goldDim)
            if fields.isEmpty { Text("This look has no textures to change (icon only).").font(.callout).foregroundStyle(Wow.muted) }
            ForEach(fields, id: \.0) { field, name in
                HStack(spacing: 10) {
                    thumb(originals[field])
                    Image(systemName: "arrow.right").foregroundStyle(Wow.muted)
                    thumb(look.textures[String(field)].flatMap { patch.image($0) } ?? originals[field])
                        .overlay(alignment: .topTrailing) { if look.textures[String(field)] != nil { Circle().fill(.orange).frame(width: 8, height: 8) } }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(ClientPatch.bodyRegions[field].map { $0.replacingOccurrences(of: "Texture", with: "") } ?? (field == 3 ? "Model texture" : "Second model texture"))
                            .foregroundStyle(Wow.cream)
                        Text(name).font(.caption.monospaced()).foregroundStyle(Wow.muted).lineLimit(1)
                        HStack(spacing: 6) {
                            Button("Recolor…") { recoloring = field }.disabled(originals[field] == nil)
                            Button("Replace…") { replace(field) }
                            if look.textures[String(field)] != nil { Button("Reset") { update { $0.textures[String(field)] = nil } } }
                        }
                        .buttonStyle(WowSecondaryButtonStyle()).controlSize(.small)
                    }
                }
            }
        }
    }

    private func thumb(_ img: NSImage?) -> some View {
        Group {
            if let img { Image(nsImage: img).resizable().interpolation(.high) } else { Color.black.opacity(0.3) }
        }
        .frame(width: 64, height: 64).clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Wow.goldDark))
    }

    private func originalCG(_ field: Int) -> CGImage? {
        originals[field]?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    private func replace(_ field: Int) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .tiff, .bmp]
        panel.message = "Image for this texture (it's scaled to the original texture's size)"
        guard panel.runModal() == .OK, let url = panel.url, let img = ClientPatch.cgImage(url),
              let file = patch.store(img, name: "look\(look.displayID)_\(field)") else { return }
        update { $0.textures[String(field)] = file }
    }

    private func loadFields() async {
        guard let chain = app.client, let raw = chain.read("DBFilesClient\\ItemDisplayInfo.dbc", excluding: patch.project.patchName),
              let dbc = try? DBCFile(data: raw), let r = dbc.row(id: UInt32(look.baseDisplayID)) else { return }
        var list: [(Int, String)] = []
        var imgs: [Int: NSImage] = [:]
        for f in [3, 4] + Array(15...22) {
            let name = dbc.string(r, f)
            guard !name.isEmpty else { continue }
            list.append((f, name))
            if let p = ClientPatch.texturePath(field: f, name: name, chain: chain), let d = chain.read(p), let cg = BLPImage.decode(d) {
                imgs[f] = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }
        }
        fields = list; originals = imgs
    }

    /// Builds the patch in memory and renders the new look with it, as the client would.
    private func renderPreview() async {
        guard let chain = app.client else { previewNote = "Add your client in Settings → Client Data"; return }
        preview = nil; previewNote = nil
        guard let built = try? patch.build(chain: chain) else { previewNote = "Couldn't build the preview"; return }
        var overlay: [String: Data] = [:]
        for f in built.files { overlay[f.name] = f.data }
        let lib = ModelLibrary(chain: chain.withOverlay(overlay))
        let id = Int64(look.displayID)
        // What kind of item it is: by where its model texture lives, else body armour
        let kind: ModelLibrary.Kind = {
            if let t = fields.first(where: { $0.0 == 3 }), let p = ClientPatch.texturePath(field: 3, name: t.1, chain: chain) {
                if p.contains("\\Shield\\") { return .item(inventoryType: 14) }
                if p.contains("\\Head\\") { return .armor(inventoryType: 1, race: 1, sex: 0) }
                if p.contains("\\Shoulder\\") { return .armor(inventoryType: 3, race: 1, sex: 0) }
                if p.contains("\\Cape\\") { return .armor(inventoryType: 16, race: 1, sex: 0) }
                return .item(inventoryType: 13)
            }
            let f = Set(fields.map(\.0))
            if f.isSubset(of: [20, 21]) { return .armor(inventoryType: 7, race: 1, sex: 0) }
            if f.isSubset(of: [22]) { return .armor(inventoryType: 8, race: 1, sex: 0) }
            if f.isSubset(of: [17]) { return .armor(inventoryType: 10, race: 1, sex: 0) }
            return .armor(inventoryType: 5, race: 1, sex: 0)
        }()
        let mesh = await Task.detached { try? lib.mesh(kind: kind, displayID: id) }.value
        if let mesh, let img = ModelScene.snapshot(mesh, size: CGSize(width: 600, height: 600)) {
            preview = img
        } else {
            previewNote = "No 3D preview for this kind of item — the icon and textures still go into the patch."
        }
    }

    private func assign(to item: Int64) async {
        guard item > 0, let db = app.db else { return }
        let sql = "UPDATE `item_template` SET `displayid` = \(look.displayID) WHERE `entry` = \(item);"
        do {
            try await db.transaction([sql])
            app.journal.add(ChangeEntry(title: "Item \(item) uses the look \(look.label) (\(look.displayID))", kind: .item, entityID: item, sql: sql, database: db.worldName))
            app.names.invalidate(.item, item)
            app.show(.success, "Item \(item) now uses \(look.label). Players need the client patch to see it.")
        } catch {
            app.show(.error, error.localizedDescription)
        }
    }
}

/// Hue / saturation / brightness of a texture, with a live preview.
struct RecolorSheet: View {
    @Environment(\.dismiss) private var dismiss
    let original: CGImage?
    let apply: (CGImage) -> Void
    @State private var hue = 0.0
    @State private var saturation = 1.0
    @State private var brightness = 1.0

    var body: some View {
        VStack(spacing: 14) {
            Text("Recolor Texture").font(Wow.font(20)).foregroundStyle(Wow.gold)
            if let original, let img = ClientPatch.recolor(original, hue: hue, saturation: saturation, brightness: brightness) {
                HStack(spacing: 16) {
                    Image(decorative: original, scale: 1).resizable().interpolation(.high).frame(width: 220, height: 220)
                    Image(systemName: "arrow.right").foregroundStyle(Wow.muted)
                    Image(decorative: img, scale: 1).resizable().interpolation(.high).frame(width: 220, height: 220)
                }
                Grid(alignment: .leading, verticalSpacing: 8) {
                    GridRow { Text("Hue"); Slider(value: $hue, in: -180...180); Text("\(Int(hue))°").monospacedDigit().frame(width: 50) }
                    GridRow { Text("Saturation"); Slider(value: $saturation, in: 0...2); Text(String(format: "%.0f %%", saturation * 100)).monospacedDigit().frame(width: 50) }
                    GridRow { Text("Brightness"); Slider(value: $brightness, in: 0.3...1.7); Text(String(format: "%.0f %%", brightness * 100)).monospacedDigit().frame(width: 50) }
                }
                HStack {
                    Button("Reset") { hue = 0; saturation = 1; brightness = 1 }
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Use This") { apply(img); dismiss() }.buttonStyle(WowButtonStyle()).keyboardShortcut(.defaultAction)
                }
                .buttonStyle(WowSecondaryButtonStyle())
            }
        }
        .padding(20)
        .frame(width: 560)
        .background(WowBackground())
    }
}
