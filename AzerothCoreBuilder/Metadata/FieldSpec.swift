import SwiftUI

/// What kind of record a reference column points to.
enum EntityKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case creature, item, quest, gameObject

    var id: String { rawValue }

    var title: String {
        switch self {
        case .creature: return "Creatures"
        case .item: return "Items"
        case .quest: return "Quests"
        case .gameObject: return "Game Objects"
        }
    }
    var singular: String {
        switch self {
        case .creature: return "Creature"
        case .item: return "Item"
        case .quest: return "Quest"
        case .gameObject: return "Game Object"
        }
    }
    var icon: String {
        switch self {
        case .creature: return "pawprint.fill"
        case .item: return "shield.lefthalf.filled"
        case .quest: return "exclamationmark.bubble.fill"
        case .gameObject: return "cube.fill"
        }
    }
    var tint: Color {
        switch self {
        case .creature: return .orange
        case .item: return .purple
        case .quest: return .yellow
        case .gameObject: return .teal
        }
    }
    var wowheadPath: String {
        switch self {
        case .creature: return "npc"
        case .item: return "item"
        case .quest: return "quest"
        case .gameObject: return "object"
        }
    }

    var definition: EntityDefinition {
        switch self {
        case .creature: return Definitions.creature
        case .item: return Definitions.item
        case .quest: return Definitions.quest
        case .gameObject: return Definitions.gameObject
        }
    }
}

/// Lookups that come from client DBC files rather than the database.
enum DBCLookup: Sendable {
    case spell, area, map, factionTemplate
}

enum FieldKind: Sendable {
    /// Infer from the column's SQL type.
    case auto
    case text
    case multiline
    case integer
    case decimal
    case bool
    case enumeration(EnumDef)
    /// Enum whose options depend on another column's value (e.g. item subclass depends on class).
    case dependentEnum(on: String, options: @Sendable (Int64) -> EnumDef)
    case flags(FlagDef)
    case reference(EntityKind)
    case dbc(DBCLookup)
    case money
    case suggestions([String])
    /// Milliseconds displayed with a unit.
    case milliseconds
    case seconds
    /// A display ID with a visual picker (3D thumbnails / item icons)
    case display(DisplayCatalog)
    /// A SoundEntries ID with play button and picker
    case sound
}

enum DisplayCatalog: Sendable { case creature, gameObject, item }

struct FieldSpec: Sendable, Identifiable {
    let column: String
    let label: String
    let kind: FieldKind
    let help: String?
    var id: String { column }

    init(_ column: String, _ label: String, _ kind: FieldKind = .auto, help: String? = nil) {
        self.column = column
        self.label = label
        self.kind = kind
        self.help = help
    }
}

struct SectionSpec: Sendable, Identifiable {
    let title: String
    let icon: String
    let fields: [FieldSpec]
    /// Number of label/control pairs per row.
    var columns: Int = 2
    var collapsedByDefault = false
    var id: String { title }
}

/// A 1:1 extension table (e.g. quest_template_addon) edited together with the main record.
struct ExtensionSpec: Sendable, Identifiable {
    let table: String
    let foreignKey: String
    let sections: [SectionSpec]
    var id: String { table }
}

/// A 1:N related table, edited as a grid.
struct RelatedSpec: Sendable, Identifiable {
    enum KeySource: Sendable {
        /// The parent record's primary key.
        case primaryKey
        /// Another column of the parent (e.g. creature_template.lootid).
        case column(String)
    }

    let id: String
    let title: String
    let icon: String
    let table: String
    let foreignKey: String
    var keySource: KeySource = .primaryKey
    var columns: [FieldSpec]
    var help: String? = nil
    /// Column that is auto-numbered for new rows (e.g. slot index).
    var autoIndexColumn: String? = nil
    var reloadCommand: String? = nil
    var orderBy: String? = nil
}

struct ListColumn: Sendable, Identifiable {
    let column: String
    let label: String
    var kind: FieldKind = .auto
    var width: CGFloat? = nil
    /// Shown as "lo–hi" together with this column (e.g. minlevel–maxlevel)
    var upper: String? = nil
    var id: String { column }
}

struct EntityDefinition: Sendable {
    let kind: EntityKind
    let table: String
    let primaryKey: String
    let nameColumn: String
    var subtitleColumn: String? = nil
    let listColumns: [ListColumn]
    let sections: [SectionSpec]
    var extensions: [ExtensionSpec] = []
    var related: [RelatedSpec] = []
    /// Spawn table (creature / gameobject), keyed by `spawnEntryColumn`.
    var spawnTable: String? = nil
    var spawnEntryColumn: String? = nil
    /// GM command run over SOAP after saving; {id} is replaced with the entry.
    var reloadCommands: [String] = []
    /// Defaults applied to brand-new records (column → value).
    var newRecordDefaults: [String: SQLValue] = [:]
    var restartHint: String? = nil

    var allSpecs: [String: FieldSpec] {
        var d: [String: FieldSpec] = [:]
        for s in sections { for f in s.fields { d[f.column.lowercased()] = f } }
        return d
    }
}
