import SwiftUI

struct HealthCheckView: View {
    @Environment(AppModel.self) private var app
    @State private var checker: HealthChecker?
    @State private var expanded: Set<String> = []
    @State private var confirm: (result: HealthCheckResult, issues: [HealthIssue])?
    /// Run the check right away (used for screenshots / when opened from elsewhere)
    var autoRun = false
    var everything = false

    init(autoRun: Bool = false, everything: Bool = false) {
        self.autoRun = autoRun
        self.everything = everything
    }

    var body: some View {
        VStack(spacing: 0) {
            if let checker { header(checker); Divider(); content(checker) }
        }
        .navigationTitle("World Check")
        .navigationSubtitle("Find problems before your players do")
        .task {
            if checker == nil {
                let c = HealthChecker(app: app)
                c.customOnly = !everything
                checker = c
                if autoRun { await c.run(); expanded = Set(c.results.prefix(1).map(\.id)) }
            }
        }
        .sheet(isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } })) {
            if let c = confirm, let checker {
                SQLPreviewSheet(title: "\(c.result.fixLabel ?? "Fix") — \(c.issues.count) issue\(c.issues.count == 1 ? "" : "s")",
                                sql: c.issues.flatMap(\.fix).joined(separator: "\n"), applyTitle: c.result.fixLabel ?? "Apply") {
                    Task { _ = await checker.fix(c.result, c.issues) }
                }
            }
        }
    }

    private func header(_ checker: HealthChecker) -> some View {
        @Bindable var checker = checker
        return HStack(spacing: 12) {
            IconTile(symbol: "stethoscope", color: .green, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(checker.running ? "Checking…" : (checker.results.isEmpty ? "World Check" : "\(checker.results.reduce(0) { $0 + $1.issues.count }) issues found"))
                    .wowHeadline(16)
                Text(checker.running ? checker.status : "Broken references, unreachable quests, stacked spawns, spawns under the ground …")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Picker("", selection: $checker.customOnly) {
                Text("My Custom Content").tag(true)
                Text("Everything").tag(false)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            .help("Stock AzerothCore data has many harmless leftovers — checking only your own content keeps the list useful")
            Button(checker.running ? "Checking…" : "Run Check") { Task { await checker.run() } }
                .buttonStyle(WowButtonStyle())
                .disabled(checker.running)
        }
        .padding(14)
    }

    @ViewBuilder
    private func content(_ checker: HealthChecker) -> some View {
        if checker.running && checker.results.isEmpty {
            VStack(spacing: 10) { ProgressView(); Text(checker.status).foregroundStyle(.secondary) }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if checker.results.isEmpty {
            EmptyStateView(symbol: "checkmark.seal", title: "Run a check",
                           message: "Scans \(checker.customOnly ? "your custom content" : "the whole world database") for broken references, quests nobody can start or finish, stacked spawns and spawns under the ground.")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(checker.results) { r in group(checker, r) }
                }
                .padding(16)
                .frame(maxWidth: 1100, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func group(_ checker: HealthChecker, _ r: HealthCheckResult) -> some View {
        let open = expanded.contains(r.id)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    withAnimation(.snappy(duration: 0.2)) { if open { expanded.remove(r.id) } else { expanded.insert(r.id) } }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: r.icon).foregroundStyle(r.issues.isEmpty ? Wow.muted : .orange).frame(width: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(r.title).wowHeadline(14)
                                if !r.issues.isEmpty { Badge(text: "\(r.issues.count)\(r.issues.count >= 500 ? "+" : "")", color: .orange) }
                            }
                            Text(r.explanation).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        if !r.issues.isEmpty {
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                .rotationEffect(.degrees(open ? 90 : 0))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if let label = r.fixLabel, !r.issues.isEmpty {
                    Button("\(label) (\(r.issues.count))") { confirm = (r, r.issues) }
                        .buttonStyle(WowButtonStyle())
                }
            }
            if open {
                VStack(spacing: 0) {
                    ForEach(r.issues.prefix(300)) { issue in
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(issue.title).lineLimit(1)
                                Text(issue.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            if let o = issue.open {
                                Button("Open") { app.open(o.kind, id: o.id) }.controlSize(.small)
                            }
                            if !issue.fix.isEmpty, let label = r.fixLabel {
                                Button(label) { confirm = (r, [issue]) }.controlSize(.small)
                            }
                        }
                        .padding(.vertical, 5)
                        Divider()
                    }
                    if r.issues.count > 300 {
                        Text("Showing 300 of \(r.issues.count).").font(.caption).foregroundStyle(.secondary).padding(.top, 6)
                    }
                }
            }
        }
        .card(padding: 12)
    }
}
