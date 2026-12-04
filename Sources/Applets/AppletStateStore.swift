import CryptoKit
import Foundation
import LuaSandbox

/// Applet settings stay outside the watched project tree. Each key has its own atomically replaced file,
/// so two open windows can save independent keys without overwriting each other's changes.
nonisolated struct AppletStateStore: Sendable {
    private let directory: URL
    private let preview: Bool
    private var previewWrites: [String: LuaValue] = [:]

    init(
        script: URL,
        root: URL = URL.applicationSupportDirectory.appending(path: "SwiftLuaApplet/State"),
        preview: Bool = false
    ) {
        let path = script.standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false)
        directory = root.appending(path: Self.digest(path), directoryHint: .isDirectory)
        self.preview = preview
    }

    func read(_ key: String) throws -> LuaValue {
        if let value = previewWrites[key] { return value }
        let url = directory.appending(path: Self.digest(key))
        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            return try AppletData.decodeJSON(text)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return .nil
        }
    }

    mutating func write(_ value: LuaValue, for key: String) throws {
        let url = directory.appending(path: Self.digest(key))
        if value.isNil {
            if preview {
                previewWrites[key] = .nil
                return
            }
            do {
                try FileManager.default.removeItem(at: url)
            } catch let error as CocoaError where error.code == .fileNoSuchFile {
                // Clearing a missing key already has the desired result.
            }
            return
        }
        let text = try AppletData.encodeJSON(value, pretty: false)
        guard text.utf8.count <= AppletFiles.maxWriteBytes else {
            throw LuaError(kind: .host, message: "A State value can hold at most 1 MB.")
        }
        if preview {
            previewWrites[key] = value
            return
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
