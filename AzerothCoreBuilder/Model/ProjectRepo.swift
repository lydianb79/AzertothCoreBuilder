import Foundation

/// Runs git in the project folder (Xcode command line tools or Homebrew git).
struct Git {
    let folder: URL
    static let candidates = ["/Library/Developer/CommandLineTools/usr/bin/git", "/Applications/Xcode.app/Contents/Developer/usr/bin/git",
                             "/opt/homebrew/bin/git", "/usr/local/bin/git", "/usr/bin/git"]
    static var executable: String? { candidates.first { FileManager.default.isExecutableFile(atPath: $0) } }

    struct Failure: LocalizedError { let message: String; var errorDescription: String? { message } }

    @discardableResult
    func run(_ args: [String], author: String = "AzerothCore Builder") async throws -> String {
        guard let exe = Self.executable else { throw Failure(message: "Git isn't installed (install the Xcode Command Line Tools: xcode-select --install)") }
        let folder = folder
        return try await Task.detached {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: exe)
            p.arguments = ["-c", "user.name=\(author)", "-c", "user.email=builder@localhost", "-c", "core.quotepath=off", "-C", folder.path] + args
            var env = ProcessInfo.processInfo.environment
            env["GIT_TERMINAL_PROMPT"] = "0"
            p.environment = env
            let out = Pipe(), err = Pipe()
            p.standardOutput = out; p.standardError = err
            try p.run()
            let o = out.fileHandleForReading.readDataToEndOfFile()
            let e = err.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            guard p.terminationStatus == 0 else {
                throw Failure(message: String(decoding: e.isEmpty ? o : e, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
            }
            return String(decoding: o, as: UTF8.self)
        }.value
    }
}

/// The project folder: everything you made, as files you can version with git and deploy elsewhere.
///   changes/        every saved change as SQL, in order (what Deploy replays on another server)
///   module/         an AzerothCore module with your custom records
///   client-patch/   the client patch project (icons, looks, spells …) and players' notes
@MainActor
enum ProjectRepo {
    static func changeFileName(_ e: ChangeEntry) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd_HH-mm-ss"; f.locale = Locale(identifier: "en_US_POSIX")
        let slug = e.title.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }.reduce(into: "") { s, c in if !(c == "-" && s.last == "-") { s.append(c) } }
        return "\(f.string(from: e.date))_\(slug.prefix(40).trimmingCharacters(in: CharacterSet(charactersIn: "-")))_\(e.id.uuidString.prefix(6)).sql"
    }

    static func changeFile(_ e: ChangeEntry) -> String {
        var s = "-- \(e.title)\n-- \(ISO8601DateFormatter().string(from: e.date)) · \(e.database)\n\n\(e.sql)\n"
        if e.undone == true, let u = e.undo { s += "\n-- Undone afterwards:\n" + u.joined(separator: "\n") + "\n" }
        return s
    }

    /// Writes the project files. Returns the number of files written.
    static func export(app: AppModel, to folder: URL, moduleName: String) async throws -> Int {
        let fm = FileManager.default
        var count = 0
        // Changes
        let changes = folder.appendingPathComponent("changes")
        try fm.createDirectory(at: changes, withIntermediateDirectories: true)
        let wanted = Dictionary(uniqueKeysWithValues: app.journal.entries.map { (changeFileName($0), changeFile($0)) })
        for f in (try? fm.contentsOfDirectory(atPath: changes.path)) ?? [] where f.hasSuffix(".sql") && wanted[f] == nil {
            try? fm.removeItem(at: changes.appendingPathComponent(f))
        }
        for (name, text) in wanted {
            let url = changes.appendingPathComponent(name)
            if (try? String(contentsOf: url, encoding: .utf8)) != text { try text.write(to: url, atomically: true, encoding: .utf8); count += 1 }
        }
        // Module
        if app.db != nil {
            let ex = ModuleExporter(app: app)
            await ex.scan()
            ex.selected = Set(ex.candidates.filter(\.isCustom).map(\.id))
            if !ex.selected.isEmpty {
                var o = ModuleOptions(); o.name = moduleName
                let files = try await ex.build(o)
                count += try ex.write(files, to: folder.appendingPathComponent("module").appendingPathComponent(moduleName), moduleName: moduleName).written.count
            }
        }
        // Client patch
        let cp = folder.appendingPathComponent("client-patch")
        let patch = app.clientPatch
        try fm.createDirectory(at: cp.appendingPathComponent("assets"), withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]; enc.dateEncodingStrategy = .iso8601
        try enc.encode(patch.project).write(to: cp.appendingPathComponent("project.json"), options: .atomic)
        try Data(patch.playerNotes.utf8).write(to: cp.appendingPathComponent("WHATS-NEW.md"), options: .atomic)
        let have = Set((try? fm.contentsOfDirectory(atPath: patch.assets.path)) ?? [])
        for f in (try? fm.contentsOfDirectory(atPath: cp.appendingPathComponent("assets").path)) ?? [] where !have.contains(f) {
            try? fm.removeItem(at: cp.appendingPathComponent("assets").appendingPathComponent(f))
        }
        for f in have {
            let dst = cp.appendingPathComponent("assets").appendingPathComponent(f)
            if !fm.fileExists(atPath: dst.path) { try fm.copyItem(at: patch.assets.appendingPathComponent(f), to: dst); count += 1 }
        }
        let readme = folder.appendingPathComponent("README.md")
        if !fm.fileExists(atPath: readme.path) {
            try """
            # \(folder.lastPathComponent)

            Custom AzerothCore content, made with AzerothCore Builder.

            - `changes/` — every saved change as SQL, oldest first (file names start with the date).
            - `module/\(moduleName)/` — an AzerothCore module with the custom creatures, items, objects and quests. Copy it into your server's `modules` folder.
            - `client-patch/` — the client patch project; `WHATS-NEW.md` is for players.
            """.write(to: readme, atomically: true, encoding: .utf8)
            count += 1
        }
        let ignore = folder.appendingPathComponent(".gitignore")
        if !fm.fileExists(atPath: ignore.path) { try ".DS_Store\n*.MPQ\n".write(to: ignore, atomically: true, encoding: .utf8) }
        return count
    }
}

/// Which changes went to which server (by connection profile).
enum DeployLog {
    static func key(_ profile: UUID) -> String { "deployed.\(profile.uuidString)" }
    static func deployed(_ profile: UUID) -> Set<String> { Set(UserDefaults.standard.stringArray(forKey: key(profile)) ?? []) }
    static func mark(_ ids: [String], profile: UUID) {
        UserDefaults.standard.set(Array(deployed(profile).union(ids)), forKey: key(profile))
    }

    /// Statements to bring a server up to date: changes not sent yet, and undos of sent changes undone since.
    struct Step: Identifiable { let id: String; let title: String; let statements: [String] }
    @MainActor static func pending(_ journal: ChangeJournal, profile: UUID, database: String) -> [Step] {
        let done = deployed(profile)
        var out: [Step] = []
        for e in journal.entries.sorted(by: { $0.date < $1.date }) where e.database == database {
            let sent = done.contains(e.id.uuidString)
            if !sent && e.undone != true { out.append(Step(id: e.id.uuidString, title: e.title, statements: [e.sql])) }
            if sent && e.undone == true && !done.contains(e.id.uuidString + ".undo"), let u = e.undo {
                out.append(Step(id: e.id.uuidString + ".undo", title: "Undo: " + e.title, statements: u))
            }
        }
        return out
    }
}
