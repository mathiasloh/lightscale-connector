import CryptoKit
import Darwin
import Foundation

public struct ConfigStore {
    private static let attribute = "local.lightscale.connector.sha256"
    private static let filenamePrefix = "lightscale-connector-"
    public let folder: URL

    public init(folder: URL) { self.folder = folder.standardizedFileURL }

    public func path(_ id: UInt32) -> URL {
        folder.appendingPathComponent("\(Self.filenamePrefix)\(id).conf")
    }

    public func installedIDs() throws -> [UInt32] {
        guard try checkFolder() else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: folder.path).compactMap { name in
            guard name.hasPrefix(Self.filenamePrefix), name.hasSuffix(".conf"),
                  let id = UInt32(name.dropFirst(Self.filenamePrefix.count).dropLast(5)),
                  name == path(id).lastPathComponent, (try? owned(id)) != nil else { return nil }
            return id
        }.sorted()
    }

    public func isInstalled(_ setup: Setup) throws -> Bool {
        guard try checkFolder() else { return false }
        let destination = path(setup.game.id)
        let existing = try item(destination)
        if existing != nil {
            guard let saved = try? owned(setup.game.id), saved.data == Data(setup.descriptor.utf8) else {
                throw Problem("Won't overwrite \(destination.path). If it is an unchanged Connector setup, undo it first. Otherwise review it manually.")
            }
        }
        try checkDuplicate(setup.toggle, except: destination.lastPathComponent)
        return existing != nil
    }

    public func install(_ setup: Setup) throws {
        guard try !isInstalled(setup) else { return }
        if try !checkFolder() {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        guard try checkFolder() else { throw Problem("NotProton's plugin folder is missing.") }

        let data = Data(setup.descriptor.utf8)
        let temporary = folder.appendingPathComponent(".lightscale-connector-\(UUID().uuidString).tmp")
        try data.write(to: temporary, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let digest = Array(SHA256.hash(data: data))
        let marked = digest.withUnsafeBytes {
            setxattr(temporary.path, Self.attribute, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW)
        }
        guard marked == 0 else { throw ioError("Can't mark the config as owned", temporary) }
        let destination = path(setup.game.id)
        guard renamex_np(temporary.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            throw ioError("Can't publish the config without overwriting", destination)
        }
    }

    public func remove(_ id: UInt32) throws {
        guard try checkFolder() else { throw Problem("No connector config found.") }
        let destination = path(id)
        let saved = try owned(id)
        guard let current = try item(destination), current.st_dev == saved.info.st_dev,
              current.st_ino == saved.info.st_ino else {
            throw Problem("The config changed while checking it. Nothing was removed.")
        }
        guard unlink(destination.path) == 0 else { throw ioError("Can't remove the config", destination) }
    }

    func checkFolder() throws -> Bool {
        guard folder.deletingLastPathComponent().canonical.path == folder.deletingLastPathComponent().path else {
            throw Problem("Won't write through a redirected NotProton support folder: \(folder.path)")
        }
        guard let info = try item(folder) else { return false }
        guard info.st_mode & S_IFMT == S_IFDIR else {
            throw Problem("NotProton's plugin path is not a real directory: \(folder.path)")
        }
        return true
    }

    private func checkDuplicate(_ toggle: String, except destinationName: String) throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        // Both names are relative to the same folder; full paths may differ by a /private prefix.
        for name in names where name != destinationName && name.hasSuffix(".conf") && !name.hasPrefix(".") {
            let file = folder.appendingPathComponent(name)
            guard let info = try item(file) else { continue }
            let type = info.st_mode & S_IFMT
            if type != S_IFREG && type != S_IFLNK { continue }
            let source = file.canonical
            guard regularFile(source) else { continue }
            let data = try prefix(source, count: 1_048_577)
            guard data.count <= 1_048_576 else {
                throw Problem("Can't check for conflicting plugin IDs in this large file: \(file.path)")
            }
            for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
                let header = line.trimmingCharacters(in: .whitespaces)
                if header.first == "[", let end = header.lastIndex(of: "]"),
                   header[header.index(after: header.startIndex)..<end].trimmingCharacters(in: .whitespaces) == toggle {
                    throw Problem("Plugin ID \(toggle) is already declared in \(file.path). Resolve the conflict before continuing.")
                }
            }
        }
    }

    private func owned(_ id: UInt32) throws -> (data: Data, info: stat) {
        let url = path(id)
        let conflict = Problem("Won't remove \(url.path): it is missing, was changed, or was not created by this Connector.")
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw conflict }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size > 0, info.st_size < 4096, info.st_nlink == 1,
              let data = try file.read(upToCount: 4096),
              data.starts(with: (Setup.ownerHeader + "[\(Setup.toggle(id))]\n").utf8) else { throw conflict }
        var digest = [UInt8](repeating: 0, count: 32)
        let count = digest.withUnsafeMutableBytes {
            fgetxattr(fd, Self.attribute, $0.baseAddress, $0.count, 0, 0)
        }
        guard count == digest.count, SHA256.hash(data: data).elementsEqual(digest) else { throw conflict }
        return (data, info)
    }

    private func item(_ url: URL) throws -> stat? {
        var info = stat()
        if lstat(url.path, &info) == 0 { return info }
        if errno == ENOENT { return nil }
        throw ioError("Can't inspect", url)
    }

    private func ioError(_ message: String, _ url: URL) -> Problem {
        let reason = String(cString: strerror(errno))
        return Problem("\(message) \(url.path): \(reason)")
    }
}
