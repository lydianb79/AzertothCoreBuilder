import SwiftUI

/// The *_locale tables of a record, side by side with the English text.
@MainActor
@Observable
final class TranslationModel {
    struct Field: Sendable {
        let column: String        // in the locale table
        let label: String
        let sourceTable: String?  // nil = the record's own table
        let sourceColumn: String
        var multiline = false
    }
    struct TableSpec: Sendable {
        let table: String
        let key: String
        let localeColumn: String
        let fields: [Field]
        var reload: String?
    }

    static let locales: [(String, String)] = [("deDE", "German"), ("frFR", "French"), ("esES", "Spanish (Spain)"), ("esMX", "Spanish (Mexico)"),
                                              ("ruRU", "Russian"), ("koKR", "Korean"), ("zhCN", "Chinese (simplified)"), ("zhTW", "Chinese (traditional)")]

    static func specs(_ kind: EntityKind) -> [TableSpec] {
        switch kind {
        case .creature:
            return [TableSpec(table: "creature_template_locale", key: "entry", localeColumn: "locale",
                              fields: [Field(column: "Name", label: "Name", sourceTable: nil, sourceColumn: "name"),
                                       Field(column: "Title", label: "Title", sourceTable: nil, sourceColumn: "subname")],
                              reload: "reload creature_template_locale")]
        case .item:
            return [TableSpec(table: "item_template_locale", key: "ID", localeColumn: "locale",
                              fields: [Field(column: "Name", label: "Name", sourceTable: nil, sourceColumn: "name"),
                                       Field(column: "Description", label: "Description", sourceTable: nil, sourceColumn: "description")],
                              reload: "reload item_template_locale")]
        case .gameObject:
            return [TableSpec(table: "gameobject_template_locale", key: "entry", localeColumn: "locale",
                              fields: [Field(column: "name", label: "Name", sourceTable: nil, sourceColumn: "name"),
                                       Field(column: "castBarCaption", label: "Cast bar text", sourceTable: nil, sourceColumn: "castBarCaption")],
                              reload: "reload gameobject_template_locale")]
        case .quest:
            var f = [Field(column: "Title", label: "Title", sourceTable: nil, sourceColumn: "LogTitle"),
                     Field(column: "Details", label: "Description", sourceTable: nil, sourceColumn: "QuestDescription", multiline: true),
                     Field(column: "Objectives", label: "Objectives", sourceTable: nil, sourceColumn: "LogDescription", multiline: true),
                     Field(column: "EndText", label: "End text", sourceTable: nil, sourceColumn: "AreaDescription"),
                     Field(column: "CompletedText", label: "Completed text", sourceTable: nil, sourceColumn: "QuestCompletionLog")]
            for i in 1...4 { f.append(Field(column: "ObjectiveText\(i)", label: "Objective \(i)", sourceTable: nil, sourceColumn: "ObjectiveText\(i)")) }
            return [TableSpec(table: "quest_template_locale", key: "ID", localeColumn: "locale", fields: f, reload: "reload quest_template_locale"),
                    TableSpec(table: "quest_request_items_locale", key: "ID", localeColumn: "locale",
                              fields: [Field(column: "CompletionText", label: "While in progress", sourceTable: "quest_request_items", sourceColumn: "CompletionText", multiline: true)]),
                    TableSpec(table: "quest_offer_reward_locale", key: "ID", localeColumn: "locale",
                              fields: [Field(column: "RewardText", label: "On turn-in", sourceTable: "quest_offer_reward", sourceColumn: "RewardText", multiline: true)])]
        }
    }

    let kind: EntityKind
    let id: Int64
    let specs: [TableSpec]
    var schemas: [String: TableSchema] = [:]
    /// table → locale → row
    var rows: [String: [String: [String: SQLValue]]] = [:]
    var original: [String: [String: [String: SQLValue]]] = [:]
    /// English text from other tables (quest_offer_reward …)
    var english: [String: String] = [:]
    var loaded = false
    var saving = false

    init(kind: EntityKind, id: Int64) {
        self.kind = kind; self.id = id
        specs = Self.specs(kind)
    }

