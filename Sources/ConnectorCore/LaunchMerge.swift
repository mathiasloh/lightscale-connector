import Foundation

public enum LaunchMerge {
    public static func merge(_ before: String, setup: Setup, options: LaunchOptions,
                             knownHooks: [URL], home: URL) throws -> String {
        try merge(before, dll: setup.dll, switchAssignment: "\(setup.toggle)=1", options: options,
                  knownHooks: knownHooks, home: home)
    }

    public static func merge(_ before: String, launch: ExistingLaunch,
                             knownHooks: [URL], home: URL) throws -> String {
        try merge(before, dll: launch.dll, switchAssignment: launch.switchAssignment, options: LaunchOptions(),
                  knownHooks: knownHooks, home: home)
    }

    public struct Preview {
        public let after: String
        public let changes: [Change]
        public let savedConfigName: String?
    }

    public enum Change {
        case hookPath, inlineSwitch, overrides([String]), commandPlaceholder
    }

    public static func preview(_ before: String, setup: Setup, options: LaunchOptions,
                               knownHooks: [URL], home: URL, configs: [ExistingConfig]) throws -> Preview {
        try preview(before, dll: setup.dll, switchAssignment: "\(setup.toggle)=1", options: options,
                    knownHooks: knownHooks, home: home, configs: configs)
    }

    public static func preview(_ before: String, launch: ExistingLaunch,
                               knownHooks: [URL], home: URL, configs: [ExistingConfig]) throws -> Preview {
        try preview(before, dll: launch.dll, switchAssignment: launch.switchAssignment, options: LaunchOptions(),
                    knownHooks: knownHooks, home: home, configs: configs)
    }

    private static let marker = "%command%"
    private static let hookPrefix = "NOTPROTON_LIGHTSCALE_"

    static func merge(_ before: String, dll: URL, switchAssignment: String, options: LaunchOptions,
                      knownHooks: [URL], home: URL) throws -> String {
        try preview(before, dll: dll, switchAssignment: switchAssignment, options: options,
                    knownHooks: knownHooks, home: home, configs: []).after
    }

