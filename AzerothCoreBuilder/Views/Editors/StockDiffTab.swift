import SwiftUI
import AppKit

/// Everything that differs between this record and stock AzerothCore, with revert actions.
struct StockDiffTab: View {
    @Environment(AppModel.self) private var app
    @Bindable var model: RecordEditorModel

    var body: some View {
        let main = model.stockChanges
        let exts = model.def.extensions.map { ($0, model.extensionStockChanges($0.table)) }.filter { !$0.1.isEmpty }
        let rel = model.def.related.compactMap { spec in model.relatedStockDiff(spec).flatMap { $0.added + $0.removed > 0 ? (spec, $0) : nil } }
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    IconTile(symbol: "arrow.triangle.branch", color: .orange, size: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.stockDifferenceCount == 0 ? "Identical to stock" : "\(model.stockDifferenceCount) difference\(model.stockDifferenceCount == 1 ? "" : "s") from stock")
                            .wowHeadline()
                        Text("Compared with \(model.stock?.revision ?? "the stock reference"). Unsaved edits are included.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Copy Restore SQL") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(model.stockRestoreStatements().joined(separator: "\n"), forType: .string)
                        app.show(.info, "SQL that restores the stock version copied")
                    }
                    Button("Revert All to Stock") { model.revertAllToStock() }
                        .buttonStyle(WowButtonStyle())
                        .disabled(model.stockDifferenceCount == 0)
                        .help("Puts the stock values back into the editor — Save to apply")
                }
                if !main.isEmpty { fields(model.def.table, main) { model.revertToStock(column: $0) } }
                ForEach(exts, id: \.0.table) { ext, changes in
                    fields(ext.table, changes) { model.revertExtensionToStock(ext.table, column: $0) }
                }
                if !rel.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Related tables", systemImage: "tablecells").wowHeadline()
                        ForEach(rel, id: \.0.id) { spec, d in
                            HStack {
                                Image(systemName: spec.icon).foregroundStyle(.secondary).frame(width: 20)
                                Text(spec.title)
                                Text(spec.table).font(.caption.monospaced()).foregroundStyle(.tertiary)
                                if d.added > 0 { Badge(text: "+\(d.added)", color: .green) }
                                if d.removed > 0 { Badge(text: "−\(d.removed)", color: .red) }
                                Spacer()
                                Button("Revert") { model.revertRelatedToStock(spec) }.controlSize(.small)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .card(padding: 12)
                }
                if model.stockDifferenceCount == 0 {
                    EmptyStateView(symbol: "checkmark.seal", title: "No changes", message: "This record matches stock AzerothCore.")
                }
            }
            .padding(20)
            .frame(maxWidth: 1000, alignment: .leading)
        }
    }

    private func fields(_ table: String, _ changes: [(column: String, stock: SQLValue, current: SQLValue)], revert: @escaping (String) -> Void) -> some View {
        let labels = Dictionary(model.def.sections.flatMap(\.fields).map { ($0.column.lowercased(), $0.label) } +
                                model.def.extensions.flatMap(\.sections).flatMap(\.fields).map { ($0.column.lowercased(), $0.label) },
                                uniquingKeysWith: { a, _ in a })
        return VStack(alignment: .leading, spacing: 8) {
            Label(table, systemImage: "slider.horizontal.3").wowHeadline()
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                GridRow {
                    Text("Field").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text("Stock").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text("Now").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Color.clear.frame(width: 1, height: 1)
                }
                ForEach(changes, id: \.column) { ch in
                    GridRow {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(labels[ch.column.lowercased()] ?? ch.column)
                            Text(ch.column).font(.caption2.monospaced()).foregroundStyle(.tertiary)
                        }
                        Text(ch.stock.description).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
                        Text(ch.current.description).foregroundStyle(.orange).lineLimit(2).textSelection(.enabled)
                        Button { revert(ch.column) } label: { Image(systemName: "arrow.uturn.backward") }
                            .buttonStyle(.borderless).help("Revert to stock value")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 12)
    }
}
