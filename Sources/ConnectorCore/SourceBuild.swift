import Darwin
import Foundation

public struct GitHubBranch: Equatable, Sendable {
    public let repository: String
    public let branch: String
    public var url: String { "https://github.com/\(repository).git" }
    var ref: String { "refs/heads/\(branch)" }

    public init(repository: String, branch: String) throws {
        let parts = repository.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2,
              matches(parts[0], #"\A[A-Za-z0-9](?:[A-Za-z0-9-]{0,37}[A-Za-z0-9])?\z"#),
              !parts[0].contains("--"),
              matches(parts[1], #"\A[A-Za-z0-9][A-Za-z0-9._-]{0,99}\z"#),
              !parts[1].contains(".."), !parts[1].hasSuffix("."), !parts[1].lowercased().hasSuffix(".git") else {
            throw Problem("Enter a public GitHub repository as owner/repo, not a URL.")
        }
        let segments = branch.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard branch.utf8.count <= 200, !matches(branch, #"\A[0-9a-fA-F]{40}\z"#),
              !branch.hasPrefix("refs/"), !branch.contains(".."),
              segments.allSatisfy({
                  matches($0, #"\A[A-Za-z0-9][A-Za-z0-9._-]*\z"#)
                      && !$0.hasSuffix(".") && !$0.lowercased().hasSuffix(".lock")
              }) else {
            throw Problem("Enter a branch name such as fix/my-branch. Use letters, numbers, dots, underscores, hyphens and slashes; start each part with a letter or number. No tags, commit IDs or refs/ prefixes.")
        }
        self.repository = repository
        self.branch = branch
    }
}

public struct PinnedSource: Equatable, Sendable {
    public let request: GitHubBranch
    public let commit: String
    fileprivate let workspace: URL
}

public struct SourceBuild: Sendable {
    public enum Update: Sendable {
        case stage(String)
        case output(String)
    }
    public typealias Progress = @Sendable (Update) async -> Void
    private let home: URL
    private var support: URL { home.appendingPathComponent("Library/Application Support/Lightscale Connector") }
    private static let pin = "refs/connector/pin"
    private static let modules = [
        "vendor/imgui": "https://github.com/ocornut/imgui.git",
        "vendor/lsfg-metal": "https://github.com/MaximKotliar/lsfg-metal.git",
        "vendor/lss-metal": "https://github.com/MaximKotliar/lss-metal.git",
        "vendor/nss-metal": "https://github.com/MaximKotliar/nss-metal.git",
    ]

    public init(home: URL) { self.home = home.canonical }

    public func fetch(_ request: GitHubBranch, progress: Progress) async throws -> PinnedSource {
        let workspace = try newDirectory(in: "Staging", name: UUID().uuidString)
        do {
            let checkout = workspace.appendingPathComponent("source")
            let git = BuildGit(workspace: workspace)
            await progress(.stage("Fetching \(request.url) · \(request.branch) (no checkout or build) …"))
            try git.run(["init", "--template=", "--initial-branch=connector", checkout.path], in: workspace)
            let output = try git.run(["fetch", "--depth=1", "--no-tags", "--no-recurse-submodules",
                                      "--no-auto-maintenance", request.url, "\(request.ref):\(Self.pin)"], in: checkout)
            if !output.isEmpty { await progress(.output(output)) }
            let commit = try git.run(["rev-parse", "--verify", "\(Self.pin)^{commit}"], in: checkout)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard fullCommit(commit) else { throw Problem("Git did not resolve the branch to a full commit ID.") }
            return PinnedSource(request: request, commit: commit, workspace: workspace)
        } catch {
            try? discardWorkspace(workspace)
            throw error
        }
    }

    public func discard(_ source: PinnedSource) throws { try discardWorkspace(source.workspace) }

    public func build(_ source: PinnedSource, progress: Progress) async throws -> URL {
        defer { try? discard(source) }
        let checkout = source.workspace.appendingPathComponent("source")
        let git = BuildGit(workspace: source.workspace)
        await progress(.stage("Checking out approved commit \(source.commit) …"))
        // Read the approved tree, not submodule URLs or paths from an existing worktree.
        let config = try git.run(["config", "--no-includes", "--null", "--blob=\(source.commit):.gitmodules", "--list"], in: checkout)
        let tree = try git.run(["ls-tree", "-r", "-z", "--full-tree", source.commit], in: checkout, limit: 512 * 1024)
        let modules = try Self.validatedModules(config: config, tree: tree)
        try git.run(["checkout", "--detach", source.commit], in: checkout)
        let head = try git.run(["rev-parse", "--verify", "HEAD"], in: checkout)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let script = checkout.appendingPathComponent("scripts/build-app.sh")
        guard head == source.commit, script.canonical.path == script.path, regularFile(script) else {
            throw Problem("The approved checkout does not contain a regular scripts/build-app.sh.")
        }
        await progress(.stage("Fetching the four pinned Lightscale submodules (non-recursive) …"))
        let update = try git.run(["submodule", "update", "--init", "--checkout", "--depth=1", "--"] + modules, in: checkout)
        if !update.isEmpty { await progress(.output(update)) }

        let app = checkout.appendingPathComponent("build/Lightscale.app")
        guard !FileManager.default.fileExists(atPath: app.path) else {
            throw Problem("Lightscale.app already exists in this checkout before building.")
        }
        await progress(.stage("Running approved scripts/build-app.sh …"))
        var environment = git.environment
        // The script optionally reads the local Lossless.dll and GPTK from the real home.
        environment["HOME"] = home.path
        let output = try Command.run("/bin/bash", [script.path], in: checkout, environment: environment,
                                     stage: "scripts/build-app.sh", limit: 16 * 1024, keepTail: true)
        if !output.isEmpty { await progress(.output(output)) }
        await progress(.stage("Validating and retaining the built app …"))
        return try retain(app, commit: source.commit)
    }

    static func validatedModules(config: String, tree: String) throws -> [String] {
        let expected = Set(modules.flatMap { path, url in
            ["submodule.\(path).path\n\(path)", "submodule.\(path).url\n\(url)"]
        })
        let entries = config.split(separator: "\0").map(String.init)
        guard entries.count == expected.count, Set(entries) == expected else {
            throw Problem("The approved commit changes Lightscale’s known submodule paths, HTTPS GitHub URLs, or settings. No submodules were fetched.")
        }
        let entriesWithLinks = tree.split(separator: "\0").filter { $0.hasPrefix("160000 ") }
        let links = entriesWithLinks.compactMap { entry -> String? in
            let fields = entry.split(separator: "\t", maxSplits: 1)
            let metadata = fields[0].split(separator: " ")
            guard fields.count == 2, metadata.count == 3, metadata[1] == "commit", fullCommit(String(metadata[2])) else {
                return nil
            }
            return String(fields[1])
        }
        guard entriesWithLinks.count == modules.count, links.count == modules.count, Set(links) == Set(modules.keys) else {
            throw Problem("The approved tree does not have exactly the four expected pinned Lightscale submodules.")
        }
        return links.sorted()
    }

    func retain(_ app: URL, commit: String) throws -> URL {
        let fm = FileManager.default
        guard fullCommit(commit), app.canonical.path == app.path, directory(app) else {
            throw Problem("The build did not produce a regular build/Lightscale.app directory.")
        }
        let folder = try newDirectory(in: "Builds", name: "\(commit)-\(UUID().uuidString)")
        let copy = folder.appendingPathComponent("Lightscale.app")
        do {
            try fm.copyItem(at: app, to: copy)
            let installation = Installation(home: home)
            let payload = installation.payload(for: copy)
            guard payload.path == copy.appendingPathComponent("Contents/Resources/Hook").path else {
                throw Problem("The built app’s hook folder is not inside the retained app.")
            }
            // A copied hook must not depend on any link back to staging or another build.
            var walkError: Error?
            guard let resources = fm.enumerator(at: payload, includingPropertiesForKeys: [.isSymbolicLinkKey],
                                                errorHandler: { _, error in walkError = error; return false }) else {
                throw Problem("Could not inspect the retained hook folder.")
            }
            for case let resource as URL in resources {
                guard try resource.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
                    throw Problem("The retained hook folder contains a symbolic link: \(resource.lastPathComponent).")
                }
            }
            if let walkError { throw walkError }
            try installation.checkPayload(payload)
            try Setup.checkDLLPath(payload.appendingPathComponent("lsfghook.dll"))
            return copy
        } catch {
            try? fm.removeItem(at: folder)
            throw error
        }
    }

    private func newDirectory(in group: String, name: String) throws -> URL {
        let fm = FileManager.default
        let parent = support.appendingPathComponent(group)
        let privateMode: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        for folder in [support, parent] {
            guard folder.canonical.path == folder.path else {
                throw Problem("Connector build storage must not be redirected by a symbolic link: \(folder.path)")
            }
            try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: privateMode)
            let attributes = try fm.attributesOfItem(atPath: folder.path)
            guard attributes[.type] as? FileAttributeType == .typeDirectory,
                  (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
                  (attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700 else {
                throw Problem("Connector build storage must be a private directory owned by the current user: \(folder.path)")
            }
        }
        let folder = parent.appendingPathComponent(name)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: privateMode)
        return folder
    }

    private func discardWorkspace(_ workspace: URL) throws {
        try FileManager.default.removeItem(at: workspace)
    }
}

private func matches(_ value: String, _ pattern: String) -> Bool {
    value.range(of: pattern, options: .regularExpression) != nil
}

private func fullCommit(_ value: String) -> Bool { matches(value, #"\A[0-9a-f]{40}\z"#) }

private struct BuildGit {
    let environment: [String: String]

    init(workspace: URL) {
        var clean = [
            "HOME": workspace.path, "XDG_CONFIG_HOME": workspace.path, "TMPDIR": workspace.path,
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin", "LC_ALL": "C",
            "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_SYSTEM": "/dev/null",
            "GIT_TERMINAL_PROMPT": "0", "GIT_ASKPASS": "/usr/bin/false", "GIT_ALLOW_PROTOCOL": "https",
            "GIT_CONFIG_COUNT": "6",
            "GIT_CONFIG_KEY_0": "core.hooksPath", "GIT_CONFIG_VALUE_0": "/dev/null",
            "GIT_CONFIG_KEY_1": "credential.helper", "GIT_CONFIG_VALUE_1": "",
            "GIT_CONFIG_KEY_2": "http.followRedirects", "GIT_CONFIG_VALUE_2": "false",
            "GIT_CONFIG_KEY_3": "fetch.fsckObjects", "GIT_CONFIG_VALUE_3": "true",
            "GIT_CONFIG_KEY_4": "submodule.recurse", "GIT_CONFIG_VALUE_4": "false",
            "GIT_CONFIG_KEY_5": "core.protectHFS", "GIT_CONFIG_VALUE_5": "true",
        ]
        let xcode = "/Applications/Xcode.app/Contents/Developer"
        if directory(URL(fileURLWithPath: xcode)) { clean["DEVELOPER_DIR"] = xcode }
        environment = clean
    }

    @discardableResult
    func run(_ arguments: [String], in directory: URL, limit: Int = 16 * 1024) throws -> String {
        // Only diagnostic commands may drop older output; never parse truncated metadata.
        let keepTail = ["fetch", "checkout", "submodule"].contains(arguments[0])
        return try Command.run("/usr/bin/git", arguments, in: directory, environment: environment,
                               stage: "git \(arguments[0])", limit: limit, keepTail: keepTail)
    }
}

private enum Command {
    static func run(_ executable: String, _ arguments: [String], in directory: URL,
                    environment: [String: String], stage: String, limit: Int, keepTail: Bool) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() }
        catch { throw Problem("Could not start \(stage): \(error.localizedDescription)") }
        var bytes = Data()
        var truncated = false
        while true {
            let chunk = pipe.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            bytes.append(chunk)
            if bytes.count > limit {
                truncated = true
                if keepTail { bytes.removeFirst(bytes.count - limit) }
                else { bytes.removeLast(bytes.count - limit) }
            }
        }
        process.waitUntilExit()
        let log = (truncated ? "[Output shortened]\n" : "") + String(decoding: bytes, as: UTF8.self)
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw Problem("\(stage) failed (status \(process.terminationStatus)).\n\(log)")
        }
        guard keepTail || !truncated else { throw Problem("\(stage) returned too much data to verify safely.") }
        return log
    }
}
