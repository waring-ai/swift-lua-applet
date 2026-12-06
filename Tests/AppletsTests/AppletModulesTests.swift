import Foundation
import LuaSandbox
import Testing
@testable import Applets

struct AppletModulesTests {
    @Test func looksBesideTheScriptBeforeTheRoot() throws {
        let folder = try TemporaryFolder()
        let modules = AppletModules(files: AppletFiles(root: folder.url), scriptFolder: "Applets")
        #expect(try modules.candidates(for: "lib.stats") == [
            "Applets/lib/stats.lua", "Applets/lib/stats/init.lua", "lib/stats.lua", "lib/stats/init.lua",
        ])
        let atRoot = AppletModules(files: AppletFiles(root: folder.url), scriptFolder: "")
        #expect(try atRoot.candidates(for: "util") == ["util.lua", "util/init.lua"])
    }

    @Test func resolvesTheFirstFileThatExistsAndNotesEachLook() throws {
        let folder = try TemporaryFolder()
        try folder.write("return 'root'", to: "lib/stats.lua")
        let modules = AppletModules(files: AppletFiles(root: folder.url), scriptFolder: "Applets")
        var looked: [AppletModules.Lookup] = []

        let module = try modules.resolve("lib.stats") { looked.append($0) }

        #expect(module.source == "return 'root'")
        #expect(module.path == "lib/stats.lua")
        #expect(looked.map(\.path) == ["Applets/lib/stats.lua", "Applets/lib/stats/init.lua", "lib/stats.lua"])
        #expect(looked.map { $0.modified == nil } == [true, true, false])
    }

    @Test(arguments: ["", "..", "lib..stats", ".hidden", "lib/stats", "/etc/hosts", "~", "lib.stats.", "a b"])
    func refusesNamesThatAreNotModuleNames(_ name: String) throws {
        let folder = try TemporaryFolder()
        let modules = AppletModules(files: AppletFiles(root: folder.url), scriptFolder: nil)
        #expect(throws: LuaError.self) { try modules.candidates(for: name) }
    }

    @Test func refusesAModuleLinkedFromOutsideTheFiles() throws {
        let outside = try TemporaryFolder()
        try outside.write("return 'secret'", to: "secret.lua")
        let folder = try TemporaryFolder()
        try FileManager.default.createSymbolicLink(
            at: folder.url.appending(path: "lib"),
            withDestinationURL: outside.url
        )
        let modules = AppletModules(files: AppletFiles(root: folder.url), scriptFolder: nil)
        #expect(throws: LuaError.self) { try modules.resolve("lib.secret") { _ in } }
    }

    @Test func refusesAModuleLargerThanTheLimit() throws {
        let folder = try TemporaryFolder()
        try folder.write(String(repeating: "-", count: AppletModules.maxModuleBytes + 1), to: "big.lua")
        let modules = AppletModules(files: AppletFiles(root: folder.url), scriptFolder: nil)
        #expect(throws: LuaError.self) { try modules.resolve("big") { _ in } }
    }
}
