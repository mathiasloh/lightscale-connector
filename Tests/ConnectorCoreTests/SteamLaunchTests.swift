import Foundation
import XCTest
@testable import ConnectorCore

final class SteamLaunchTests: XCTestCase {
    private let home = URL(fileURLWithPath: "/Users/player")
    private let newHook = URL(fileURLWithPath: "/chosen/Lightscale/lsfghook.dll")
    private let switchAssignment = "NOTPROTON_LIGHTSCALE_RDR=enabled"

    private func merge(_ before: String, knownHooks: [URL] = []) throws -> String {
        try LaunchMerge.merge(before, launch: ExistingLaunch(dll: newHook, switchAssignment: switchAssignment),
                              knownHooks: knownHooks, home: home)
    }

    func testMigratesRDRSwitchAndHookWithoutChangingExistingTuningOrOtherOptions() throws {
        let oldHook = URL(fileURLWithPath: "/old Lightscale/lsfghook.dll")
        let before = "  NOTPROTON_LIGHTSCALE_RDR_V025=1\tWINEDLLPATH='/vendor/Wine:/old Lightscale:/other DLLs' CX_GRAPHICS_BACKEND=d3dmetal LSFG_HUD=1 NOTPROTON_DISABLE_HIDRAW=1 WINEMSYNC=1 D3DM_ENABLE_METALFX=1 LSFG_FPS_CAP=60 LSFG_FG=1 LSFG_MULTIPLIER=2  %command% -windowed \t"
        let after = "  NOTPROTON_LIGHTSCALE_RDR=enabled\tWINEDLLPATH='/vendor/Wine:/chosen/Lightscale:/other DLLs' CX_GRAPHICS_BACKEND=d3dmetal LSFG_HUD=1 NOTPROTON_DISABLE_HIDRAW=1 WINEMSYNC=1 D3DM_ENABLE_METALFX=1 LSFG_FPS_CAP=60 LSFG_FG=1 LSFG_MULTIPLIER=2  %command% -windowed \t"
        XCTAssertEqual(try merge(before, knownHooks: [oldHook]), after)
        XCTAssertEqual(try merge(after, knownHooks: [oldHook]), after)
    }

    func testPreservesTransparentWrappersAndAddsCommandToArgumentsOnly() throws {
        let before = #"OTHER="a b"  /usr/bin/arch -arm64 env -- WINEDLLPATH="/vendor path" %command% -label "a;b""#
        let after = #"NOTPROTON_LIGHTSCALE_RDR=enabled OTHER="a b"  /usr/bin/arch -arm64 env -- WINEDLLPATH='/vendor path:/chosen/Lightscale' %command% -label "a;b""#
        XCTAssertEqual(try merge(before), after)
        XCTAssertEqual(try merge("\t-windowed  -width 1280  "),
                       "WINEDLLPATH='/chosen/Lightscale' \(switchAssignment) %command%\t-windowed  -width 1280  ")
        XCTAssertEqual(try merge(""), "WINEDLLPATH='/chosen/Lightscale' \(switchAssignment) %command%")
    }

    func testRecognizesDuplicateOldHookSlotsButDoesNotGuessBetweenAmbiguousShellValues() throws {
        let before = "NOTPROTON_LIGHTSCALE_A=1 NOTPROTON_LIGHTSCALE_B=1 WINEDLLPATH='/old:/vendor:/old:/chosen/Lightscale' %command%"
        let old = URL(fileURLWithPath: "/old/lsfghook.dll")
        XCTAssertEqual(try merge(before, knownHooks: [old]),
                       "\(switchAssignment)  WINEDLLPATH='/chosen/Lightscale:/vendor' %command%")
        for unsupported in ["env -i %command%", "PATH=/custom env %command%", "some-wrapper %command%",
                            "sh -c '%command%'", "%command% %command%",
                            "%command% && echo done", "script arg", "WINEDLLPATH=\"$HOME/hook\" %command%",
                            "WINEDLLPATH='/vendor:' %command%", "LSFG_HUD=0 LSFG_HUD=1 %command%",
                            "WINEDLLPATH=/one WINEDLLPATH=/two %command%", "FOO='unclosed %command%"] {
            XCTAssertThrowsError(try merge(unsupported), unsupported)
        }
    }

