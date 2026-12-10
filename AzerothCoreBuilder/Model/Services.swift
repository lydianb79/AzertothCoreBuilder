import Foundation
import Security

// MARK: - Connection profile

struct ConnectionProfile: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var name = "Local AzerothCore"
    var host = "127.0.0.1"
    var port = 3306
    var user = "root"
    var worldDatabase = "acore_world"
    var charactersDatabase = "acore_characters"
    // SOAP (worldserver remote console)
    var soapEnabled = false
    var soapHost = "127.0.0.1"
    var soapPort = 7878
    var soapUser = ""

    /// Stored with the profile in the app's preferences (not the Keychain) — these are
    /// local development server passwords, and the Keychain re-prompts after every rebuild.
    var password: String?
    var soapPassword: String?
}


// MARK: - SOAP

struct SOAPClient: Sendable {
    let host: String
    let port: Int
    let user: String
    let password: String

    struct Failure: LocalizedError { let message: String; var errorDescription: String? { message } }

    /// Execute a GM command on the worldserver (without the leading dot).
    func execute(_ command: String) async throws -> String {
        let cmd = command.hasPrefix(".") ? String(command.dropFirst()) : command
        guard let url = URL(string: "http://\(host):\(port)/") else { throw Failure(message: "Invalid SOAP address") }
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.httpMethod = "POST"
        req.setValue("text/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        let auth = Data("\(user):\(password)".utf8).base64EncodedString()
        req.setValue("Basic \(auth)", forHTTPHeaderField: "Authorization")
        let escaped = cmd.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        req.httpBody = Data("""
        <?xml version="1.0" encoding="utf-8"?>
        <SOAP-ENV:Envelope xmlns:SOAP-ENV="http://schemas.xmlsoap.org/soap/envelope/" xmlns:SOAP-ENC="http://schemas.xmlsoap.org/soap/encoding/" xmlns:xsi="http://www.w3.org/1999/XMLSchema-instance" xmlns:xsd="http://www.w3.org/1999/XMLSchema" xmlns:ns1="urn:AC">
        <SOAP-ENV:Body><ns1:executeCommand><command>\(escaped)</command></ns1:executeCommand></SOAP-ENV:Body>
        </SOAP-ENV:Envelope>
        """.utf8)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let body = String(decoding: data, as: UTF8.self)
        if let http = resp as? HTTPURLResponse, http.statusCode == 401 {
            throw Failure(message: "SOAP login failed. Use a GM account (level 3) and check SOAP credentials.")
        }
        if let r = extract("result", from: body) { return r }
        if let f = extract("faultstring", from: body) {
            let detail = extract("detail", from: body)
            throw Failure(message: [f, detail].compactMap { $0 }.joined(separator: ": "))
        }
        if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
            throw Failure(message: "SOAP HTTP \(http.statusCode)")
        }
        return body
    }

    private func extract(_ tag: String, from body: String) -> String? {
        guard let s = body.range(of: "<\(tag)>"), let e = body.range(of: "</\(tag)>", range: s.upperBound..<body.endIndex) else { return nil }
        return String(body[s.upperBound..<e.lowerBound])
            .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&#xD;", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Change journal

struct ChangeEntry: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var date = Date()
    var title: String
    var kind: EntityKind?
    var entityID: Int64?
    var sql: String
    var database: String
    /// Statements that put the data back as it was before this change (nil = can't be undone)
    var undo: [String]? = nil
    var undone: Bool? = nil
}

@MainActor
@Observable
final class ChangeJournal {
    private(set) var entries: [ChangeEntry] = []
    private let url: URL

    init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AzerothCoreBuilder", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appendingPathComponent("journal.json")
        if let d = try? Data(contentsOf: url), let e = try? JSONDecoder().decode([ChangeEntry].self, from: d) {
            entries = e
        }
    }

    func add(_ entry: ChangeEntry) {
        var e = entry
        if e.undo == nil { e.undo = UndoStore.take(e.sql) }
        entries.insert(e, at: 0)
        persist()
    }

    func markUndone(_ id: UUID) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[i].undone = true
        persist()
    }

    func remove(_ ids: Set<UUID>) {
        entries.removeAll { ids.contains($0.id) }
        persist()
    }

    func clear() { entries.removeAll(); persist() }

    private func persist() {
        if let d = try? JSONEncoder().encode(entries) { try? d.write(to: url, options: .atomic) }
    }

    func exportScript(_ selection: [ChangeEntry]) -> String {
        let df = ISO8601DateFormatter()
        var out = """
        -- ------------------------------------------------------------
        -- Generated by AzerothCore Builder on \(df.string(from: Date()))
        -- \(selection.count) change(s). Apply to your world database, or drop the file into
        -- data/sql/custom/db_world/ or modules/<your-module>/data/sql/db-world/
        -- ------------------------------------------------------------


        """
        for e in selection.sorted(by: { $0.date < $1.date }) {
            out += "-- \(e.title)  (\(df.string(from: e.date)))\n\(e.sql)\n\n"
        }
        return out
    }
}
