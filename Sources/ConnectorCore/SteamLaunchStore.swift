import Darwin
import Foundation
import Security

public struct SteamAccount: Identifiable, Equatable {
    public let id: UInt64
    let folder: UInt32
    public var label: String { "SteamID \(id) · userdata/\(folder)" }
}

public struct SteamLaunchSnapshot {
    public let account: SteamAccount
    public let appID: UInt32
    public let file: URL
    public let before: String
    fileprivate let accounts: SteamFile
    fileprivate let config: SteamFile
    fileprivate let location: SteamKeyValues.Location
}

public struct SteamLaunchStore {
    private let root: URL
    private let inspectSteam: () throws -> SteamPresence
    private static let configName = "localconfig.vdf"

    public init(home: URL) {
        self.init(root: home.canonical.appendingPathComponent("Library/Application Support/Steam"),
                  inspectSteam: Self.detectSteamPresence)
    }

    init(root: URL, inspectSteam: @escaping () throws -> SteamPresence) {
        self.root = root.standardizedFileURL
        self.inspectSteam = inspectSteam
    }

    public func accounts() throws -> [SteamAccount] { try readAccounts().accounts }

    public func read(appID: UInt32, accountID: UInt64? = nil) throws -> SteamLaunchSnapshot {
        let login = try readAccounts()
        let chosen: SteamAccount?
        if let accountID { chosen = login.accounts.first(where: { $0.id == accountID }) }
        else { chosen = login.accounts.count == 1 ? login.accounts.first : nil }
        guard let account = chosen else { throw Problem("Choose the Steam account explicitly. The Connector will not guess from the last login or the game’s files.") }
        let folder = root.appendingPathComponent("userdata/\(account.folder)/config")
        return try withFolder(folder) { fd in
            try SteamFile.read(Self.configName, in: fd) { _, config in
                let parsed = try SteamKeyValues(config.data, root: "UserLocalConfigStore").launchOptions(appID: appID)
                return SteamLaunchSnapshot(account: account, appID: appID, file: folder.appendingPathComponent(Self.configName),
                                           before: parsed.before, accounts: login.file, config: config, location: parsed.location)
            }
        }
    }

    public func recheck(_ snapshot: SteamLaunchSnapshot) throws {
        let current = try read(appID: snapshot.appID, accountID: snapshot.account.id)
        guard current.file == snapshot.file, current.accounts.matches(snapshot.accounts),
              current.config.matches(snapshot.config) else { throw Self.stale }
    }

