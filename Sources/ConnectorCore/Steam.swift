import Foundation

public struct Problem: LocalizedError {
    public let errorDescription: String?
    public init(_ message: String) { errorDescription = message }
}

func regularFile(_ url: URL) -> Bool {
    (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        && FileManager.default.isReadableFile(atPath: url.path)
}

func directory(_ url: URL) -> Bool {
    (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
}

func prefix(_ url: URL, count: Int) throws -> Data {
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    return try file.read(upToCount: count) ?? Data()
}

func isAMD64PE(_ bytes: Data, dll: Bool) -> Bool {
    guard bytes.count >= 64, bytes.starts(with: [0x4d, 0x5a]) else { return false }
    let offset = (0..<4).reduce(0) { $0 | (Int(bytes[60 + $1]) << (8 * $1)) }
    guard offset >= 64, offset <= bytes.count - 26,
          bytes[offset..<(offset + 6)].elementsEqual([0x50, 0x45, 0, 0, 0x64, 0x86]),
          bytes[offset + 24] == 0x0b, bytes[offset + 25] == 0x02 else { return false }
    let optionalSize = Int(bytes[offset + 20]) | (Int(bytes[offset + 21]) << 8)
    let sections = Int(bytes[offset + 6]) | (Int(bytes[offset + 7]) << 8)
    return optionalSize >= 112 && (1...96).contains(sections)
        && offset + 24 + optionalSize + 40 * sections <= bytes.count
        && (!dll || offset <= 512 - 26) // v1.3.0's plugin host reads only the first 512 bytes.
        && bytes[offset + 22] & 0x02 != 0
        && (bytes[offset + 23] & 0x20 != 0) == dll
}

extension URL {
    var canonical: URL { standardizedFileURL.resolvingSymlinksInPath() }
}

public struct SteamGame: Hashable {
    public let id: UInt32
    public let name: String
    public let manifest: URL
    public let install: URL
    public let executable: URL
    public var runnerLog: URL {
        manifest.deletingLastPathComponent().appendingPathComponent("compatdata/\(id)/notproton-run.log")
    }

    public static func checkExecutable(_ url: URL) throws {
        guard url.pathExtension.lowercased() == "exe", regularFile(url),
              try isAMD64PE(prefix(url, count: 65_536), dll: false) else {
            throw Problem("Choose a readable 64-bit x86-64 Windows game executable (.exe), not a DLL or a 32-bit launcher.")
        }
        let name = url.lastPathComponent
        guard name.precomposedStringWithCanonicalMapping.utf8.count <= 64,
              name.utf8.count <= 64, name == url.canonical.lastPathComponent,
              name == name.trimmingCharacters(in: .whitespacesAndNewlines),
              name.rangeOfCharacter(from: CharacterSet(charactersIn: #"\/,|:*?"<>#"#)
                .union(.controlCharacters)) == nil else {
            throw Problem("This executable name cannot be represented as one exact NotProton process name.")
        }
    }

    public static func matches(for executable: URL) throws -> [SteamGame] {
        try checkExecutable(executable)
        // Every Steam library has its own manifests beside common; no drive list or live Steam settings are needed.
        let parts = executable.canonical.pathComponents
        var matches: [SteamGame] = []
        for i in parts.indices where i > 0 && i + 2 < parts.count
            && parts[i].lowercased() == "common" && parts[i - 1].lowercased() == "steamapps" {
            let common = URL(fileURLWithPath: NSString.path(withComponents: Array(parts[...i])))
            let manifests = try FileManager.default.contentsOfDirectory(
                at: common.deletingLastPathComponent(), includingPropertiesForKeys: [.isRegularFileKey])
            matches += manifests.compactMap { try? SteamGame(manifest: $0, executable: executable) }
        }
        return matches.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    public init(manifest: URL, executable: URL) throws {
        try Self.checkExecutable(executable)
        let chosen = manifest.standardizedFileURL
        let steamapps = chosen.deletingLastPathComponent()
        guard steamapps.lastPathComponent.lowercased() == "steamapps",
              manifest.pathExtension == "acf", chosen.lastPathComponent.hasPrefix("appmanifest_"),
              regularFile(chosen), chosen.canonical.deletingLastPathComponent() == steamapps.canonical else {
            throw Problem("Choose the appmanifest_<AppID>.acf file from the game's Steam library steamapps folder.")
        }
        let data = try prefix(chosen, count: 1_048_577)
        guard data.count <= 1_048_576, let text = String(data: data, encoding: .utf8) else {
            throw Problem("Can't read this Steam manifest as UTF-8.")
        }
        let fields = try Manifest.fields(text)
        guard let rawID = fields["appid"], let id = UInt32(rawID), id > 0, rawID == String(id),
              chosen.lastPathComponent == "appmanifest_\(id).acf",
              let name = fields["name"], !name.isEmpty,
              let folder = fields["installdir"], !folder.isEmpty, folder != ".", folder != "..",
              folder.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\").union(.controlCharacters)) == nil,
              let rawFlags = fields["stateflags"], let flags = UInt32(rawFlags), flags & 4 != 0 else {
            throw Problem("This manifest does not describe an installed Steam app or its App ID does not match the filename.")
        }
        let common = steamapps.appendingPathComponent("common").canonical
        let install = common.appendingPathComponent(folder).canonical
        let exe = executable.canonical
        guard directory(common), directory(install), install.deletingLastPathComponent().path == common.path,
              install.lastPathComponent.compare(folder, options: .caseInsensitive) == .orderedSame,
              Self.contains(exe, in: install) else {
            throw Problem("The selected .exe is not inside the installation declared by this Steam manifest.")
        }
        self.id = id
        self.name = name
        self.manifest = chosen.canonical
        self.install = install
        self.executable = exe
    }

    private static func contains(_ executable: URL, in install: URL) -> Bool {
        // Resource IDs handle case-insensitive volumes without accepting a case-only sibling on a case-sensitive disk.
        let key: Set<URLResourceKey> = [.fileResourceIdentifierKey]
        guard let target = try? install.resourceValues(forKeys: key).fileResourceIdentifier else { return false }
        var parent = executable.deletingLastPathComponent()
        while parent.path != "/" {
            if let id = try? parent.resourceValues(forKeys: key).fileResourceIdentifier, id.isEqual(target) { return true }
            parent.deleteLastPathComponent()
        }
        return false
    }
}

private enum Manifest {
    // Steam app manifests use quoted KeyValues strings, braces, and // comments.
    enum Token: Equatable { case word(String), open, close }

    static func fields(_ text: String) throws -> [String: String] {
        let invalid = Problem("The Steam app manifest is not valid KeyValues.")
        var input = Array(text.unicodeScalars)
        if input.first == "\u{feff}" { input.removeFirst() }
        var i = 0
        func next() throws -> Token? {
            while i < input.count {
                if CharacterSet.whitespacesAndNewlines.contains(input[i]) { i += 1; continue }
                if input[i] == "/", i + 1 < input.count, input[i + 1] == "/" {
                    while i < input.count && input[i] != "\n" { i += 1 }
                    continue
                }
                let c = input[i]
                i += 1
                if c == "{" { return .open }
                if c == "}" { return .close }
                guard c == "\"" else { throw invalid }
                var word = String.UnicodeScalarView()
                while i < input.count {
                    let s = input[i]
                    i += 1
                    if s == "\"" { return .word(String(word)) }
                    if s == "\\", i < input.count, ["\\", "\""].contains(input[i]) {
                        word.append(input[i]); i += 1
                    } else { word.append(s) }
                }
                throw invalid
            }
            return nil
        }

        guard case let .word(root)? = try next(), root.lowercased() == "appstate",
              try next() == .open else { throw invalid }
        var fields: [String: String] = [:]
        var keys: Set<String> = []
        while let token = try next() {
            if token == .close {
                guard try next() == nil else { throw invalid }
                return fields
            }
            guard case let .word(key) = token else { throw invalid }
            let field = key.lowercased()
            switch try next() {
            case let .word(value)?:
                if ["appid", "name", "installdir", "stateflags"].contains(field) {
                    guard keys.insert(field).inserted else { throw invalid }
                    fields[field] = value
                }
            case .open?:
                if ["appid", "name", "installdir", "stateflags"].contains(field) { throw invalid }
                var depth = 1
                while depth > 0 {
                    guard let item = try next() else { throw invalid }
                    if item == .open { depth += 1 }
                    if item == .close { depth -= 1 }
                }
            default: throw invalid
            }
        }
        throw invalid
    }
}