    func load(_ db: WorldDatabase) async {
        for spec in specs {
            guard let s = try? await db.schema(spec.table) else { continue }
            schemas[spec.table] = s
            let k = s.resolve(spec.key) ?? spec.key, l = s.resolve(spec.localeColumn) ?? spec.localeColumn
            var byLocale: [String: [String: SQLValue]] = [:]
            for r in (try? await db.fetchRows(spec.table, where: "\(SQL.ident(k)) = \(id)")) ?? [] { byLocale[r[l]?.string ?? ""] = r }
            rows[spec.table] = byLocale
            for f in spec.fields {
                if let t = f.sourceTable, let r = try? await db.fetchRows(t, where: "`ID` = \(id)").first {
                    english["\(t).\(f.sourceColumn)"] = r.first { $0.key.caseInsensitiveCompare(f.sourceColumn) == .orderedSame }?.value.string ?? ""
                }
            }
        }
        original = rows
        loaded = true
    }

    func value(_ spec: TableSpec, _ locale: String, _ f: Field) -> String {
        guard let s = schemas[spec.table], let c = s.resolve(f.column) else { return "" }
        return rows[spec.table]?[locale]?[c]?.string ?? ""
    }

    func set(_ spec: TableSpec, _ locale: String, _ f: Field, _ text: String) {
        guard let s = schemas[spec.table], let c = s.resolve(f.column) else { return }
        var row = rows[spec.table]?[locale] ?? s.blankRow
        row[s.resolve(spec.key) ?? spec.key] = .integer(id)
        row[s.resolve(spec.localeColumn) ?? spec.localeColumn] = .text(locale)
        row[c] = .text(text)
        rows[spec.table, default: [:]][locale] = row
    }

    func isDirty(_ table: String, _ locale: String) -> Bool { rows[table]?[locale] != original[table]?[locale] }
    var dirty: [(TableSpec, String)] {
        specs.flatMap { spec in Self.locales.map(\.0).filter { isDirty(spec.table, $0) }.map { (spec, $0) } }
    }

    /// Locales with any text in any of the tables
    var translated: Set<String> {
        var out = Set<String>()
        for spec in specs {
            for (loc, row) in rows[spec.table] ?? [:] where spec.fields.contains(where: { f in
                guard let c = schemas[spec.table]?.resolve(f.column) else { return false }
                return !(row[c]?.string ?? "").isEmpty
            }) { out.insert(loc) }
        }
        return out
    }

    func revert() { rows = original }

    func save(app: AppModel, name: String) async {
        guard let db = app.db else { return }
        var sql: [String] = []
        var reloads: [String] = []
        for (spec, loc) in dirty {
            guard let s = schemas[spec.table] else { continue }
            let k = s.resolve(spec.key) ?? spec.key, l = s.resolve(spec.localeColumn) ?? spec.localeColumn
            sql.append("DELETE FROM \(SQL.ident(spec.table)) WHERE \(SQL.ident(k)) = \(id) AND \(SQL.ident(l)) = \(SQLValue.text(loc).sqlLiteral);")
            if let row = rows[spec.table]?[loc],
               spec.fields.contains(where: { !((row[s.resolve($0.column) ?? $0.column]?.string ?? "").isEmpty) }),
               let ins = SQLBuilder.insert(spec.table, schema: s, rows: [row]) {
                sql.append(ins)
            }
            if let r = spec.reload, !reloads.contains(r) { reloads.append(r) }
        }
        guard !sql.isEmpty else { return }
        saving = true
        defer { saving = false }
        do {
            try await db.transaction(sql)
            original = rows
            app.journal.add(ChangeEntry(title: "Updated translations of \(name) (\(id))", kind: kind, entityID: id, sql: sql.joined(separator: "\n"), database: db.worldName))
            if app.soap != nil && Prefs.autoReload && !reloads.isEmpty { await app.runReloads(reloads) } else { app.show(.success, "Saved translations") }
        } catch {
            app.show(.error, error.localizedDescription)
        }
    }
}

