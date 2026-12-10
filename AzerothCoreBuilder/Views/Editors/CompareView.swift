import SwiftUI

/// Two records side by side, field by field (the open one with unsaved edits, and another), with the
/// option to copy single values over.
struct CompareSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: RecordEditorModel
    let otherID: Int64
    @State private var other: [String: SQLValue]?
    @State private var onlyDifferences = true
    @State private var copied = 0

    private struct Line: Identifiable {
        let id: String       // column
        let section: String
        let label: String
        let kind: FieldKind
    }

    /// All fields: the editor's sections first, then remaining columns.
    private var lines: [Line] {
        var out: [Line] = []
        var seen = Set<String>()
        for s in model.def.sections {
            for f in s.fields {
                guard let c = model.schema?.resolve(f.column), seen.insert(c.lowercased()).inserted else { continue }
                out.append(Line(id: c, section: s.title, label: f.label, kind: f.kind))
            }
        }
        for c in model.schema?.columns ?? [] where seen.insert(c.name.lowercased()).inserted && c.name != "VerifiedBuild" {
            out.append(Line(id: c.name, section: "Other columns", label: c.name, kind: .auto))
        }
        return out
    }

    private func same(_ a: SQLValue, _ b: SQLValue) -> Bool {
        if let x = a.double, let y = b.double { return abs(x - y) < 0.0001 }
        return a.string == b.string
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("Compare").font(Wow.font(20)).foregroundStyle(Wow.gold)
                Spacer()
                Toggle("Only differences", isOn: $onlyDifferences).toggleStyle(.checkbox)
            }
            .padding(16)
            if let other {
                let pk = model.schema?.resolve(model.def.primaryKey) ?? model.def.primaryKey
                let shown = lines.filter { $0.id != pk && (!onlyDifferences || !same(model.value($0.id), other[$0.id] ?? .null)) }
                let diff = lines.filter { $0.id != pk && !same(model.value($0.id), other[$0.id] ?? .null) }.count
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 0) {
                    GridRow {
                        Text("\(diff) different field\(diff == 1 ? "" : "s")").font(.caption).foregroundStyle(Wow.muted)
                        Text("\(model.displayName) (\(String(model.recordID)))").font(Wow.font(14)).foregroundStyle(Wow.gold).lineLimit(1)
                        Text("")
                        EntityLink(kind: model.def.kind, id: otherID)
                    }
                    .padding(.horizontal, 16).padding(.bottom, 8)
                }
                Divider()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(Dictionary(grouping: shown, by: \.section).sorted { a, b in
                            (lines.firstIndex { $0.section == a.key } ?? 0) < (lines.firstIndex { $0.section == b.key } ?? 0)
                        }), id: \.key) { section, items in
                            Text(section.uppercased()).font(Wow.font(10.5)).tracking(1.2).foregroundStyle(Wow.goldDim)
                                .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 4)
                            ForEach(items) { line in row(line, other) }
                        }
                        if shown.isEmpty {
                            Text(onlyDifferences ? "No differences." : "No fields.").foregroundStyle(Wow.muted).padding(16)
                        }
                    }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack {
                if copied > 0 { Text("Copied \(copied) value\(copied == 1 ? "" : "s") into \(model.displayName) — not saved yet.").font(.caption).foregroundStyle(.orange) }
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(WowButtonStyle()).keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 980, height: 700)
        .background(WowBackground())
        .task {
            guard let db = app.db else { return }
            let pk = model.schema?.resolve(model.def.primaryKey) ?? model.def.primaryKey
            other = try? await db.fetchRows(model.def.table, where: "\(SQL.ident(pk)) = \(otherID)").first ?? [:]
        }
    }

    private func row(_ line: Line, _ other: [String: SQLValue]) -> some View {
        let a = model.value(line.id), b = other[line.id] ?? .null
        let differs = !same(a, b)
        return HStack(alignment: .top, spacing: 14) {
            Text(line.label).foregroundStyle(Wow.cream).frame(width: 190, alignment: .leading).lineLimit(2)
            Text(display(a, line.kind)).foregroundStyle(differs ? Wow.cream : Wow.muted)
                .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            Button { model.binding(line.id).wrappedValue = b; copied += 1 } label: { Image(systemName: "arrow.left") }
                .buttonStyle(.borderless)
                .opacity(differs ? 1 : 0).disabled(!differs)
                .help("Use the other record's value here")
            Text(display(b, line.kind)).foregroundStyle(differs ? Wow.goldSoft : Wow.muted)
                .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
        }
        .font(.callout)
        .padding(.vertical, 5).padding(.horizontal, 16)
        .background(differs ? Color.orange.opacity(0.07) : .clear)
    }

    /// The value as the editor would describe it.
    private func display(_ v: SQLValue, _ kind: FieldKind) -> String {
        if v.isNull { return "NULL" }
        let n = v.int ?? 0
        switch kind {
        case .enumeration(let e): return e.name(for: n).map { "\($0) (\(n))" } ?? "\(n)"
        case .flags(let f): return n == 0 ? "None" : "\(f.summary(for: n)) (\(n))"
        case .reference(let k): return n == 0 ? "0" : "\(app.names.name(k, n) ?? "…") (\(n))"
        case .dbc(let l): return n == 0 ? "0" : "\(app.dbcName(l, n) ?? "?") (\(n))"
        case .bool: return n != 0 ? "Yes" : "No"
        case .money: return n == 0 ? "0" : "\(n / 10000)g \((n / 100) % 100)s \(n % 100)c"
        case .milliseconds: return "\(n) ms"
        case .seconds: return "\(n) s"
        default:
            let s = v.string
            return s.count > 160 ? String(s.prefix(160)) + "…" : s
        }
    }
}