    func testExplicitOverrideConvergesThatVariableWithoutResettingOtherTuning() throws {
        var options = LaunchOptions()
        try options.set(.hud, to: "0")
        let before = "LSFG_HUD=1  LSFG_FG=1 LSFG_MULTIPLIER=4 LSFG_HUD=1 %command%"
        let merged = try LaunchMerge.merge(before, dll: newHook, switchAssignment: switchAssignment,
                                           options: options, knownHooks: [], home: home)
        XCTAssertEqual(merged, "WINEDLLPATH='/chosen/Lightscale' \(switchAssignment) LSFG_HUD=0  LSFG_FG=1 LSFG_MULTIPLIER=4  %command%")
    }

    func testFrameCapOverrideReplacesExistingValuesAndInheritPreservesOne() throws {
        let before = "LSFG_FPS_CAP=60 LSFG_HUD=1 LSFG_FPS_CAP=90 %command%"
        var options = LaunchOptions()
        try options.set(.frameCap, to: "auto")
        XCTAssertEqual(try LaunchMerge.merge(before, dll: newHook, switchAssignment: switchAssignment,
                                             options: options, knownHooks: [], home: home),
                       "WINEDLLPATH='/chosen/Lightscale' \(switchAssignment) LSFG_FPS_CAP=auto LSFG_HUD=1  %command%")
        try options.set(.frameCap, to: nil)
        XCTAssertEqual(try LaunchMerge.merge("LSFG_FPS_CAP=60 %command%", dll: newHook,
                                             switchAssignment: switchAssignment, options: options, knownHooks: [], home: home),
                       "WINEDLLPATH='/chosen/Lightscale' \(switchAssignment) LSFG_FPS_CAP=60 %command%")
    }

    func testUniqueAccountDefaultsAndMultipleAccountsRequireAnExplicitSelection() throws {
        try withStore { root, store, _ in
            XCTAssertEqual(try store.read(appID: 2668510).account.id, accountOne)
            try writeUsers([accountOne, accountTwo], to: root)
            try writeAppConfig(at: config(root, folder: 35), value: "-other-account")
            XCTAssertEqual(try store.accounts().map(\.id), [accountOne, accountTwo])
            XCTAssertThrowsError(try store.read(appID: 2668510))
            XCTAssertEqual(try store.read(appID: 2668510, accountID: accountTwo).before, "-other-account")
            XCTAssertThrowsError(try store.read(appID: 2668510, accountID: accountTwo + 1))
            try writeUsers([accountOne, accountOne], to: root)
            XCTAssertThrowsError(try store.accounts())
        }
    }

