import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            ServerSettings().tabItem { Label("Server", systemImage: "server.rack") }
            ClientDataSettings().tabItem { Label("Client Data", systemImage: "externaldrive.fill") }
            IDSettings().tabItem { Label("Custom IDs", systemImage: "number") }
        }
        .frame(width: 560, height: 460)
    }
}

private struct ServerSettings: View {
    @Environment(AppModel.self) private var app
    @State private var profile = ConnectionProfile()
    @State private var soapPassword = ""
    @State private var autoReload = Prefs.autoReload
    @State private var testResult: String?
    @State private var testing = false

    var body: some View {
        Form {
            Section {
                Toggle("Use SOAP remote console", isOn: $profile.soapEnabled)
                HStack {
                    TextField("Host", text: $profile.soapHost)
                    TextField("Port", value: $profile.soapPort, format: .number.grouping(.never)).frame(width: 90)
                }
                .disabled(!profile.soapEnabled)
                TextField("GM account", text: $profile.soapUser).disabled(!profile.soapEnabled)
                SecureField("Password", text: $soapPassword).disabled(!profile.soapEnabled)
                Toggle("Reload templates automatically after saving", isOn: $autoReload)
                    .disabled(!profile.soapEnabled)
            } header: {
                Text("Worldserver (\(profile.name))")
            } footer: {
                Text("Requires SOAP.Enabled = 1 in worldserver.conf and an account with GM level 3. In Docker set SOAP.IP = \"0.0.0.0\" and publish port 7878.")
                    .foregroundStyle(.secondary)
            }
            Section {
                HStack {
                    Button("Test Connection") { Task { await test() } }.disabled(!profile.soapEnabled || testing)
                    if testing { ProgressView().controlSize(.small) }
                    if let testResult { Text(testResult).font(.callout).foregroundStyle(.secondary).lineLimit(2) }
                    Spacer()
                    Button("Save") { save() }.buttonStyle(WowButtonStyle())
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            profile = app.activeProfile
            soapPassword = Keychain.get(profile.soapPasswordKey)
        }
    }

    private func save() {
        Keychain.set(soapPassword, for: profile.soapPasswordKey)
        Prefs.autoReload = autoReload
        app.saveProfile(profile)
        app.show(.success, "Server settings saved")
    }

    private func test() async {
        save()
        testing = true
        defer { testing = false }
        guard let soap = app.soap else { testResult = "Enter an account first"; return }
        do { testResult = "✓ " + (try await soap.execute("server info")).components(separatedBy: "\n").first! }
        catch { testResult = "✗ " + error.localizedDescription }
    }
}

private struct ClientDataSettings: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Form {
            Section {
                LabeledContent("Client folder") {
                    Text(app.clientFolderPath ?? "Not set").foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                if let c = app.client {
                    LabeledContent("Loaded", value: "\(c.archives.count) archives · \(app.minimap.map { "\($0.directories.count) maps with minimaps" } ?? "")")
                }
                HStack {
                    Button("Choose WoW Folder…") { app.chooseClientFolder() }
                    if app.clientFolderPath != nil { Button("Remove") { app.clearClientFolder() } }
                }
            } header: {
                Text("World of Warcraft 3.3.5a client (recommended)")
            } footer: {
                Text("Read-only. Gives the real zone maps for waypoints and spawns, item and spell icons, and spell/zone/faction names — no DBC folder needed.")
            }
            Section {
                LabeledContent("Maps folder") {
                    Text(app.mapsFolderPath ?? "Not set").foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                HStack {
                    Button("Choose Folder…") { app.chooseMapsFolder() }
                    if app.mapsFolderPath != nil { Button("Remove") { app.clearMapsFolder() } }
                }
                Text("docker cp ac-worldserver:/azerothcore/env/dist/data/maps ~/Documents/AzerothCore-Maps")
                    .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
            } header: {
                Text("Server terrain (optional)")
            } footer: {
                Text("The server's extracted .map files let waypoints and spawns follow the ground height outdoors.")
            }
            Section {
                LabeledContent("DBC folder") {
                    Text(app.dbcFolderPath ?? "Not set").foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                if !app.dbc.isEmpty {
                    LabeledContent("Loaded", value: "\(app.dbc.spells.count.formatted()) spells · \(app.dbc.areas.count.formatted()) areas · \(app.dbc.maps.count) maps · \(app.dbc.factionTemplates.count) factions")
                }
                HStack {
                    Button("Choose Folder…") { app.chooseDBCFolder() }
                    if app.dbcFolderPath != nil { Button("Remove") { app.clearDBCFolder() } }
                }
            } header: {
                Text("Server DBC files (optional)")
            } footer: {
                Text("Shows spell, zone, map and faction names next to IDs. The files are only read, never changed.")
            }
            Section("Getting the files from Docker") {
                Text("Copy the extracted client data out of the worldserver container:")
                    .font(.callout)
                Text("docker cp ac-worldserver:/azerothcore/env/dist/data/dbc ~/Documents/AzerothCore-DBC")
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary))
                Text("For a non-Docker install, use the dbc folder next to your worldserver's DataDir.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct IDSettings: View {
    @State private var values: [EntityKind: Int64] = [:]

    var body: some View {
        Form {
            Section {
                ForEach(EntityKind.allCases) { k in
                    LabeledContent {
                        TextField("", value: Binding(get: { values[k] ?? Prefs.customStart(k) },
                                                     set: { values[k] = $0; Prefs.setCustomStart(k, $0) }),
                                  format: .number.grouping(.never))
                            .frame(width: 120)
                    } label: {
                        Label { Text(k.title) } icon: { IconTile(symbol: k.icon, color: k.tint, size: 20) }
                    }
                }
            } header: {
                Text("Custom ID ranges")
            } footer: {
                Text("New records get the next free ID at or above this number. IDs at or above it are shown as \"Custom\". Keep your content in its own range so it never collides with AzerothCore updates.")
            }
        }
        .formStyle(.grouped)
    }
}
