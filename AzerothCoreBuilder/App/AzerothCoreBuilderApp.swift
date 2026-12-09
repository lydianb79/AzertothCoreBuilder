import SwiftUI

@main
struct AzerothCoreBuilderApp: App {
    @State private var app = AppModel()

    var body: some Scene {
        WindowGroup("AzerothCore Builder", id: "main") {
            RootView()
                .environment(app)
                .frame(minWidth: 1100, minHeight: 680)
                .preferredColorScheme(.dark)
                .tint(Wow.goldSoft)
        }
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1440, height: 880)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("Database") {
                Button("Quick Search…") { app.showQuickSearch = true }
                    .keyboardShortcut("k", modifiers: .command)
                    .disabled(!app.isConnected)
                Divider()
                Button("Disconnect") { Task { await app.disconnect() } }
                    .disabled(!app.isConnected)
                Divider()
                ForEach(EntityKind.allCases) { k in
                    Button(k.title) { app.section = .entity(k) }
                        .keyboardShortcut(KeyEquivalent(Character(String(EntityKind.allCases.firstIndex(of: k)! + 1))), modifiers: .command)
                        .disabled(!app.isConnected)
                }
                Divider()
                Button("SQL Console") { app.section = .console }
                    .keyboardShortcut("k", modifiers: [.command, .shift])
                    .disabled(!app.isConnected)
                Button("Change Log") { app.section = .changes }
                    .keyboardShortcut("l", modifiers: [.command, .shift])
            }
        }

        Settings {
            SettingsView()
                .environment(app)
                .preferredColorScheme(.dark)
                .tint(Wow.goldSoft)
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        ZStack(alignment: .top) {
            if app.isConnected {
                MainView()
                    .transition(.opacity)
            } else {
                ConnectView()
                    .transition(.opacity)
            }
            if let toast = app.toast {
                ToastView(toast: toast)
                    .padding(.top, 14)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .onTapGesture { withAnimation { app.toast = nil } }
                    .zIndex(10)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: app.isConnected)
    }
}
