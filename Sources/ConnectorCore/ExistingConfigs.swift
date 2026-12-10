import Darwin
import Foundation

public struct ExistingConfig: Identifiable {
    public let file: URL
    public let identifier: String
    public let name: String
    public let hookPaths: [String]
    public let launch: ExistingLaunch?
    public let issue: String?
    public let canTrash: Bool
    public var id: String { "\(file.path)\n\(recordIndex)" }

    fileprivate let recordIndex: Int
    fileprivate let folderInfo: stat
    fileprivate let snapshot: DescriptorSnapshot

    public func isSameDescriptor(as other: Self) -> Bool {
        id == other.id && sameObject(folderInfo, other.folderInfo) && snapshot.matches(other.snapshot)
    }
}

public struct ExistingLaunch {
    public let dll: URL
    public let switchAssignment: String
    public var assignments: String { "\(Setup.pathAssignment(for: dll)) \(switchAssignment)" }
    public var launchOption: String { "\(assignments) %command%" }
}

extension ConfigStore {
    public func existingConfigs(for game: SteamGame, installation: Installation) throws -> [ExistingConfig] {
        guard folder.path == installation.plugins.path else { throw Problem("Only the NotProton plugin folder can be managed.") }
        guard try checkFolder() else { return [] }
        let fd = try openDescriptorFolder()
        defer { close(fd) }
        let folderInfo = try fileInfo(fd)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { !$0.hasPrefix(".") && $0.hasSuffix(".conf") }
            .sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        var counts: [String: Int] = [:]
        var candidates: [(name: String, index: Int, record: PluginRecord, hookPaths: [String], canTrash: Bool, malformed: Bool, snapshot: DescriptorSnapshot)] = []
        var incomplete = false
        for name in names {
            var info = stat()
            guard !name.utf8.contains(9), !name.utf8.contains(10),
                  fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                incomplete = true
                continue
            }
            let type = info.st_mode & S_IFMT
            guard type == S_IFREG else {
                // The runner follows descriptor symlinks. Don't follow them here or guess their IDs.
                if type == S_IFLNK { incomplete = true }
                continue
            }
            guard let snapshot = try? DescriptorSnapshot.read(name, in: fd),
                  String(data: snapshot.data, encoding: .utf8) != nil,
                  !snapshot.data.contains(0) else {
                incomplete = true
                continue
            }
            let descriptor = PluginDescriptor(snapshot.data)
            for (index, record) in descriptor.records.enumerated() {
                counts[record.identifier, default: 0] += 1
                let targets = record.values["apps", default: []]
                let processes = record.values["processes", default: []]
                let hookPaths = record.values["requires", default: []].map { homePath($0, home: installation.home) }
                let lightscaleHooks = hookPaths.filter { asciiFold(($0 as NSString).lastPathComponent) == "lsfghook.dll" }
                let identifiesLightscale = !lightscaleHooks.isEmpty
                    || (record.identifier.hasPrefix("NOTPROTON_LIGHTSCALE_") && asciiFold(record.label ?? "").hasPrefix("lightscale"))
                let processMatches = processes.contains { processMatchesEXE($0, game) }
                guard identifiesLightscale, targets.isEmpty || targets.contains(String(game.id)),
                      processMatches || (processes.isEmpty && targets.contains(String(game.id))) else { continue }
                let canTrash = descriptor.records.count == 1 && !descriptor.malformed && snapshot.info.st_nlink == 1
                    && lightscaleHooks.count == hookPaths.count
                candidates.append((name, index, record, hookPaths, canTrash, descriptor.malformed, snapshot))
            }
        }
        var currentFolder = stat()
        guard try checkFolder(), lstat(folder.path, &currentFolder) == 0, sameObject(folderInfo, currentFolder) else {
            throw Problem("The NotProton plugin folder changed. Recheck before continuing.")
        }
        let uncertain = incomplete || counts.values.reduce(0, +) > 512
        return candidates.map { name, index, record, hookPaths, canTrash, malformed, snapshot in
            let launch: ExistingLaunch?
            let issue: String?
            do {
                guard counts[record.identifier] == 1 else { throw Problem("Conflicting plugin ID in the NotProton folder.") }
                guard !uncertain else { throw Problem("Cannot rule out conflicts: some NotProton descriptors could not be checked or exceed the runner’s record limit.") }
                guard !malformed else { throw Problem("Unsupported descriptor syntax.") }
                launch = try record.launch(hookPaths: hookPaths, game: game, installation: installation)
                issue = nil
            } catch {
                launch = nil
                issue = error.localizedDescription
            }
            return ExistingConfig(file: folder.appendingPathComponent(name), identifier: record.identifier,
                                  name: record.label ?? name, hookPaths: hookPaths, launch: launch, issue: issue,
                                  canTrash: canTrash, recordIndex: index, folderInfo: folderInfo, snapshot: snapshot)
        }
    }

    public func moveToTrash(_ config: ExistingConfig) throws {
        try moveToTrash(config) { file in
            try FileManager.default.trashItem(at: file, resultingItemURL: nil)
        }
    }

    // The callback separates the macOS Trash operation from confirmation checks in fixture tests.
    func moveToTrash(_ config: ExistingConfig, trash: (URL) throws -> Void) throws {
        let changed = Problem("The descriptor changed, is no longer a regular file, or its folder was replaced. Nothing was moved. Recheck and confirm again.")
        let name = config.file.lastPathComponent
        guard config.canTrash, config.file == folder.appendingPathComponent(name),
              !name.hasPrefix("."), name.hasSuffix(".conf"), (try? checkFolder()) == true,
              let fd = try? openDescriptorFolder() else { throw changed }
        defer { close(fd) }
        guard sameObject(try fileInfo(fd), config.folderInfo),
              let current = try? DescriptorSnapshot.read(name, in: fd), config.snapshot.matches(current) else { throw changed }
        // Trash takes a URL, not a descriptor. Check both names again immediately before handing it over.
        var currentFolder = stat()
        var currentFile = stat()
        guard (try? checkFolder()) == true,
              lstat(folder.path, &currentFolder) == 0, sameObject(currentFolder, config.folderInfo),
              lstat(config.file.path, &currentFile) == 0, sameVersion(currentFile, current.info) else { throw changed }
        try trash(config.file)
    }

    private func openDescriptorFolder() throws -> Int32 {
        let fd = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Problem("Can't read the NotProton plugin folder: \(folder.path)") }
        return fd
    }
}

