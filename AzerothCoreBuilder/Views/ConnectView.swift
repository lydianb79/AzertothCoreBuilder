import SwiftUI

struct ConnectView: View {
    @Environment(AppModel.self) private var app
    @State private var profile = ConnectionProfile()
    @State private var password = ""
    @State private var loaded = false

    var body: some View {
        ZStack {
            background
            HStack(spacing: 0) {
                hero
                    .frame(maxWidth: .infinity)
                form
                    .frame(width: 420)
                    .modifier(WowFrame(padding: 26, radius: 8))
                    .padding(40)
            }
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            profile = app.activeProfile
            password = Keychain.get(profile.passwordKey)
        }
    }

    private var background: some View {
        ZStack {
            Wow.bg
            if let banner = WowAssets.shared.banner {
                Image(nsImage: banner).resizable().aspectRatio(contentMode: .fill)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
                    .opacity(0.55)
            } else if let t = WowAssets.shared.panelTexture {
                Image(nsImage: t).resizable(resizingMode: .tile).opacity(0.6)
            }
            LinearGradient(colors: [.black.opacity(0.85), .black.opacity(0.35), .black.opacity(0.75)], startPoint: .leading, endPoint: .trailing)
            RadialGradient(colors: [.clear, .black.opacity(0.6)], center: .center, startRadius: 250, endRadius: 1100)
        }
        .ignoresSafeArea()
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 22) {
            if let logo = WowAssets.shared.logo {
                Image(nsImage: logo).resizable().aspectRatio(contentMode: .fit).frame(height: 120)
                    .shadow(color: .black.opacity(0.9), radius: 10)
            } else {
                IconTile(symbol: "hammer.fill", color: Wow.goldSoft, size: 64)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("AzerothCore Builder")
                    .font(Wow.display(46))
                    .foregroundStyle(Wow.gold)
                    .shadow(color: .black, radius: 4, y: 2)
                Text("Create creatures, items, quests and objects — and place them in the world — without writing SQL by hand.")
                    .font(Wow.font(15))
                    .foregroundStyle(Wow.cream.opacity(0.85))
                    .frame(maxWidth: 460, alignment: .leading)
                    .shadow(color: .black, radius: 2)
            }
            VStack(alignment: .leading, spacing: 12) {
                feature("rectangle.and.pencil.and.ellipsis", "Friendly editors", "Named fields, flag checkboxes and pickers for every table")
                feature("mappin.and.ellipse", "Place in the world", "Spawn from a .gps paste, a teleport, or your character's position")
                feature("arrow.triangle.2.circlepath", "Live reload", "Push changes to a running worldserver over SOAP")
                feature("doc.text.fill", "Change log & SQL export", "Every save is recorded as a reusable SQL script")
            }
        }
        .padding(60)
    }

    private func feature(_ icon: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            IconTile(symbol: icon, color: Wow.goldSoft, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).wowHeadline(15)
                Text(text).font(.callout).foregroundStyle(Wow.cream.opacity(0.7))
            }
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Connect to Database").font(Wow.font(20)).foregroundStyle(Wow.gold)
                Spacer()
                if app.profiles.count > 1 {
                    Menu {
                        ForEach(app.profiles) { p in
                            Button(p.name) { profile = p; password = Keychain.get(p.passwordKey) }
                        }
                    } label: { Label("Profiles", systemImage: "person.2.crop.square.stack") }
                    .fixedSize()
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                field("Profile name") { TextField("", text: $profile.name) }
                group("MySQL server")
                HStack(spacing: 8) {
                    field("Host") { TextField("127.0.0.1", text: $profile.host) }
                    field("Port") { TextField("", value: $profile.port, format: .number.grouping(.never)) }.frame(width: 110)
                }
                field("User") { TextField("root", text: $profile.user) }
                field("Password") { SecureField("", text: $password) }
                group("Databases")
                field("World") { TextField("acore_world", text: $profile.worldDatabase) }
                field("Characters") { TextField("acore_characters", text: $profile.charactersDatabase) }
            }

            if case .failed(let msg) = app.state {
                Label(msg, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Button("New Profile") {
                    profile = ConnectionProfile(name: "Profile \(app.profiles.count + 1)")
                    password = ""
                }
                Spacer()
                Button {
                    Task { await app.connect(profile, password: password) }
                } label: {
                    HStack {
                        if app.state == .connecting { ProgressView().controlSize(.small) }
                        Text(app.state == .connecting ? "Connecting…" : "Connect")
                    }
                    .frame(minWidth: 110)
                }
                .buttonStyle(WowButtonStyle())
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .disabled(app.state == .connecting || profile.host.isEmpty)
            }

            Text("Docker setup (acore-docker): host 127.0.0.1, port 3306, user root, password from your .env (default \"password\").")
                .font(.caption)
                .foregroundStyle(Wow.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func group(_ title: String) -> some View {
        Text(title.uppercased()).font(Wow.font(11)).tracking(1.3).foregroundStyle(Wow.goldDim).padding(.top, 8)
    }

    /// Label above a dark, gold-edged input (like the game's login box).
    private func field<C: View>(_ label: String, @ViewBuilder _ control: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(Wow.muted)
            control()
                .textFieldStyle(.plain)
                .foregroundStyle(Wow.cream)
                .padding(.horizontal, 9).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 4).fill(.black.opacity(0.55)))
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Wow.goldDark, lineWidth: 1))
        }
    }
}