    /// The caller must explicitly confirm that Steam was quit and will stay closed.
    /// The process checks are not a lock honored by Steam.
    public func apply(_ snapshot: SteamLaunchSnapshot, merged: String) throws -> URL {
        guard !merged.utf8.elementsEqual(snapshot.before.utf8), !merged.utf8.contains(0) else {
            throw Problem("There is no launch option change to apply.")
        }
        try requireSteamClosed()
        try recheck(snapshot)
        let values = try SteamKeyValues(snapshot.config.data, root: "UserLocalConfigStore")
        let replacement = values.replacing(snapshot.location, with: merged)
        let folder = snapshot.file.deletingLastPathComponent()
        let basename = ".lightscale-launch-\(UUID().uuidString)"
        let backup = folder.appendingPathComponent(basename + ".backup.vdf")
        let temporary = basename + ".tmp"
        return try withFolder(folder) { fd in
            // This serializes Connector instances, not Steam.
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw Problem("Can't lock the Steam settings folder for this Connector edit.") }
            var madeBackup = false
            var madeTemporary = false
            var replaced = false
            defer {
                if madeTemporary && !replaced { _ = unlinkat(fd, temporary, 0) }
                if madeBackup && !replaced { _ = unlinkat(fd, backup.lastPathComponent, 0) }
            }
            try SteamFile.read(Self.configName, in: fd) { original, current in
                guard current.matches(snapshot.config) else { throw Self.stale }
                try write(current.data, to: backup.lastPathComponent, in: fd)
                madeBackup = true
                try write(replacement, to: temporary, in: fd, metadataFrom: original)
                madeTemporary = true
            }
            try recheck(snapshot)
            try requireSteamClosed()
            try withFolder(root.appendingPathComponent("config")) { loginFolder in
                var named = stat()
                guard fstatat(loginFolder, "loginusers.vdf", &named, AT_SYMLINK_NOFOLLOW) == 0,
                      SteamFile.sameVersion(named, snapshot.accounts.info) else { throw Self.stale }
            }
            var named = stat()
            guard sameFolder(folder, fd: fd), fstatat(fd, Self.configName, &named, AT_SYMLINK_NOFOLLOW) == 0,
                  SteamFile.sameVersion(named, snapshot.config.info) else { throw Self.stale }
            guard renameat(fd, temporary, fd, Self.configName) == 0 else {
                throw Problem("Can't atomically replace Steam’s LaunchOptions file: \(String(cString: strerror(errno))).")
            }
            replaced = true
            do {
                let readback = try read(appID: snapshot.appID, accountID: snapshot.account.id)
                guard readback.config.data == replacement, readback.before.utf8.elementsEqual(merged.utf8),
                      readback.accounts.matches(snapshot.accounts) else { throw Self.stale }
            } catch {
                throw Problem("The file was replaced, but readback could not confirm the change. Keep Steam closed and review the backup at \(backup.path). No automatic rollback was attempted.")
            }
            return backup
        }
    }

    private func readAccounts() throws -> (accounts: [SteamAccount], file: SteamFile) {
        try withFolder(root.appendingPathComponent("config")) { fd in
            try SteamFile.read("loginusers.vdf", in: fd) { _, file in
                let users = try SteamKeyValues(file.data, root: "users").root
                let ambiguous = Problem("Steam’s account list is missing, ambiguous, or contains an unsupported SteamID. Sign in to the intended account, then reload.")
                guard case let .object(fields, _) = users, !fields.isEmpty else { throw ambiguous }
                let base: UInt64 = 76_561_197_960_265_728
                var seen: Set<UInt64> = []
                let accounts = try fields.map { field in
                    guard let id = UInt64(field.key), String(id) == field.key, id > base,
                          let folder = UInt32(exactly: id - base), seen.insert(id).inserted,
                          case .object = field.value else { throw ambiguous }
                    return SteamAccount(id: id, folder: folder)
                }
                return (accounts.sorted { $0.id < $1.id }, file)
            }
        }
    }

    public struct StalePreview: LocalizedError {
        public var errorDescription: String? {
            "Steam’s account list or settings file changed after preview. Reload Steam launch options, review, and confirm again."
        }
    }

    private static let stale = StalePreview()

    private func sameFolder(_ url: URL, fd: Int32) -> Bool {
        var opened = stat()
        var named = stat()
        return url.canonical.path == url.path && fstat(fd, &opened) == 0 && lstat(url.path, &named) == 0
            && opened.st_dev == named.st_dev && opened.st_ino == named.st_ino
    }

    private func withFolder<T>(_ url: URL, _ body: (Int32) throws -> T) throws -> T {
        let unsafe = Problem("Can't safely read Steam’s standard settings folder at \(url.path). Missing and redirected folders are not supported.")
        let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw unsafe }
        defer { close(fd) }
        guard sameFolder(url, fd: fd) else { throw unsafe }
        return try body(fd)
    }

    private func write(_ data: Data, to name: String, in folder: Int32, metadataFrom original: Int32? = nil) throws {
        let fd = openat(folder, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Problem("Can't create the Steam launch-options backup or staging file.") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var completed = false
        defer {
            try? handle.close()
            if !completed { _ = unlinkat(folder, name, 0) }
        }
        try handle.write(contentsOf: data)
        if let original {
            guard fcopyfile(original, fd, nil, copyfile_flags_t(COPYFILE_METADATA)) == 0 else {
                throw Problem("Can't preserve Steam’s settings file metadata. The original was not changed.")
            }
        }
        try handle.synchronize()
        completed = true
    }

    public enum SteamPresence: Equatable {
        case closed, helperOnly, blocked(String), unknown

        public var allowsApply: Bool { self == .closed || self == .helperOnly }
    }

    private func requireSteamClosed() throws {
        let presence = try inspectSteam()
        if case .blocked(let process) = presence {
            throw Problem("Steam is not fully closed (\(process)). Quit the game and choose Steam → Quit Steam. Wait for Steam processes to exit, then try again. If they remain, use Copy Merged and make the change in Steam instead.")
        }
        guard presence.allowsApply else { throw Problem("Can't verify that Steam is closed. No change was made.") }
    }

    /// A point-in-time status for presenting the offline workflow, not a write authorization.
    public static func detectSteamPresence() throws -> SteamPresence {
        let unavailable = Problem("Can't verify that Steam is closed. No change was made.")
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-axww", "-o", "pid=", "-o", "comm="]
        process.environment = ["LC_ALL": "C"]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { throw unavailable }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 0,
              let listing = String(data: data, encoding: .utf8), !listing.isEmpty else { throw unavailable }
        let helper = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Steam/Steam.AppBundle/Steam/Contents/MacOS/ipcserver")
        return try classifySteamProcesses(in: listing, helperPath: helper.path, uid: getuid(), identify: liveIPCIdentity)
    }

    struct IPCIdentity {
        let path: String
        let parent: UInt32
        let uid: uid_t
        let realUID: uid_t
        let valveSigned: Bool
    }

    static func classifySteamProcesses(in listing: String, helperPath: String, uid: uid_t,
                                       identify: (pid_t) -> IPCIdentity?) throws -> SteamPresence {
        var helperFound = false
        for line in listing.split(separator: "\n") {
            let fields = line.trimmingCharacters(in: .whitespaces).split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard fields.count == 2, let pid = pid_t(fields[0]) else {
                throw Problem("Can't interpret the running process list. No change was made.")
            }
            let executable = String(fields[1])
            let path = executable.lowercased()
            let name = (path as NSString).lastPathComponent
            if path.contains("/steam.app/") || path.contains("/steam.appbundle/")
                || path.contains("/application support/steam/")
                || ["steam", "steam_osx", "steamosx", "steamservice", "steamwebhelper", "steam helper", "ipcserver", "gameoverlayui"].contains(name)
                || name.hasPrefix("steam helper (") {
                if executable.utf8.elementsEqual(helperPath.utf8), let identity = identify(pid),
                   identity.path.utf8.elementsEqual(helperPath.utf8), identity.parent == 1,
                   identity.uid == uid, identity.realUID == uid, identity.valveSigned {
                    helperFound = true
                    continue
                }
                return .blocked("\((executable as NSString).lastPathComponent), PID \(fields[0])")
            }
        }
        return helperFound ? .helperOnly : .closed
    }

    private static func liveIPCIdentity(_ pid: pid_t) -> IPCIdentity? {
        guard pid > 0, var token = auditToken(for: pid) else { return nil }
        let audit = withUnsafeBytes(of: token) { Data($0) }
        var pathBuffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath_audittoken(&token, &pathBuffer, UInt32(pathBuffer.count)) > 0,
              let path = String(validatingUTF8: pathBuffer) else { return nil }

        // Verify the running code selected by its audit token, never the file at its path.
        let flags = SecCSFlags()
        let valve = """
            identifier "com.valvesoftware.steam" and anchor apple generic and
            certificate 1[field.1.2.840.113635.100.6.2.6] exists and
            certificate leaf[field.1.2.840.113635.100.6.1.13] exists and
            certificate leaf[subject.OU] = "MXGJJ98X76"
            """
        var requirement: SecRequirement?
        var guest: SecCode?
        let attributes = [kSecGuestAttributeAudit as String: audit] as CFDictionary
        guard SecRequirementCreateWithString(valve as CFString, flags, &requirement) == errSecSuccess,
              let requirement,
              SecCodeCopyGuestWithAttributes(nil, attributes, flags, &guest) == errSecSuccess,
              let guest else { return nil }
        let valveSigned = SecCodeCheckValidity(guest, flags, requirement) == errSecSuccess

        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        // Recheck the kernel token to bind the PID-based parent and owner read to the verified process.
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_pid == UInt32(pid),
              let current = auditToken(for: pid), withUnsafeBytes(of: current, { Data($0) }) == audit else { return nil }
        return IPCIdentity(path: path, parent: info.pbi_ppid, uid: info.pbi_uid,
                           realUID: info.pbi_ruid, valveSigned: valveSigned)
    }

    private static func auditToken(for pid: pid_t) -> audit_token_t? {
        var port: mach_port_name_t = 0
        guard task_name_for_pid(mach_task_self_, pid, &port) == KERN_SUCCESS else { return nil }
        defer { mach_port_deallocate(mach_task_self_, port) }
        var token = audit_token_t()
        let size = mach_msg_type_number_t(MemoryLayout<audit_token_t>.size / MemoryLayout<integer_t>.size)
        var count = size
        let status = withUnsafeMutableBytes(of: &token) {
            task_info(port, task_flavor_t(TASK_AUDIT_TOKEN), $0.baseAddress!.assumingMemoryBound(to: integer_t.self), &count)
        }
        return status == KERN_SUCCESS && count == size ? token : nil
    }
}

