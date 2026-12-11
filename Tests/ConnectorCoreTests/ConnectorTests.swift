import Foundation
import XCTest
@testable import ConnectorCore

final class ConnectorTests: XCTestCase {
    func testExternalLibraryMatchesOnlyInstalledAppContainingTheAMD64EXE() throws {
        try fixture { root, manifest, exe in
            let games = try SteamGame.matches(for: exe)
            XCTAssertEqual(games.map(\.id), [42])
            XCTAssertEqual(games.first?.name, "A \"Real\" Game")
            XCTAssertEqual(games.first?.executable, exe)

            let sibling = root.appendingPathComponent("Library/steamapps/common/Game Companion/Game Shipping.exe")
            try FileManager.default.createDirectory(at: sibling.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: exe, to: sibling)
            XCTAssertThrowsError(try SteamGame(manifest: manifest, executable: sibling))
            XCTAssertTrue(try SteamGame.matches(for: sibling).isEmpty)

            var x86 = try Data(contentsOf: exe)
            x86.replaceSubrange(132..<134, with: [0x4c, 0x01])
            try x86.write(to: exe)
            XCTAssertThrowsError(try SteamGame.matches(for: exe))
        }
    }

    func testPlanUsesOnlyExactProcessAndOptInAndQuotesLiteralSearchPath() throws {
        try fixture { root, manifest, exe in
            let game = try SteamGame(manifest: manifest, executable: exe)
            let payload = root.appendingPathComponent("Player's $HOME/Lightscale")
            let plan = try Setup(game: game, payload: payload)
            let assignments = "WINEDLLPATH='\(root.path)/Player'\"'\"'s $HOME/Lightscale' NOTPROTON_LIGHTSCALE_CONNECTOR_42=1"
            XCTAssertEqual(plan.assignments(), assignments)
            XCTAssertEqual(plan.launchOption(), "\(assignments) %command%")
            var options = LaunchOptions()
            try options.set(.hud, to: "1")
            XCTAssertEqual(plan.assignments(options: options), "\(assignments) LSFG_HUD=1")
            XCTAssertEqual(plan.launchOption(options: options), "\(assignments) LSFG_HUD=1 %command%")
            try options.set(.hud, to: nil)
            XCTAssertEqual(plan.launchOption(options: options), "\(assignments) %command%")
            XCTAssertEqual(plan.descriptor.split(separator: "\n").filter { $0.hasPrefix("processes") }, ["processes = Game Shipping.exe"])
            XCTAssertTrue(plan.descriptor.contains("requires = \(payload.path)/lsfghook.dll\n"))
            XCTAssertTrue(plan.descriptor.contains("apps = 42\n"))
            XCTAssertTrue(plan.descriptor.contains("inject = 1\n"))
            XCTAssertTrue(plan.descriptor.contains("graphics_backends = d3dmetal\n"))
            XCTAssertFalse(plan.descriptor.contains("env ="))
            XCTAssertThrowsError(try Setup(game: game, payload: root.appendingPathComponent("unsafe:directory")))
        }
    }

    func testExplicitLaunchOverridesMatchHookSettingsWithoutChangingTheDescriptor() throws {
        try fixture { root, manifest, exe in
            let plan = try Setup(game: SteamGame(manifest: manifest, executable: exe),
                                 payload: root.appendingPathComponent("Lightscale"))
            var options = LaunchOptions()
            try options.set(.frameGeneration, to: "4")
            try options.set(.mode, to: "0")
            try options.set(.dlssReplacement, to: "nss")
            try options.set(.displayScaling, to: "ls1")
            try options.set(.hud, to: "0")
            try options.set(.motionDetail, to: "0.25")
            try options.set(.pacingBuffer, to: "20")
            try options.set(.nssQuality, to: "high")
            try options.set(.scalerSharpness, to: "0.5")
            try options.set(.hudSize, to: "1.25")

            let expected = "LSFG_FG=1 LSFG_MULTIPLIER=4 LSFG_PERFORMANCE=0 LSFG_UPSCALER=nss LSFG_SCALER=ls1 LSFG_HUD=0 LSFG_FLOW_SCALE=0.25 LSFG_BUFFER_MS=20 LSFG_NSS_QUALITY=high LSFG_SCALER_SHARPNESS=0.5 LSFG_HUD_SCALE=1.25"
            XCTAssertEqual(plan.assignments(options: options), "\(plan.assignments()) \(expected)")
            XCTAssertEqual(plan.launchOption(options: options), "\(plan.assignments()) \(expected) %command%")
            XCTAssertFalse(plan.descriptor.contains("LSFG_"))

            try options.set(.frameGeneration, to: "0")
            let off = plan.assignments(options: options)
            XCTAssertTrue(off.contains(" LSFG_FG=0 "))
            XCTAssertFalse(off.contains("LSFG_MULTIPLIER="))
        }
    }

