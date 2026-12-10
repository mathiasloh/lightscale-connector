import CryptoKit
import Foundation

public struct Setup: Equatable {
    static let ownerHeader = "# Created by Lightscale Connector v1\n"
    public let game: SteamGame
    public let dll: URL
    public var toggle: String { Self.toggle(game.id) }
    public static func toggle(_ id: UInt32) -> String { "NOTPROTON_LIGHTSCALE_CONNECTOR_\(id)" }

    public init(game: SteamGame, payload: URL) throws {
        let dll = payload.appendingPathComponent("lsfghook.dll")
        try Self.checkDLLPath(dll)
        self.game = game
        self.dll = dll
    }

    static func checkDLLPath(_ dll: URL) throws {
        guard dll.isFileURL, dll.path.hasPrefix("/"), dll.path.utf8.count < 1_016,
              dll.path.rangeOfCharacter(from: CharacterSet(charactersIn: ":|\\%").union(.controlCharacters)) == nil else {
            throw Problem("The Lightscale payload path is too long or contains a character Steam, Wine, or NotProton can't pass safely.")
        }
    }

    public var pathAssignment: String { Self.pathAssignment(for: dll) }

    static func pathAssignment(for dll: URL) -> String {
        "WINEDLLPATH='\(dll.deletingLastPathComponent().path.replacingOccurrences(of: "'", with: "'\"'\"'"))'"
    }

    public func assignments(options: LaunchOptions = LaunchOptions()) -> String {
        ([pathAssignment, "\(toggle)=1"] + options.assignments).joined(separator: " ")
    }

    public func launchOption(options: LaunchOptions = LaunchOptions()) -> String {
        "\(assignments(options: options)) %command%"
    }
    public var descriptor: String {
        Self.ownerHeader + """
        [\(toggle)]
        label = Lightscale Connector (Steam \(game.id))
        description = Opt in with this game's Steam launch options. Keep the original launcher.
        on = 1
        off = 0
        apps = \(game.id)
        compatible_with = rosetta
        graphics_backends = d3dmetal
        processes = \(game.executable.lastPathComponent)
        inject = 1
        requires = \(dll.path)

        """
    }
}

public struct Installation {
    public let home: URL
    public var support: URL { home.appendingPathComponent("Library/Application Support/notproton") }
    public var plugins: URL { support.appendingPathComponent("plugins") }
    public var payload: URL { home.appendingPathComponent("Library/Application Support/Lightscale/wine/x86_64-windows") }
    public let officialApp: URL
    public var lightscaleLog: URL { home.appendingPathComponent("Library/Logs/Lightscale.log") }

    public init(home: URL, officialApp: URL = URL(fileURLWithPath: "/Applications/Lightscale.app")) {
        self.home = home.canonical
        self.officialApp = officialApp
    }

    public func payload(for source: URL?) -> URL {
        let source = source ?? officialApp
        let selected = source.canonical
        return (selected.pathExtension.lowercased() == "app"
            ? selected.appendingPathComponent("Contents/Resources/Hook") : selected).canonical
    }

    public func checkPayload(_ payload: URL) throws {
        let dll = payload.appendingPathComponent("lsfghook.dll")
        guard regularFile(dll), let bytes = try? prefix(dll, count: 65_536),
              isAMD64PE(bytes, dll: true), bytes.count >= 80,
              bytes[64..<80].elementsEqual("Wine builtin DLL".utf8),
              regularFile(payload.appendingPathComponent("lsfghook.so")),
              regularFile(payload.appendingPathComponent("liblsfgbridge.dylib")) else {
            throw Problem("Missing or invalid Lightscale hook files in \(payload.path). Use a complete payload from one trusted build.")
        }
    }

    public func check(payload: URL) throws {
        guard regularFile(URL(fileURLWithPath: "/Library/Apple/usr/share/rosetta/rosetta")) else {
            throw Problem("Install Apple Rosetta before setting up Lightscale. Select a Rosetta NotProton tool, not FEX.")
        }
        let version = try? smallText(support.appendingPathComponent("dylib.version"))
        guard version == "1.3.0", regularFile(support.appendingPathComponent("plugin-host.dylib")) else {
            throw Problem("Install or repair NotProton v1.3.0 and its plugin host through the NotProton app.")
        }
        let tools = home.appendingPathComponent("Library/Application Support/Steam/compatibilitytools.d")
        let entries = (try? FileManager.default.contentsOfDirectory(at: tools, includingPropertiesForKeys: nil)) ?? []
        // Pin the launch script because WINEDLLPATH and inline opt-in behavior are version-specific.
        let expectedRun = "ea1b381fda293e93bbfb5d96c91e164310db8f16e700fbbaf3a8b93e7b2f6bdf"
        let ready = entries.contains { tool in
            let run = tool.appendingPathComponent("run")
            guard (try? smallText(tool.appendingPathComponent("flavor"))) == "rosetta",
                  let build = try? smallText(tool.appendingPathComponent("build")),
                  build.range(of: #"^[A-Za-z0-9][A-Za-z0-9.-]*$"#, options: .regularExpression) != nil,
                  regularFile(run), FileManager.default.isExecutableFile(atPath: run.path),
                  let data = try? prefix(run, count: 524_289), data.count <= 524_288,
                  SHA256.hash(data: data).map({ String(format: "%02x", Int($0)) }).joined() == expectedRun else {
                return false
            }
            let wine = support.appendingPathComponent("runners/crossover-\(build)/CrossOver/lib/wine/x86_64-unix/wine")
            return FileManager.default.isExecutableFile(atPath: wine.path) && regularFile(wine)
        }
        guard ready else {
            throw Problem("No unmodified NotProton v1.3.0 Rosetta tool with an installed runner was found. Install it through NotProton and select that tool for this game.")
        }

        try checkPayload(payload)
        let lossless = home.appendingPathComponent("Library/Application Support/Lightscale/lossless/Lossless.dll")
        guard regularFile(lossless) else {
            throw Problem("Import your licensed Lossless.dll in Lightscale first. This connector doesn't copy or bundle it.")
        }
    }

    private func smallText(_ url: URL) throws -> String? {
        guard regularFile(url) else { return nil }
        return String(data: try prefix(url, count: 128), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