    func testVerifiedHelperAllowsApplyWithOriginalBackupAndOnlyTargetStringChanged() throws {
        try withStore(inspect: { try self.classify(self.helperLine) }) { _, store, file in
            let original = try Data(contentsOf: file)
            let snapshot = try store.read(appID: 2668510)
            XCTAssertEqual(snapshot.before, #"%command% -label "RDR""#)
            let merged = try merge(snapshot.before)
            let backup = try store.apply(snapshot, merged: merged)
            XCTAssertEqual(try Data(contentsOf: backup), original)
            let escaped = merged.replacingOccurrences(of: "\"", with: #"\""#)
            let expected = String(decoding: original, as: UTF8.self)
                .replacingOccurrences(of: #"%command% -label \"RDR\""#, with: escaped)
            XCTAssertEqual(try Data(contentsOf: file), Data(expected.utf8))
            XCTAssertEqual(try store.read(appID: 2668510).before, merged)
        }
    }

    func testMissingLaunchOptionsCanBeInsertedButDuplicateTargetCannotBeGuessed() throws {
        try withStore { _, store, file in
            try writeAppConfig(at: file, value: nil)
            let snapshot = try store.read(appID: 2668510)
            XCTAssertEqual(snapshot.before, "")
            _ = try store.apply(snapshot, merged: "-new")
            XCTAssertEqual(try store.read(appID: 2668510).before, "-new")
            XCTAssertEqual(try store.read(appID: 11).before, "unchanged")
            let text = try String(contentsOf: file, encoding: .utf8)
            try text.replacingOccurrences(of: "\"LaunchOptions\"\t\t\"-new\"",
                                          with: #""LaunchOptions" "x" "launchoptions" "-new""#)
                .write(to: file, atomically: false, encoding: .utf8)
            XCTAssertThrowsError(try store.read(appID: 2668510))
        }
    }

    func testMissingAppRecordCanBeInsertedWithoutChangingAnExistingApp() throws {
        try withStore { _, store, _ in
            let snapshot = try store.read(appID: 999)
            XCTAssertEqual(snapshot.before, "")
            _ = try store.apply(snapshot, merged: "-new-app")
            XCTAssertEqual(try store.read(appID: 999).before, "-new-app")
            XCTAssertEqual(try store.read(appID: 2668510).before, #"%command% -label "RDR""#)
        }
    }

    func testRefusesAChangedAccountListEvenWhenTheSelectedAccountIsStillPresent() throws {
        try withStore { root, store, file in
            let snapshot = try store.read(appID: 2668510)
            let original = try Data(contentsOf: file)
            try writeUsers([accountOne, accountTwo], to: root)
            XCTAssertThrowsError(try store.apply(snapshot, merged: "new"))
            XCTAssertEqual(try Data(contentsOf: file), original)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path), ["localconfig.vdf"])
        }
    }

    func testVerifiedHelperDoesNotAllowApplyFromAStaleConfig() throws {
        try withStore(inspect: { try self.classify(self.helperLine) }) { _, store, file in
            let snapshot = try store.read(appID: 2668510)
            let original = try String(contentsOf: file, encoding: .utf8)
            let changed = original.replacingOccurrences(of: "unchanged", with: "changed elsewhere")
            try changed.write(to: file, atomically: false, encoding: .utf8)
            XCTAssertThrowsError(try store.apply(snapshot, merged: "new")) { error in
                XCTAssertTrue(error is SteamLaunchStore.StalePreview)
            }
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), changed)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path), ["localconfig.vdf"])
        }
    }

    func testClientAppearingAfterHelperOnlyCheckBlocksReplaceAndCleansUp() throws {
        var checks = 0
        try withStore(inspect: {
            checks += 1
            return try self.classify(self.helperLine + (checks > 1 ? self.clientLine : ""))
        }) { _, store, file in
            let snapshot = try store.read(appID: 2668510)
            let original = try Data(contentsOf: file)
            XCTAssertThrowsError(try store.apply(snapshot, merged: "new")) { error in
                XCTAssertTrue(error.localizedDescription.contains("steam_osx, PID 42"))
            }
            XCTAssertEqual(checks, 2)
            XCTAssertEqual(try Data(contentsOf: file), original)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path), ["localconfig.vdf"])
        }
    }

    func testRefusesLinkedConfig() throws {
        try withStore { _, store, file in
            let other = file.deletingLastPathComponent().appendingPathComponent("other.vdf")
            try FileManager.default.moveItem(at: file, to: other)
            try FileManager.default.createSymbolicLink(at: file, withDestinationURL: other)
            XCTAssertThrowsError(try store.read(appID: 2668510))
        }
    }

    func testVerifiedHelperOnlyAndNoSteamProcessesAreDistinct() throws {
        XCTAssertEqual(try classify(helperLine), .helperOnly)
        XCTAssertEqual(try classify(" 301 Core Audio Driver (SteamStreamingMicrophone.driver)\n"), .closed)
        XCTAssertThrowsError(try classify(helperLine + "unexpected output\n"))
    }

    func testClientBlocksEvenWhenTheVerifiedHelperIsAlsoPresent() throws {
        for listing in [helperLine + clientLine, clientLine + helperLine] {
            XCTAssertEqual(try classify(listing), .blocked("steam_osx, PID 42"))
        }
    }

    func testOtherSteamProcessesRemainBlockers() throws {
        for process in ["gameoverlayui", "steamwebhelper",
                        "/Applications/Steam.app/Contents/Frameworks/Steam Helper.app/Contents/MacOS/Steam Helper"] {
            XCTAssertEqual(try classify(helperLine + " 301 \(process)\n"),
                           .blocked("\((process as NSString).lastPathComponent), PID 301"))
        }
        XCTAssertEqual(try classify(" 5144 /tmp/ipcserver\n"), .blocked("ipcserver, PID 5144"))
        XCTAssertEqual(try classify(" 5144 ipcserver\n"), .blocked("ipcserver, PID 5144"))
    }

    func testExactListedPathDoesNotExcuseUnverifiedLiveIdentity() throws {
        let cases: [(String, SteamLaunchStore.IPCIdentity?)] = [
            ("different live path", helperIdentity(path: "/tmp/ipcserver")),
            ("different effective owner", helperIdentity(uid: 502)),
            ("different real owner", helperIdentity(realUID: 502)),
            ("different parent", helperIdentity(parent: 42)),
            ("different or invalid signature", helperIdentity(valveSigned: false)),
            ("identity unavailable", nil),
        ]
        for (reason, identity) in cases {
            XCTAssertEqual(try classify(helperLine, identify: { _ in identity }), .blocked("ipcserver, PID 5144"), reason)
        }
    }

    private let helperPath = "/Users/player/Library/Application Support/Steam/Steam.AppBundle/Steam/Contents/MacOS/ipcserver"
    private var helperLine: String { " 5144 \(helperPath)\n" }
    private let clientLine = " 42 /Applications/Steam.app/Contents/MacOS/steam_osx\n"

    private func helperIdentity(path: String? = nil, parent: UInt32 = 1, uid: UInt32 = 501,
                                realUID: UInt32 = 501, valveSigned: Bool = true) -> SteamLaunchStore.IPCIdentity {
        .init(path: path ?? helperPath, parent: parent, uid: uid, realUID: realUID, valveSigned: valveSigned)
    }

    private func classify(_ listing: String, identify: ((Int32) -> SteamLaunchStore.IPCIdentity?)? = nil) throws -> SteamLaunchStore.SteamPresence {
        try SteamLaunchStore.classifySteamProcesses(in: listing, helperPath: helperPath, uid: 501,
                                                     identify: identify ?? { $0 == 5144 ? self.helperIdentity() : nil })
    }

    private let accountOne: UInt64 = 76_561_197_960_265_762
    private let accountTwo: UInt64 = 76_561_197_960_265_763

    private func withStore(inspect: @escaping () throws -> SteamLaunchStore.SteamPresence = { .closed },
                           _ body: (URL, SteamLaunchStore, URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("SteamLaunchTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try writeUsers([accountOne], to: root)
        let file = config(root, folder: 34)
        try writeAppConfig(at: file, value: #"%command% -label \"RDR\""#)
        try body(root, SteamLaunchStore(root: root, inspectSteam: inspect), file)
    }

    private func writeUsers(_ accounts: [UInt64], to root: URL) throws {
        let file = root.appendingPathComponent("config/loginusers.vdf")
        let entries = accounts.map { "\"\($0)\" { \"MostRecent\" \"1\" }" }.joined(separator: "\n")
        try write("\"users\" {\n\(entries)\n}", to: file)
    }

    private func config(_ root: URL, folder: UInt32) -> URL {
        root.appendingPathComponent("userdata/\(folder)/config/localconfig.vdf")
    }

    private func writeAppConfig(at file: URL, value: String?) throws {
        let option = value.map { "\"LaunchOptions\"\t\t\"\($0)\"" } ?? ""
        try write("""
        "UserLocalConfigStore"
        {
          // Keep this comment and the other app unchanged.
          "Software" { "Valve" { "Steam" { "apps" {
            "11" { "LaunchOptions" "unchanged" }
            "2668510" {
              \(option)
              "OtherKey" "留"
            }
          } } } }
        }
        """.replacingOccurrences(of: "\n", with: "\r\n"), to: file)
    }

    private func write(_ text: String, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }
}