    private static func preview(_ before: String, dll: URL, switchAssignment: String, options: LaunchOptions,
                                knownHooks: [URL], home: URL, configs: [ExistingConfig]) throws -> Preview {
        let bytes = Array(before.utf8)
        let words = try words(in: bytes)
        let markers = before.components(separatedBy: marker).count - 1
        let defaults = [Setup.pathAssignment(for: dll), switchAssignment] + options.assignments
        let overrides = options.assignments.flatMap { $0.split(separator: " ").map(String.init) }
        let overrideKeys = overrides.map { String($0.prefix { $0 != "=" }) }
        if markers == 0 {
            guard words.first.map({ $0.raw.hasPrefix("-") }) ?? true else {
                throw Problem("Without %command%, only an empty field or arguments beginning with an unquoted dash can be merged.")
            }
            let after = (defaults + [marker]).joined(separator: " ") + (bytes.first.map { space($0) } ?? true ? "" : " ") + before
            let changes: [Change] = [.hookPath, .inlineSwitch, .commandPlaceholder]
            return Preview(after: after, changes: changes + (overrideKeys.isEmpty ? [] : [.overrides(overrideKeys)]),
                           savedConfigName: nil)
        }
        guard markers == 1, let command = words.firstIndex(where: { $0.raw == marker }) else {
            throw Problem("Use exactly one standalone, unquoted %command% placeholder.")
        }
        var prefix = words[..<command]
        var assignments: [Word] = []
        func collect() {
            while let first = prefix.first, first.key != nil { assignments.append(prefix.removeFirst()) }
        }
        collect()
        while let wrapper = prefix.popFirst() {
            if ["env", "arch"].contains(wrapper.raw), assignments.contains(where: { $0.key == "PATH" }) {
                throw Problem("A custom PATH may select a different wrapper. Use /usr/bin/\(wrapper.raw) explicitly to merge.")
            }
            switch wrapper.raw {
            case "env", "/usr/bin/env":
                if prefix.first?.raw == "--" { prefix.removeFirst() }
                collect()
            case "arch", "/usr/bin/arch":
                guard let flag = prefix.popFirst(), ["-arm64", "-arm64e", "-x86_64"].contains(flag.raw) else {
                    throw Problem("Only arch with one explicit architecture flag can be merged.")
                }
            default:
                throw Problem("This wrapper cannot be merged safely. Only env (without environment-changing flags) and arch with one architecture flag are supported.")
            }
        }
        let replacements = Dictionary(uniqueKeysWithValues: zip(overrideKeys, overrides))
        var changedOverrides: Set<String> = []
        var changedHookPath = false
        var changedSwitch = false
        var seen: Set<String> = []
        var insertedSwitch = false
        var edits: [(Range<Int>, String)] = []
        for word in assignments {
            guard let key = word.key else { continue }
            if key.hasPrefix(hookPrefix) {
                let replacement = insertedSwitch ? "" : switchAssignment
                if !word.raw.utf8.elementsEqual(replacement.utf8) { changedSwitch = true }
                edits.append((word.range, replacement))
                insertedSwitch = true
                continue
            }
            if !seen.insert(key).inserted {
                // Only explicit overrides tell us which of several existing values to keep.
                guard replacements[key] != nil else {
                    throw Problem("Multiple \(key) assignments make the launch environment ambiguous.")
                }
                changedOverrides.insert(key)
                edits.append((word.range, ""))
            } else if let replacement = replacements[key] {
                if word.raw != replacement {
                    changedOverrides.insert(key)
                    edits.append((word.range, replacement))
                }
            } else if key == "WINEDLLPATH", let value = word.value {
                let merged = try mergePaths(value, dll: dll, knownHooks: knownHooks, home: home)
                if !merged.utf8.elementsEqual(value.utf8) {
                    changedHookPath = true
                    edits.append((word.range, "WINEDLLPATH=" + quote(merged)))
                }
            }
        }
        var missing: [String] = []
        if !seen.contains("WINEDLLPATH") { missing.append(defaults[0]) }
        if !insertedSwitch { missing.append(switchAssignment) }
        changedOverrides.formUnion(overrideKeys.filter { !seen.contains($0) })
        missing += zip(overrideKeys, overrides).compactMap { seen.contains($0.0) ? nil : $0.1 }
        if !missing.isEmpty, let index = words.first?.range.lowerBound {
            edits.append((index..<index, missing.joined(separator: " ") + " "))
        }
        var output = bytes
        for (range, value) in edits.sorted(by: { ($0.0.lowerBound, $0.0.upperBound) > ($1.0.lowerBound, $1.0.upperBound) }) {
            output.replaceSubrange(range, with: value.utf8)
        }
        var changes: [Change] = []
        if changedHookPath || !seen.contains("WINEDLLPATH") { changes.append(.hookPath) }
        if changedSwitch || !insertedSwitch { changes.append(.inlineSwitch) }
        if !changedOverrides.isEmpty { changes.append(.overrides(overrideKeys.filter { changedOverrides.contains($0) })) }
        return Preview(after: String(decoding: output, as: UTF8.self), changes: changes,
                       savedConfigName: savedConfigName(in: assignments, configs: configs))
    }

    // Name a saved descriptor only when both the sole inline opt-in and sole DLL directory agree.
    // A list with additional paths may contain another hook; never infer live NotProton state.
    private static func savedConfigName(in assignments: [Word], configs: [ExistingConfig]) -> String? {
        let switches = assignments.filter { $0.key?.hasPrefix(hookPrefix) == true }
        let paths = assignments.filter { $0.key == "WINEDLLPATH" }
        guard switches.count == 1, switches[0].value == "1", paths.count == 1,
              let folder = paths[0].value, !folder.contains(":") else { return nil }
        let matches = configs.filter { config in
            guard let launch = config.launch, switches[0].key == config.identifier else { return false }
            return folder.utf8.elementsEqual(launch.dll.deletingLastPathComponent().path.utf8)
        }
        return matches.count == 1 ? matches[0].name : nil
    }