    func testFrameCapChoicesProduceLaunchAssignmentsAndCanBeInherited() throws {
        try fixture { root, manifest, exe in
            let plan = try Setup(game: SteamGame(manifest: manifest, executable: exe),
                                 payload: root.appendingPathComponent("Lightscale"))
            var options = LaunchOptions()
            XCTAssertEqual(plan.launchOption(options: options), "\(plan.assignments()) %command%")
            for value in ["0", "auto", "30", "40", "45", "60", "90", "120"] {
                try options.set(.frameCap, to: value)
                XCTAssertEqual(plan.launchOption(options: options), "\(plan.assignments()) LSFG_FPS_CAP=\(value) %command%")
            }
            XCTAssertThrowsError(try options.set(.frameCap, to: "60; echo unsafe"))
            XCTAssertThrowsError(try options.set(.frameCap, to: "75"))
            XCTAssertEqual(options[.frameCap], "120")
            try options.set(.frameCap, to: nil)
            XCTAssertEqual(plan.launchOption(options: options), "\(plan.assignments()) %command%")
        }
    }

    func testInvalidLaunchValuesCannotReplaceAPreviousOverrideOrAddAnAssignment() throws {
        try fixture { root, manifest, exe in
            let plan = try Setup(game: SteamGame(manifest: manifest, executable: exe),
                                 payload: root.appendingPathComponent("Lightscale"))
            var options = LaunchOptions()
            try options.set(.hudSize, to: "2.0")
            let invalid: [(LaunchSetting, String)] = [
                (.hudSize, "nan"), (.hudSize, "2.25"), (.motionDetail, "0.2"), (.pacingBuffer, "21"),
                (.scalerSharpness, "-0.25"), (.frameGeneration, "3"), (.dlssReplacement, "fsr"),
                (.hud, "1 %command%"), (.displayScaling, "off; echo unsafe"), (.nssQuality, "low"),
            ]
            for (setting, value) in invalid {
                XCTAssertThrowsError(try options.set(setting, to: value), "\(setting.title): \(value)")
            }
            XCTAssertEqual(plan.launchOption(options: options), "\(plan.assignments()) LSFG_HUD_SCALE=2.0 %command%")
        }
    }