private struct DescriptorSnapshot {
    let info: stat
    let data: Data

    static func read(_ name: String, in folder: Int32) throws -> Self {
        let limit = 1_048_576
        let invalid = Problem("Can't read a stable regular descriptor: \(name)")
        let fd = openat(folder, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw invalid }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        let before = try fileInfo(fd)
        guard before.st_mode & S_IFMT == S_IFREG, before.st_size <= limit else { throw invalid }
        let data = try file.read(upToCount: limit + 1) ?? Data()
        guard data.count == before.st_size, sameVersion(before, try fileInfo(fd)) else { throw invalid }
        return Self(info: before, data: data)
    }

    func matches(_ other: Self) -> Bool { sameVersion(info, other.info) && data == other.data }
}

private func fileInfo(_ fd: Int32) throws -> stat {
    var info = stat()
    guard fstat(fd, &info) == 0 else { throw Problem("Can't verify the NotProton descriptor on disk.") }
    return info
}

private func sameObject(_ a: stat, _ b: stat) -> Bool {
    a.st_dev == b.st_dev && a.st_ino == b.st_ino && a.st_gen == b.st_gen && a.st_mode == b.st_mode
}

private func sameVersion(_ a: stat, _ b: stat) -> Bool {
    func equal(_ a: timespec, _ b: timespec) -> Bool { a.tv_sec == b.tv_sec && a.tv_nsec == b.tv_nsec }
    return sameObject(a, b) && a.st_size == b.st_size && a.st_nlink == b.st_nlink
        && equal(a.st_birthtimespec, b.st_birthtimespec) && equal(a.st_mtimespec, b.st_mtimespec)
        && equal(a.st_ctimespec, b.st_ctimespec)
}

private func asciiFold(_ text: String) -> String {
    String(decoding: text.utf8.map { (65...90).contains($0) ? $0 + 32 : $0 }, as: UTF8.self)
}

private func processMatchesEXE(_ process: String, _ game: SteamGame) -> Bool {
    // The runner normalizes to NFC; the host folds only ASCII A-Z, not Unicode case.
    asciiFold(process.precomposedStringWithCanonicalMapping).utf8.elementsEqual(
        asciiFold(game.executable.lastPathComponent.precomposedStringWithCanonicalMapping).utf8)
}

private func homePath(_ path: String, home: URL) -> String {
    if path.hasPrefix("/") { return path }
    let relative = path.hasPrefix("~/") ? path.dropFirst(2) : path.hasPrefix("$HOME/") ? path.dropFirst(6) : path[...]
    return home.path + "/" + relative
}

// Reads a conservative subset of the NotProton v1.3.0 .conf format:
// https://github.com/NotProtonNot/NotProton/blob/511bc969eba98f2ebd859ca2dbeee5a7481d4579/dylib/feats/conf.c
// Keep all header IDs for conflict checks; generate launch options only for supported DLL descriptors.
private struct PluginDescriptor {
    private static let whitespace = CharacterSet(charactersIn: " \t\r\n\u{000b}\u{000c}")
    var records: [PluginRecord] = []
    var malformed = false