fileprivate struct SteamFile {
    let data: Data
    let info: stat

    static func read<T>(_ name: String, in folder: Int32, _ body: (Int32, Self) throws -> T) throws -> T {
        let limit = 16 * 1024 * 1024
        let invalid = Problem("Can't read a stable, user-owned, regular Steam \(name). Missing, linked, or oversized files are not supported.")
        let fd = openat(folder, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw invalid }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var before = stat()
        var after = stat()
        var named = stat()
        guard fstat(fd, &before) == 0, before.st_mode & S_IFMT == S_IFREG, before.st_nlink == 1,
              before.st_uid == geteuid(), before.st_size > 0, before.st_size <= limit,
              let data = try handle.read(upToCount: limit + 1), data.count == before.st_size,
              fstat(fd, &after) == 0, fstatat(folder, name, &named, AT_SYMLINK_NOFOLLOW) == 0,
              sameVersion(before, after), sameVersion(before, named) else { throw invalid }
        return try body(fd, Self(data: data, info: before))
    }

    func matches(_ other: Self) -> Bool { Self.sameVersion(info, other.info) && data == other.data }

    static func sameVersion(_ a: stat, _ b: stat) -> Bool {
        func equal(_ a: timespec, _ b: timespec) -> Bool { a.tv_sec == b.tv_sec && a.tv_nsec == b.tv_nsec }
        return a.st_dev == b.st_dev && a.st_ino == b.st_ino && a.st_gen == b.st_gen && a.st_size == b.st_size
            && a.st_mode == b.st_mode && a.st_uid == b.st_uid && a.st_gid == b.st_gid && a.st_nlink == b.st_nlink
            && equal(a.st_mtimespec, b.st_mtimespec) && equal(a.st_ctimespec, b.st_ctimespec)
    }
}
