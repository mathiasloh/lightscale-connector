import Foundation

// Parse the quoted KeyValues format Steam writes, keeping byte ranges for a targeted splice.
struct SteamKeyValues {
    struct Field {
        let key: String
        let value: Value
    }

    enum Value {
        case text(String, Range<Int>)
        case object([Field], close: Int)

        func object(_ key: String) throws -> Value? {
            guard let child = try field(key) else { return nil }
            guard case .object = child else { throw Problem("Steam’s \(key) entry must be a KeyValues object.") }
            return child
        }

        func field(_ key: String) throws -> Value? {
            guard case let .object(fields, _) = self else { return nil }
            let matches = fields.filter { $0.key.lowercased() == key.lowercased() }
            guard matches.count <= 1 else { throw Problem("Steam’s config has more than one \(key) entry at the target location.") }
            return matches.first?.value
        }
    }

    let root: Value
    private let bytes: [UInt8]

    init(_ data: Data, root key: String) throws {
        guard String(data: data, encoding: .utf8) != nil, !data.contains(0) else {
            throw Problem("Steam’s config is not valid UTF-8 text.")
        }
        let bytes = Array(data)
        var parser = Parser(bytes: bytes, i: bytes.starts(with: [0xef, 0xbb, 0xbf]) ? 3 : 0)
        let root = try parser.value(depth: 0, topLevel: true)
        guard case let .object(fields, _) = root, fields.count == 1,
              let object = try root.object(key) else { throw parser.invalid }
        self.root = object
        self.bytes = bytes
    }

    func launchOptions(appID: UInt32) throws -> (before: String, location: Location) {
        guard let apps = try root.object("Software")?.object("Valve")?.object("Steam")?.object("apps"),
              case let .object(_, appsClose) = apps else {
            throw Problem("Steam’s per-app settings were not found. Open the game’s Properties in Steam, quit Steam, then reload.")
        }
        guard let app = try apps.object(String(appID)), case let .object(_, appClose) = app else {
            return ("", .newApp(appID, at: appsClose))
        }
        guard let launch = try app.field("LaunchOptions") else { return ("", .newKey(at: appClose)) }
        guard case let .text(text, range) = launch else { throw Problem("Steam’s LaunchOptions entry is not a string.") }
        return (text, .value(range))
    }

    enum Location {
        case value(Range<Int>)
        case newKey(at: Int)
        case newApp(UInt32, at: Int)
    }

    func replacing(_ location: Location, with text: String) -> Data {
        let escaped = text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let quoted = "\"\(escaped)\""
        var result = bytes
        func insert(at close: Int, _ lines: (_ indent: String, _ newline: String) -> String) {
            let previousLine = bytes[..<close].lastIndex(of: 10)
            let start = previousLine.map { $0 + 1 } ?? 0
            let spacing = bytes[start..<close]
            if let previousLine, spacing.allSatisfy({ $0 == 32 || $0 == 9 }) {
                let newline = previousLine > 0 && bytes[previousLine - 1] == 13 ? "\r\n" : "\n"
                let indent = String(decoding: spacing, as: UTF8.self)
                result.insert(contentsOf: lines(indent, newline).utf8, at: start)
            } else {
                result.insert(contentsOf: (" " + lines("", " ")).utf8, at: close)
            }
        }
        switch location {
        case .value(let range): result.replaceSubrange(range, with: quoted.utf8)
        case .newKey(let close):
            insert(at: close) { indent, newline in "\(indent)\t\"LaunchOptions\"\t\t\(quoted)\(newline)" }
        case .newApp(let id, let close):
            insert(at: close) { indent, newline in
                "\(indent)\t\"\(id)\"\(newline)\(indent)\t{\(newline)\(indent)\t\t\"LaunchOptions\"\t\t\(quoted)\(newline)\(indent)\t}\(newline)"
            }
        }
        return Data(result)
    }

    private struct Parser {
        let bytes: [UInt8]
        var i: Int
        let invalid = Problem("Steam’s config is not supported quoted KeyValues (unexpected token, escape, or nesting). Nothing was changed.")

        mutating func skip() {
            while i < bytes.count {
                if [9, 10, 13, 32].contains(bytes[i]) { i += 1 }
                else if bytes[i] == 47, i + 1 < bytes.count, bytes[i + 1] == 47 {
                    while i < bytes.count, bytes[i] != 10 { i += 1 }
                } else { break }
            }
        }

        mutating func value(depth: Int, topLevel: Bool = false) throws -> Value {
            guard depth <= 32 else { throw invalid }
            skip()
            if !topLevel {
                guard i < bytes.count else { throw invalid }
                if bytes[i] == 34 { return try string() }
                guard bytes[i] == 123 else { throw invalid }
                i += 1
            }
            var fields: [Field] = []
            while true {
                skip()
                if i == bytes.count, topLevel { return .object(fields, close: i) }
                guard i < bytes.count else { throw invalid }
                if bytes[i] == 125, !topLevel {
                    let close = i
                    i += 1
                    return .object(fields, close: close)
                }
                guard case let .text(key, _) = try string() else { throw invalid }
                fields.append(Field(key: key, value: try value(depth: depth + 1)))
            }
        }

        mutating func string() throws -> Value {
            guard i < bytes.count, bytes[i] == 34 else { throw invalid }
            let start = i
            i += 1
            var text: [UInt8] = []
            while i < bytes.count {
                let byte = bytes[i]
                i += 1
                if byte == 34 { return .text(String(decoding: text, as: UTF8.self), start..<i) }
                if byte == 92 {
                    guard i < bytes.count, bytes[i] == 34 || bytes[i] == 92 else { throw invalid }
                    text.append(bytes[i]); i += 1
                } else {
                    text.append(byte)
                }
            }
            throw invalid
        }
    }
}
