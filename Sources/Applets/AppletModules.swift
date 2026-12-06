import Foundation
import LuaSandbox

/// Finds the Lua files a script's `require` names, inside the applet's files and nowhere else.
///
/// A module name is dot-separated, as in `require("lib.stats")`, and names `lib/stats.lua` or `lib/stats/init.lua`.
/// Those are looked for first beside the script, when the script is inside the files, then from the files' root.
/// Every file is read through `AppletFiles`, so a module can no more leave the folder, reach `.git` or follow a link
/// out than `fs.read` can.
nonisolated struct AppletModules: Sendable {
    static let maxModuleBytes = 256 << 10
    static let maxNameLength = 200

    /// A file `require` looked at, and when it last changed: nil when nothing was there. A change to any of them
    /// can change what the script loads.
    struct Lookup: Sendable, Equatable {
        var path: String
        var modified: Date?
    }

    private let files: AppletFiles
    /// The script's folder, as a path from the root; nil when the script is outside the files.
    private let scriptFolder: String?

    // MARK: - Init

    init(files: AppletFiles, scriptFolder: String?) {
        self.files = files
        self.scriptFolder = scriptFolder
    }

    // MARK: - Resolving

    /// The source of the module `name` and the path it was found at. `note` hears every file looked at, in order,
    /// whether or not the module is found.
    func resolve(_ name: String, note: (Lookup) -> Void) throws -> (source: String, path: String) {
        let candidates = try candidates(for: name)
        for path in candidates {
            // Taken before reading, so a change made while reading still shows as a change.
            let modified = files.modificationDate(path)
            note(Lookup(path: path, modified: modified))
            guard let source = try files.read(path) else { continue }
            guard source.utf8.count <= Self.maxModuleBytes else {
                throw failure("\(path) is larger than \(Self.maxModuleBytes >> 10) KB, the most a module may be")
            }
            return (source, path)
        }
        let looked = candidates.joined(separator: ", ")
        throw failure("module '\(name)' was not found in the project's files; looked for \(looked)")
    }

    /// The files `name` could be, in the order they are looked for.
    func candidates(for name: String) throws -> [String] {
        let parts = try Self.parts(of: name)
        let base = parts.joined(separator: "/")
        var folders = [""]
        if let scriptFolder, !scriptFolder.isEmpty { folders.insert(scriptFolder, at: 0) }
        return folders.flatMap { folder in
            let prefix = folder.isEmpty ? "" : folder + "/"
            return [prefix + base + ".lua", prefix + base + "/init.lua"]
        }
    }

    // MARK: - Private helpers

    /// The folders and file a module name walks through. Only letters, digits, `_` and `-` make a part, so a name
    /// can never climb out, start from the top, or reach a hidden file.
    private static func parts(of name: String) throws -> [String] {
        let usage = "such as require(\"lib.stats\") for lib/stats.lua"
        guard !name.isEmpty, name.count <= maxNameLength else {
            throw LuaError(kind: .host, message: "require needs a module name, \(usage)")
        }
        let parts = name.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        let isValid = parts.allSatisfy { part in
            !part.isEmpty && part.unicodeScalars.allSatisfy { allowed.contains($0) }
        }
        guard isValid else {
            throw LuaError(kind: .host, message: "'\(name)' is not a module name; use dot-separated names, \(usage)")
        }
        return parts
    }

    private static let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")

    private func failure(_ message: String) -> LuaError {
        LuaError(kind: .host, message: message)
    }
}
