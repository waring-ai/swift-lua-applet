import Foundation
import LuaSandbox

/// The files an applet can reach: one folder, and nothing outside it.
///
/// An applet's script is written by agents, and the app that runs it is not sandboxed, so this is where the script's
/// reach is decided. A path is taken relative to `root`, may not climb out of it, and may not touch `.git`, where a
/// hook an agent had written would later run as the person. Symbolic links are resolved before the check, and the
/// file is then opened refusing any link on the way, so a link swapped in between the check and the open reaches
/// nothing either.
nonisolated struct AppletFiles: Sendable {
    static let maxReadBytes = 4 << 20
    static let maxWriteBytes = 1 << 20
    static let maxEntries = 2_000
    static let maxCells = 50_000

    /// The folder, with every symbolic link on the way to it resolved.
    let root: URL

    init(root: URL) {
        self.root = Self.realPath(root.path(percentEncoded: false)).map { URL(filePath: $0, directoryHint: .isDirectory) }
            ?? root.standardizedFileURL
    }

    // MARK: - Reading

    /// The file's text, or nil when there is no such file.
    func read(_ path: String) throws -> String? {
        guard let location = try locate(path, creatingFolders: false) else { return nil }
        let descriptor = open(location, O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard descriptor >= 0 else {
            if errno == ENOENT { return nil }
            throw failure("\(path) could not be opened: \(String(cString: strerror(errno)))")
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var status = stat()
        guard fstat(descriptor, &status) == 0, status.st_mode & S_IFMT == S_IFREG else {
            throw failure("\(path) is not a file")
        }
        guard status.st_size <= Self.maxReadBytes else {
            throw failure("\(path) is larger than \(Self.maxReadBytes >> 20) MB; have a script write a smaller summary for the applet")
        }
        let data = try handle.readToEnd() ?? Data()
        guard let text = String(data: data, encoding: .utf8) else {
            throw failure("\(path) is not UTF-8 text")
        }
        return text
    }

    /// When the file last changed, or nil when nothing is there or the path is one an applet may not reach.
    func modificationDate(_ path: String) -> Date? {
        guard let location = try? locate(path, creatingFolders: false) else { return nil }
        return (try? FileManager.default.attributesOfItem(atPath: location))?[.modificationDate] as? Date
    }

    /// The folder holding `file`, as a path from the root, `""` for the root itself; nil when `file` is outside it.
    func relativeFolder(of file: URL) -> String? {
        let folder = file.deletingLastPathComponent().path(percentEncoded: false)
        guard let real = Self.realPath(folder) else { return nil }
        let rootPath = root.path(percentEncoded: false).trimmingTrailingSlash
        if real == rootPath { return "" }
        guard real.hasPrefix(rootPath + "/") else { return nil }
        return String(real.dropFirst(rootPath.count + 1))
    }

    func exists(_ path: String) throws -> Bool {
        guard let location = try locate(path, creatingFolders: false) else { return false }
        return FileManager.default.fileExists(atPath: location)
    }

    /// What a folder holds, by name, without hidden entries. The path `""` or `"."` is the root.
    func list(_ path: String) throws -> [Entry] {
        guard let location = try locate(path, creatingFolders: false, allowsRoot: true) else { return [] }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: location, isDirectory: &isDirectory) else { return [] }
        guard isDirectory.boolValue else { throw failure("\(path) is not a folder") }
        let folder = URL(filePath: location, directoryHint: .isDirectory)
        let contents = try FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
            options: .skipsHiddenFiles
        )
        let base = Self.components(of: path).joined(separator: "/")
        return contents
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .prefix(Self.maxEntries)
            .map { url in
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
                let name = url.lastPathComponent
                return Entry(
                    name: name,
                    path: base.isEmpty ? name : base + "/" + name,
                    isDirectory: values?.isDirectory ?? false,
                    size: values?.fileSize ?? 0,
                    modified: values?.contentModificationDate?.timeIntervalSince1970 ?? 0
                )
            }
    }

    // MARK: - Writing

    /// Replaces the file's text, making the folders on the way to it.
    func write(_ text: String, to path: String) throws {
        let data = Data(text.utf8)
        guard data.count <= Self.maxWriteBytes else {
            throw failure("fs.write takes at most \(Self.maxWriteBytes >> 20) MB")
        }
        guard let location = try locate(path, creatingFolders: true) else {
            throw failure("\(path) cannot be written")
        }
        let descriptor = open(location, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW_ANY | O_CLOEXEC, 0o644)
        guard descriptor >= 0 else {
            throw failure("\(path) could not be written: \(String(cString: strerror(errno)))")
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try handle.write(contentsOf: data)
    }

    // MARK: - Nested types

    struct Entry: Sendable, Equatable {
        var name: String
        /// The entry's path from the root, as the other functions take it.
        var path: String
        var isDirectory: Bool
        var size: Int
        /// Seconds since 1970.
        var modified: Double
    }

    // MARK: - Private helpers

    /// The real path `path` names inside the root. Nil when nothing is there and it is not being made. Throws for a
    /// path that leaves the root or reaches `.git`, by its own text or through a link.
    private func locate(_ path: String, creatingFolders: Bool, allowsRoot: Bool = false) throws -> String? {
        guard !path.hasPrefix("/"), !path.hasPrefix("~") else {
            throw failure("paths are relative to the project's files: \(path)")
        }
        let parts = Self.components(of: path)
        guard !parts.contains("..") else { throw failure("a path cannot leave the project's files: \(path)") }
        guard !parts.isEmpty || allowsRoot else { throw failure("a file path is needed") }
        try refuseRepository(parts, path)

        let rootPath = root.path(percentEncoded: false).trimmingTrailingSlash
        // Resolve the deepest part of the path that exists, and keep the rest as written.
        var existing = parts
        var remaining: [String] = []
        var resolved: String?
        while true {
            let candidate = ([rootPath] + existing).joined(separator: "/")
            if let real = Self.realPath(candidate) {
                resolved = real
                break
            }
            guard let last = existing.popLast() else { break }
            remaining.insert(last, at: 0)
        }
        guard let resolved, resolved == rootPath || resolved.hasPrefix(rootPath + "/") else {
            throw failure("a path cannot leave the project's files: \(path)")
        }
        try refuseRepository(resolved.dropFirst(rootPath.count).split(separator: "/").map(String.init), path)
        guard !remaining.isEmpty else { return resolved }
        guard creatingFolders else { return nil }
        let folder = ([resolved] + remaining.dropLast()).joined(separator: "/")
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        return folder + "/" + remaining[remaining.count - 1]
    }

    private func refuseRepository(_ parts: [String], _ path: String) throws {
        // The volume may ignore case, so `.GIT` is the same folder.
        guard !parts.contains(where: { $0.lowercased() == ".git" }) else {
            throw failure("an applet cannot reach .git: \(path)")
        }
    }

    private func failure(_ message: String) -> LuaError {
        LuaError(kind: .host, message: message)
    }

    private static func components(of path: String) -> [String] {
        path.split(separator: "/", omittingEmptySubsequences: true).map(String.init).filter { $0 != "." }
    }

    private static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}

private extension String {
    nonisolated var trimmingTrailingSlash: String {
        count > 1 && hasSuffix("/") ? String(dropLast()) : self
    }
}