    private static func mergePaths(_ value: String, dll: URL, knownHooks: [URL], home: URL) throws -> String {
        let chosen = dll.deletingLastPathComponent().path
        let known = Set((knownHooks + [dll]).map { $0.deletingLastPathComponent().canonical.path })
        let shared = home.appendingPathComponent("Library/Application Support/Lightscale/wine").canonical.path
        var result: [String] = []
        var replaced = false
        for item in value.components(separatedBy: ":") {
            guard item.hasPrefix("/") else {
                throw Problem("WINEDLLPATH contains a relative or empty entry. Resolve which directory it loads before merging.")
            }
            let path = URL(fileURLWithPath: item).canonical
            let name = path.lastPathComponent
            let hasHook = FileManager.default.fileExists(atPath: path.appendingPathComponent("lsfghook.dll").path)
            let standardHook = path.path == "/Applications/Lightscale.app/Contents/Resources/Hook"
                || (path.deletingLastPathComponent().path == shared
                    && (name == "x86_64-windows" || name.hasPrefix("x86_64-windows-v")))
            if known.contains(path.path) || hasHook || standardHook {
                if !replaced { result.append(chosen); replaced = true }
            } else {
                result.append(item)
            }
        }
        if !replaced { result.append(chosen) }
        return result.joined(separator: ":")
    }

    private static func quote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    private struct Word {
        let range: Range<Int>
        let raw: String
        let key: String?
        let value: String?
    }

    private static func space(_ byte: UInt8) -> Bool { byte == 32 || byte == 9 }

    private static func words(in bytes: [UInt8]) throws -> [Word] {
        let unsafe = Problem("Launch options contain unsupported shell syntax. Use one simple command with literal values: no substitutions, globs, comments, pipes, redirects, or command chains.")
        let operators = Set(";&|<>(){}*?[]`$~".utf8)
        guard bytes.allSatisfy({ $0 == 9 || ($0 >= 32 && $0 != 127) }) else { throw unsafe }
        var i = 0
        var result: [Word] = []
        while i < bytes.count {
            if space(bytes[i]) { i += 1; continue }
            let start = i
            var literal: [UInt8] = []
            var quoted: UInt8? = nil
            var key: String?
            var valueStart: Int?
            while i < bytes.count {
                let byte = bytes[i]
                if byte == quoted { quoted = nil }
                else if quoted == 39 { literal.append(byte) }
                else if byte == 92 {
                    guard i + 1 < bytes.count else { throw unsafe }
                    let next = bytes[i + 1]
                    if quoted == nil || [34, 36, 92, 96].contains(next) {
                        i += 1
                        literal.append(next)
                    } else { literal.append(byte) }
                } else if quoted == 34 {
                    guard byte != 36 && byte != 96 else { throw unsafe }
                    literal.append(byte)
                } else if space(byte) { break }
                else if byte == 39 || byte == 34 { quoted = byte }
                else {
                    guard !operators.contains(byte), !(i == start && byte == 35) else { throw unsafe }
                    if byte == 61, valueStart == nil {
                        let name = String(decoding: bytes[start..<i], as: UTF8.self)
                        if name.range(of: #"\A[A-Za-z_][A-Za-z_0-9]*\z"#, options: .regularExpression) != nil {
                            key = name
                            valueStart = literal.count + 1
                        }
                    }
                    literal.append(byte)
                }
                i += 1
            }
            guard quoted == nil else { throw Problem("Launch options contain an unclosed shell quote.") }
            result.append(Word(range: start..<i, raw: String(decoding: bytes[start..<i], as: UTF8.self),
                               key: key, value: valueStart.map { String(decoding: literal[$0...], as: UTF8.self) }))
        }
        return result
    }
}