    init(_ data: Data) {
        func trim(_ bytes: some Collection<UInt8>) -> String {
            String(decoding: Array(bytes), as: UTF8.self).trimmingCharacters(in: Self.whitespace)
        }
        for line in data.split(separator: 10, omittingEmptySubsequences: false) {
            if line.count >= 2048 { malformed = true }
            let text = trim(line)
            let bytes = text.utf8
            guard !bytes.isEmpty, bytes.first != 35 else { continue } // # starts a comment only at the start of a trimmed line
            if bytes.first == 91 { // The runner uses the last closing bracket, ignoring the rest of the line.
                guard let end = bytes.lastIndex(of: 93) else { malformed = true; continue }
                records.append(PluginRecord(identifier: trim(bytes[bytes.index(after: bytes.startIndex)..<end])))
            } else {
                guard let eq = bytes.firstIndex(of: 61), !records.isEmpty else { malformed = true; continue }
                let name = trim(bytes[..<eq])
                let value = trim(bytes[bytes.index(after: eq)...])
                records[records.count - 1].values[name, default: []].append(value)
            }
        }
    }
}

private struct PluginRecord {
    let identifier: String
    var values: [String: [String]] = [:]
    var label: String? { values["label"]?.first.flatMap { $0.isEmpty ? nil : $0 } }

    func launch(hookPaths: [String], game: SteamGame, installation: Installation) throws -> ExistingLaunch {
        let allowed = Set(["label", "description", "on", "off", "apps", "processes", "requires", "inject", "compatible_with", "graphics_backends"])
        let unsupported = Set(values.keys).subtracting(allowed).sorted()
        guard unsupported.isEmpty else { throw Problem("Unsupported descriptor fields: \(unsupported.joined(separator: ", ")).") }
        let repeated = ["apps": 16, "processes": 8, "requires": 4, "compatible_with": 8]
        let fields = values.flatMap { key, items in items.map { (key, $0) } }
        guard identifier.utf8.count < 64, identifier.range(of: #"\ANOTPROTON_[A-Z0-9_]+\z"#, options: .regularExpression) != nil,
              label != nil,
              values.allSatisfy({ $0.value.count <= repeated[$0.key, default: 1] }),
              fields.allSatisfy({ !$0.1.isEmpty && $0.1.rangeOfCharacter(from: .controlCharacters) == nil }),
              fields.reduce(0, { $0 + $1.0.utf8.count + $1.1.utf8.count + 2 }) <= 4096,
              values["apps", default: []].allSatisfy({ text in UInt32(text).map { $0 > 0 && String($0) == text } ?? false }) else {
            throw Problem("Unsupported descriptor syntax or field values.")
        }
        let processes = values["processes", default: []]
        guard processes.count == 1, let process = processes.first, process.utf8.count <= 64,
              process.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\,|:")) == nil,
              processMatchesEXE(process, game) else {
            throw Problem("Needs one explicit matching process. Launcher fallback and multiple targets are not supported.")
        }
        let tools = values["compatible_with", default: []]
        let backends = values["graphics_backends"]?.first?.split(separator: " ").map(String.init) ?? []
        guard tools.allSatisfy({ ["rosetta", "fex", "*"].contains($0) }),
              tools.isEmpty || tools.contains("rosetta") || tools.contains("*"),
              Set(backends).count == backends.count, backends.allSatisfy({ ["auto", "d3dmetal", "dxmt", "dxvk", "wined3d"].contains($0) }),
              backends.isEmpty || backends.contains("d3dmetal") else {
            throw Problem("Unsupported tool or graphics rules for Rosetta with D3DMetal.")
        }
        // Other NOTPROTON_* names can be runner controls (including NOTPROTON_ENV_* forwarding).
        guard identifier.hasPrefix("NOTPROTON_LIGHTSCALE_") else {
            throw Problem("The plugin ID is outside the Lightscale switch namespace; its launch effects are not verified.")
        }
        let enabledValue = values["on"]?.first ?? "1"
        guard enabledValue.range(of: #"\A[A-Za-z0-9_.+-]+\z"#, options: .regularExpression) != nil,
              enabledValue != values["off"]?.first else { throw Problem("Unsupported plugin switch value.") }
        guard values["inject"] == ["1"], hookPaths.count == 1, let path = hookPaths.first,
              path.hasPrefix("/"), !path.contains("//"),
              !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
              (path as NSString).lastPathComponent == "lsfghook.dll" else {
            throw Problem("Needs one injected lsfghook.dll with an unambiguous path. Alternative requirements are not supported.")
        }
        let dll = URL(fileURLWithPath: path)
        guard dll.path.utf8.elementsEqual(path.utf8) else { throw Problem("Unsupported hook path.") }
        try Setup.checkDLLPath(dll)
        try installation.checkPayload(dll.deletingLastPathComponent())
        return ExistingLaunch(dll: dll, switchAssignment: "\(identifier)=\(enabledValue)")
    }
}