    func testLocalAppAndHookFolderUseSameCanonicalPayloadAndRejectMissingFiles() throws {
        try fixture { root, manifest, exe in
            let app = root.appendingPathComponent("Lightscale.app")
            let installation = Installation(home: root, officialApp: app)
            let hook = app.appendingPathComponent("Contents/Resources/Hook")
            try FileManager.default.createDirectory(at: hook, withIntermediateDirectories: true)
            var dll = try Data(contentsOf: exe)
            dll.replaceSubrange(64..<80, with: Array("Wine builtin DLL".utf8))
            dll[151] = 0x20
            try dll.write(to: hook.appendingPathComponent("lsfghook.dll"))
            try Data().write(to: hook.appendingPathComponent("lsfghook.so"))
            try Data().write(to: hook.appendingPathComponent("liblsfgbridge.dylib"))
            let alias = root.appendingPathComponent("Hook alias")
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: hook)
            let fromApp = installation.payload(for: app)
            XCTAssertEqual(fromApp, installation.payload(for: alias))
            XCTAssertEqual(installation.payload(for: nil), fromApp)
            XCTAssertEqual(installation.payload(for: installation.payload), installation.payload.resolvingSymlinksInPath())
            try installation.checkPayload(fromApp)
            let setup = try Setup(game: SteamGame(manifest: manifest, executable: exe), payload: fromApp)
            XCTAssertEqual(setup.dll.path, hook.appendingPathComponent("lsfghook.dll").path)
            XCTAssertTrue(setup.descriptor.contains("requires = \(setup.dll.path)\n"))
            XCTAssertTrue(setup.pathAssignment.contains(fromApp.path))
            try FileManager.default.removeItem(at: hook.appendingPathComponent("lsfghook.so"))
            XCTAssertThrowsError(try installation.checkPayload(installation.payload(for: nil)))
            XCTAssertEqual(installation.payload(for: nil), fromApp)
        }
    }

    func testInstallRefusesForeignOrModifiedConfigAndUndoRemovesOnlyUnchangedOwnedFiles() throws {
        try fixture { root, manifest, exe in
            let plan = try Setup(game: SteamGame(manifest: manifest, executable: exe), payload: root)
            let folder = root.appendingPathComponent("plugins")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let store = ConfigStore(folder: folder)
            let target = store.path(42)
            let duplicate = folder.appendingPathComponent("existing.conf")
            try "[NOTPROTON_LIGHTSCALE_CONNECTOR_42]\nlabel = Existing\n".write(to: duplicate, atomically: false, encoding: .utf8)
            XCTAssertThrowsError(try store.install(plan))
            XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
            try "[NOTPROTON_UNRELATED]\nlabel = Existing\n".write(to: duplicate, atomically: false, encoding: .utf8)
            let original = try Data(contentsOf: duplicate)

            // Even identical preregistered bytes are not evidence that the Connector created the file.
            try Data(plan.descriptor.utf8).write(to: target)
            XCTAssertThrowsError(try store.install(plan))
            XCTAssertThrowsError(try store.remove(42))
            XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), plan.descriptor)
            try FileManager.default.removeItem(at: target)
            try FileManager.default.createSymbolicLink(at: target, withDestinationURL: root.appendingPathComponent("missing"))
            XCTAssertThrowsError(try store.install(plan))
            XCTAssertThrowsError(try store.remove(42))
            XCTAssertTrue(try FileManager.default.destinationOfSymbolicLink(atPath: target.path).hasSuffix("/missing"))
            try FileManager.default.removeItem(at: target)

            try store.install(plan)
            XCTAssertTrue(try store.isInstalled(plan))
            XCTAssertEqual(try store.installedIDs(), [42])
            let switched = try Setup(game: plan.game, payload: root.appendingPathComponent("other build"))
            XCTAssertThrowsError(try store.isInstalled(switched))
            XCTAssertThrowsError(try store.install(switched))
            XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), plan.descriptor)
            try store.remove(42)
            try store.install(switched)
            XCTAssertTrue(try store.isInstalled(switched))
            try store.remove(42)
            XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
            XCTAssertEqual(try Data(contentsOf: duplicate), original)

            try store.install(plan)
            let edited = plan.descriptor + "# edited\n"
            try edited.write(to: target, atomically: false, encoding: .utf8)
            XCTAssertThrowsError(try store.remove(42))
            XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), edited)
        }
    }

    func testPublicGitHubBranchRejectsAmbiguousRefsAndOtherTransportSyntax() throws {
        let request = try GitHubBranch(repository: "alice/lightscale", branch: "fix/example")
        XCTAssertEqual(request.url, "https://github.com/alice/lightscale.git")
        XCTAssertEqual(request.ref, "refs/heads/fix/example")
        for repository in ["https://github.com/alice/lightscale", "alice@evil.test/lightscale", "alice/repo.git", "alice/repo%2fother", "alice/repo\n", "alice//repo", "../repo", "-alice/repo"] {
            XCTAssertThrowsError(try GitHubBranch(repository: repository, branch: "main"), repository)
        }
        for branch in ["", "refs/tags/v1", "refs/heads/main", "7af84c50985de1374ec520c9068ba4c1333106c0", "-main", "a/../main", "a//main", "a.lock/main", "a:main", "main@{1}", "main\n"] {
            XCTAssertThrowsError(try GitHubBranch(repository: "alice/lightscale", branch: branch), branch)
        }
    }

    func testSubmodulePlanRejectsChangedURLsOverridesAndUnpinnedEntries() throws {
        let pinned = [
            "vendor/imgui": "c1aaac65e896a45f81f47a4d68f9959e0f86c859",
            "vendor/lsfg-metal": "80499f96bf27e9a34e0a29ae20217a4e14c6178d",
            "vendor/lss-metal": "84113573b75b4f305efea11286f67908841a1fe3",
            "vendor/nss-metal": "912dcc172b7f2bab531fb307852b3cf4cd021462",
        ]
        let config = pinned.keys.sorted().map { path in
            let repo = (path as NSString).lastPathComponent
            let owner = repo == "imgui" ? "ocornut" : "MaximKotliar"
            return "submodule.\(path).path\n\(path)\0submodule.\(path).url\nhttps://github.com/\(owner)/\(repo).git\0"
        }.joined()
        let tree = pinned.map { "160000 commit \($0.value)\t\($0.key)\0" }.joined()
        XCTAssertEqual(try SourceBuild.validatedModules(config: config, tree: tree), pinned.keys.sorted())
        for url in ["file:///tmp/imgui.git", "ssh://github.com/ocornut/imgui.git", "https://someone.example/imgui.git", "https://github.com/other/imgui.git", "../imgui.git"] {
            let changed = config.replacingOccurrences(of: "https://github.com/ocornut/imgui.git", with: url)
            XCTAssertThrowsError(try SourceBuild.validatedModules(config: changed, tree: tree), url)
        }
        XCTAssertThrowsError(try SourceBuild.validatedModules(config: config + "submodule.vendor/imgui.update\n!do-something\0", tree: tree))
        XCTAssertThrowsError(try SourceBuild.validatedModules(config: config, tree: tree.replacingOccurrences(of: "\tvendor/imgui\0", with: "\tvendor/not-imgui\0")))
        XCTAssertThrowsError(try SourceBuild.validatedModules(config: config, tree: tree + "160000 commit \(pinned["vendor/imgui"]!)\tvendor/extra\0"))
    }

    func testRepeatBuildKeepsIndependentCopiesAndInvalidPayloadDoesNotReplaceThem() throws {
        try fixture { root, _, exe in
            let fm = FileManager.default
            let builder = SourceBuild(home: root)
            let installation = Installation(home: root)
            let commit = "7af84c50985de1374ec520c9068ba4c1333106c0"
            let app = root.appendingPathComponent("staging/build/Lightscale.app")
            let hook = installation.payload(for: app)
            try fm.createDirectory(at: hook, withIntermediateDirectories: true)
            var dll = try Data(contentsOf: exe)
            dll.replaceSubrange(64..<80, with: Array("Wine builtin DLL".utf8))
            dll[151] = 0x20
            try dll.write(to: hook.appendingPathComponent("lsfghook.dll"))
            let native = hook.appendingPathComponent("lsfghook.so")
            let bridge = hook.appendingPathComponent("liblsfgbridge.dylib")
            try Data([1]).write(to: native)
            try Data([2]).write(to: bridge)
            let first = try builder.retain(app, commit: commit)
            try Data([3]).write(to: native)
            let second = try builder.retain(app, commit: commit)
            XCTAssertNotEqual(first, second)
            XCTAssertTrue(first.path.contains("/Lightscale Connector/Builds/\(commit)-"))

            try fm.removeItem(at: bridge)
            XCTAssertThrowsError(try builder.retain(app, commit: commit))
            try fm.createSymbolicLink(at: bridge, withDestinationURL: installation.payload(for: first).appendingPathComponent(bridge.lastPathComponent))
            XCTAssertThrowsError(try builder.retain(app, commit: commit))
            try fm.removeItem(at: app)
            XCTAssertEqual(try Data(contentsOf: installation.payload(for: first).appendingPathComponent(native.lastPathComponent)), Data([1]))
            XCTAssertEqual(try Data(contentsOf: installation.payload(for: second).appendingPathComponent(native.lastPathComponent)), Data([3]))
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: first.deletingLastPathComponent().deletingLastPathComponent().path).count, 2)
        }
    }

    func testExistingRDRDescriptorsUseTheirOwnSwitchAndHookFolder() throws {
        try fixture(id: 2668510, executableName: "RDR.exe") { root, manifest, exe in
            let game = try SteamGame(manifest: manifest, executable: exe)
            let (installation, store) = try catalogFixture(root)
            let variants = [
                ("lightscale-connector-2668510", "CONNECTOR_2668510", "Lightscale Connector (Steam 2668510)", "Library/Application Support/Lightscale/wine/x86_64-windows", "", "1"),
                ("lightscale-rdr-fork-qa", "RDR_FORK_QA", "Lightscale RDR fork QA", "Fork's QA/w", "~/", "qa"),
                ("lightscale-rdr-lifetime-qa", "RDR_LIFETIME_QA", "Lightscale RDR lifetime QA", "rdr-pe/lifetime-qa/w", "$HOME/", "1"),
                ("lightscale-rdr-test", "RDR_TEST", "Lightscale RDR test (no PE frame cap)", "rdr-pe/w", "", "1"),
                ("lightscale-rdr-v025", "RDR_V025", "Lightscale v0.25 (Steam 2668510)", "Library/Application Support/Lightscale/wine/x86_64-windows-v0.25", root.path + "/", "1"),
            ]
            for (name, suffix, label, path, prefix, value) in variants {
                try catalogHook(exe, in: root.appendingPathComponent(path))
                let text = rdrConfig("NOTPROTON_LIGHTSCALE_\(suffix)", label: label, dll: "\(prefix)\(path)/lsfghook.dll", on: value)
                try text.replacingOccurrences(of: "\n", with: "\r\n").write(
                    to: store.folder.appendingPathComponent(name + ".conf"), atomically: false, encoding: .utf8)
            }
            let rows = try store.existingConfigs(for: game, installation: installation)
            XCTAssertEqual(rows.map(\.name), variants.map { $0.2 })
            for (row, (_, suffix, _, path, _, value)) in zip(rows, variants) {
                let launch = try XCTUnwrap(row.launch)
                let directory = root.appendingPathComponent(path)
                let id = "NOTPROTON_LIGHTSCALE_\(suffix)"
                XCTAssertEqual(row.identifier, id)
                XCTAssertEqual(row.hookPaths, [directory.path + "/lsfghook.dll"])
                XCTAssertEqual(launch.dll.path, directory.path + "/lsfghook.dll")
                let quoted = path == "Fork's QA/w" ? "\(root.path)/Fork'\"'\"'s QA/w" : directory.path
                XCTAssertEqual(launch.assignments, "WINEDLLPATH='\(quoted)' \(id)=\(value)")
                XCTAssertEqual(launch.launchOption, "WINEDLLPATH='\(quoted)' \(id)=\(value) %command%")
                XCTAssertTrue(row.canTrash)
            }
        }
    }

    func testCatalogFiltersActualTargetsAndWithholdsUnsafeLaunchOptions() throws {
        try fixture(id: 2668510, executableName: "RDR.exe") { root, manifest, exe in
            let game = try SteamGame(manifest: manifest, executable: exe)
            let (installation, store) = try catalogFixture(root)
            let hook = root.appendingPathComponent("hook")
            try catalogHook(exe, in: hook)
            let dll = hook.appendingPathComponent("lsfghook.dll").path
            let base = rdrConfig("NOTPROTON_LIGHTSCALE_BASE", label: "Lightscale base", dll: dll)
            func write(_ name: String, _ text: String) throws {
                try text.write(to: store.folder.appendingPathComponent(name + ".conf"), atomically: false, encoding: .utf8)
            }
            try write("different-app", base.replacingOccurrences(of: "apps = 2668510", with: "apps = 2668511"))
            try write("different-process", base.replacingOccurrences(of: "processes = rdr.EXE", with: "processes = Launcher.exe"))
            try write("unrelated", "[NOTPROTON_OTHER]\nlabel = Other\napps = 2668510\nprocesses = rdr.EXE\n")
            try write("duplicate", base)
            try write("env", base.replacingOccurrences(of: "_BASE]", with: "_ENV]") + "env = WINEDLLPATH=/tmp\n")
            try write("alternative", base.replacingOccurrences(of: "_BASE]", with: "_ALT]") + "requires = /alternate/lsfghook.dll\n")
            try write("fallback", base.replacingOccurrences(of: "_BASE]", with: "_FALLBACK]").replacingOccurrences(of: "processes = rdr.EXE\n", with: ""))
            try write("other-id", base.replacingOccurrences(of: "NOTPROTON_LIGHTSCALE_BASE", with: "NOTPROTON_ENV_FOO"))
            try write("missing-native", base.replacingOccurrences(of: "_BASE]", with: "_MISSING]").replacingOccurrences(of: dll, with: root.path + "/lost/lsfghook.dll"))
            try write("shared", base.replacingOccurrences(of: "_BASE]", with: "_SHARED]") + "[NOTPROTON_UNRELATED]\nlabel = Other plugin\n")
            let rows = try store.existingConfigs(for: game, installation: installation)
            XCTAssertEqual(rows.map { $0.file.lastPathComponent }, ["alternative.conf", "duplicate.conf", "env.conf", "fallback.conf", "missing-native.conf", "other-id.conf", "shared.conf"])
            let issues = ["Alternative", "Conflicting plugin ID", "env", "Launcher fallback", "Missing or invalid", "outside the Lightscale"]
            for (row, issue) in zip(rows, issues) {
                XCTAssertNil(row.launch)
                XCTAssertTrue(row.issue?.contains(issue) == true, row.file.lastPathComponent)
            }
            let shared = try XCTUnwrap(rows.last)
            XCTAssertNotNil(shared.launch)
            XCTAssertFalse(shared.canTrash)
            XCTAssertThrowsError(try store.moveToTrash(shared) { _ in XCTFail("Must not trash a file with an unrelated plugin") })
            XCTAssertTrue(FileManager.default.fileExists(atPath: shared.file.path))
        }
    }

    func testConfirmedTrashRejectsEditsReplacementsAndSymlinkRedirects() throws {
        try fixture(id: 2668510, executableName: "RDR.exe") { root, manifest, exe in
            let game = try SteamGame(manifest: manifest, executable: exe)
            let (installation, store) = try catalogFixture(root)
            let descriptor = store.folder.appendingPathComponent("rdr.conf")
            let dll = root.appendingPathComponent("hook/lsfghook.dll")
            let text = rdrConfig("NOTPROTON_LIGHTSCALE_RDR", label: "Lightscale RDR", dll: dll.path)
            let data = Data(text.utf8)
            try data.write(to: descriptor)
            func row() throws -> ExistingConfig {
                try XCTUnwrap(store.existingConfigs(for: game, installation: installation).first)
            }
            var confirmed = try row()
            var received: [URL] = []
            let recordingTrash: (URL) -> Void = { received.append($0) }
            try store.moveToTrash(confirmed, trash: recordingTrash)
            XCTAssertEqual(received, [descriptor])
            XCTAssertEqual(try Data(contentsOf: descriptor), data)
            received = []

            let edited = Data(text.replacingOccurrences(of: "Lightscale RDR", with: "Lightscale Mod").utf8)
            try edited.write(to: descriptor)
            XCTAssertThrowsError(try store.moveToTrash(confirmed, trash: recordingTrash))
            XCTAssertEqual(try Data(contentsOf: descriptor), edited)

            confirmed = try row()
            try edited.write(to: descriptor, options: .atomic)
            XCTAssertThrowsError(try store.moveToTrash(confirmed, trash: recordingTrash), "Even identical bytes in a replaced file need new confirmation")

            confirmed = try row()
            let moved = root.appendingPathComponent("outside.conf")
            try FileManager.default.moveItem(at: descriptor, to: moved)
            try FileManager.default.createSymbolicLink(at: descriptor, withDestinationURL: moved)
            XCTAssertTrue(try store.existingConfigs(for: game, installation: installation).isEmpty)
            XCTAssertThrowsError(try store.moveToTrash(confirmed, trash: recordingTrash))
            XCTAssertEqual(try Data(contentsOf: moved), edited)

            try FileManager.default.removeItem(at: descriptor)
            try data.write(to: descriptor)
            confirmed = try row()
            let movedFolder = root.appendingPathComponent("other-plugins")
            try FileManager.default.moveItem(at: store.folder, to: movedFolder)
            try FileManager.default.createSymbolicLink(at: store.folder, withDestinationURL: movedFolder)
            XCTAssertThrowsError(try store.moveToTrash(confirmed, trash: recordingTrash))
            XCTAssertTrue(received.isEmpty)
            XCTAssertEqual(try Data(contentsOf: movedFolder.appendingPathComponent("rdr.conf")), data)
        }
    }

    private func rdrConfig(_ id: String, label: String, dll: String, on: String = "1") -> String {
        """
        [\(id)]
        label = \(label)
        apps = 2668510
        compatible_with = rosetta
        graphics_backends = d3dmetal
        processes = rdr.EXE
        on = \(on)
        off = 0
        inject = 1
        requires = \(dll)

        """
    }

    private func catalogFixture(_ root: URL) throws -> (Installation, ConfigStore) {
        let installation = Installation(home: root)
        try FileManager.default.createDirectory(at: installation.plugins, withIntermediateDirectories: true)
        return (installation, ConfigStore(folder: installation.plugins))
    }

    private func catalogHook(_ exe: URL, in folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var dll = try Data(contentsOf: exe)
        dll.replaceSubrange(64..<80, with: Array("Wine builtin DLL".utf8))
        dll[151] = 0x20
        try dll.write(to: folder.appendingPathComponent("lsfghook.dll"))
        try Data().write(to: folder.appendingPathComponent("lsfghook.so"))
        try Data().write(to: folder.appendingPathComponent("liblsfgbridge.dylib"))
    }

    private func fixture(id: UInt32 = 42, executableName: String = "Game Shipping.exe", _ use: (URL, URL, URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("ConnectorTests-\(UUID().uuidString)")
        let library = root.appendingPathComponent("Library/steamapps")
        let manifest = library.appendingPathComponent("appmanifest_\(id).acf")
        let exe = library.appendingPathComponent("common/Game/bin/\(executableName)")
        try FileManager.default.createDirectory(at: exe.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try #"""
        // A real manifest also includes nested depot data.
        "AppState" {
            "appid" "\#(id)"
            "name" "A \"Real\" Game"
            "installdir" "Game"
            "StateFlags" "4"
            "InstalledDepots" { "73" { "manifest" "74" "appid" "999" } }
        }
        """#.write(to: manifest, atomically: false, encoding: .utf8)
        var pe = Data(count: 512)
        pe.replaceSubrange(0..<2, with: [0x4d, 0x5a])
        pe[60] = 128
        pe.replaceSubrange(128..<136, with: [0x50, 0x45, 0, 0, 0x64, 0x86, 1, 0])
        pe.replaceSubrange(148..<154, with: [240, 0, 2, 0, 0x0b, 0x02])
        try pe.write(to: exe)
        try use(root, manifest, exe)
    }
}