struct TranslationsView: View {
    @Environment(AppModel.self) private var app
    @Bindable var model: RecordEditorModel
    @State private var tm: TranslationModel?
    @AppStorage("translations.locale") private var locale = "deDE"

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let tm {
                    header(tm)
                    ForEach(tm.specs, id: \.table) { spec in
                        if tm.schemas[spec.table] != nil { table(tm, spec) }
                    }
                } else {
                    ProgressView()
                }
            }
            .padding(18)
        }
        .task(id: model.recordID) {
            let m = TranslationModel(kind: model.def.kind, id: model.recordID)
            if let db = app.db { await m.load(db) }
            tm = m
        }
    }

    private func header(_ tm: TranslationModel) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Picker("Language", selection: $locale) {
                    ForEach(TranslationModel.locales, id: \.0) { l in
                        Text("\(l.1)\(tm.translated.contains(l.0) ? "  ✓" : "")").tag(l.0)
                    }
                }
                .fixedSize()
                Spacer()
                if !tm.dirty.isEmpty {
                    Badge(text: "UNSAVED", color: .orange)
                    Button("Revert") { tm.revert() }.buttonStyle(WowSecondaryButtonStyle())
                    Button("Save Translations") { Task { await tm.save(app: app, name: model.displayName) } }
                        .buttonStyle(WowButtonStyle()).disabled(tm.saving)
                }
            }
            .controlSize(.small)
            HStack(spacing: 6) {
                Text("Translated:").font(.caption).foregroundStyle(Wow.muted)
                ForEach(TranslationModel.locales, id: \.0) { l in
                    Text(l.0).font(.caption.monospaced())
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 3).fill(tm.translated.contains(l.0) ? Color.green.opacity(0.35) : Color.white.opacity(0.06)))
                        .foregroundStyle(tm.translated.contains(l.0) ? Wow.cream : Wow.muted)
                        .onTapGesture { locale = l.0 }
                }
            }
            Text("Players with a client in that language see these texts; empty fields fall back to English. The English text comes from the record (unsaved edits included).")
                .font(.caption).foregroundStyle(Wow.muted)
        }
    }

    private func table(_ tm: TranslationModel, _ spec: TranslationModel.TableSpec) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(spec.table).font(.caption.monospaced()).foregroundStyle(Wow.muted)
            Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("").frame(width: 120)
                    Text("ENGLISH").font(Wow.font(10.5)).tracking(1.1).foregroundStyle(Wow.goldDim)
                    Text((TranslationModel.locales.first { $0.0 == locale }?.1 ?? locale).uppercased()).font(Wow.font(10.5)).tracking(1.1).foregroundStyle(Wow.goldDim)
                }
                ForEach(spec.fields, id: \.column) { f in
                    let en = f.sourceTable.map { tm.english["\($0).\(f.sourceColumn)"] ?? "" } ?? (model.value(f.sourceColumn).string)
                    GridRow {
                        Text(f.label).foregroundStyle(Wow.cream).frame(width: 120, alignment: .leading)
                        Text(en.isEmpty ? "—" : en).foregroundStyle(en.isEmpty ? Wow.muted : Wow.cream.opacity(0.85))
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(6).background(RoundedRectangle(cornerRadius: 4).fill(.black.opacity(0.2)))
                        let binding = Binding(get: { tm.value(spec, locale, f) }, set: { tm.set(spec, locale, f, $0) })
                        Group {
                            if f.multiline {
                                TextEditor(text: binding).font(.body).frame(minHeight: 90)
                                    .scrollContentBackground(.hidden).padding(4)
                                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.black.opacity(0.35)))
                            } else {
                                TextField(en.isEmpty ? "" : en, text: binding).textFieldStyle(.roundedBorder)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .overlay(alignment: .topTrailing) {
                            if tm.isDirty(spec.table, locale) && tm.value(spec, locale, f) != (tm.original[spec.table]?[locale].flatMap { r in tm.schemas[spec.table]?.resolve(f.column).flatMap { r[$0]?.string } } ?? "") {
                                Circle().fill(.orange).frame(width: 7, height: 7).offset(x: 3, y: -3)
                            }
                        }
                    }
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 6).fill(.black.opacity(0.25)))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Wow.goldDark.opacity(0.6)))
    }
}
