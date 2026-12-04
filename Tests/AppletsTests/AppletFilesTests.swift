import Foundation
import LuaSandbox
import Testing
@testable import Applets

struct AppletFilesTests {
    @Test func readsAndWritesInsideTheRoot() throws {
        let folder = try TemporaryFolder()
        let files = AppletFiles(root: folder.url)
        try folder.write("height,speed\n1,3.1\n", to: "results/runs.csv")

        #expect(try files.read("results/runs.csv") == "height,speed\n1,3.1\n")
        #expect(try files.read("./results/runs.csv") != nil)
        #expect(try files.read("results/missing.csv") == nil)
        #expect(try files.exists("results"))
        #expect(try !files.exists("nowhere"))

        try files.write("{}", to: "settings/deep/values.json")
        #expect(try folder.text(at: "settings/deep/values.json") == "{}")
    }

    @Test func listsAFolderInNameOrderWithoutHiddenEntries() throws {
        let folder = try TemporaryFolder()
        try folder.write("b", to: "b.txt")
        try folder.write("a", to: "a.txt")
        try folder.write("hidden", to: ".secret")
        try folder.write("x", to: "sub/x.txt")

        let entries = try AppletFiles(root: folder.url).list("")
        #expect(entries.map(\.name) == ["a.txt", "b.txt", "sub"])
        #expect(entries.map(\.isDirectory) == [false, false, true])
        #expect(try AppletFiles(root: folder.url).list("sub").map(\.path) == ["sub/x.txt"])
    }

    @Test(arguments: ["/etc/hosts", "~/.ssh/id_rsa", "../outside.txt", "a/../../outside.txt", ""])
    func refusesPathsThatLeaveTheRoot(_ path: String) throws {
        let folder = try TemporaryFolder()
        let files = AppletFiles(root: folder.url)
        #expect(throws: LuaError.self) { try files.read(path) }
        #expect(throws: LuaError.self) { try files.write("x", to: path) }
    }

    @Test(arguments: [".git/config", ".GIT/hooks/pre-commit", "sub/.git/config"])
    func refusesTheRepository(_ path: String) throws {
        let folder = try TemporaryFolder()
        try folder.write("[core]", to: ".git/config")
        let files = AppletFiles(root: folder.url)
        #expect(throws: LuaError.self) { try files.read(path) }
        #expect(throws: LuaError.self) { try files.write("x", to: path) }
    }

    @Test func refusesLinksOutOfTheRoot() throws {
        let outside = try TemporaryFolder()
        try outside.write("secret", to: "key.txt")
        let folder = try TemporaryFolder()
        try FileManager.default.createSymbolicLink(
            at: folder.url.appending(path: "escape"),
            withDestinationURL: outside.url
        )
        try FileManager.default.createSymbolicLink(
            at: folder.url.appending(path: "key.txt"),
            withDestinationURL: outside.url.appending(path: "key.txt")
        )
        let files = AppletFiles(root: folder.url)

        #expect(throws: LuaError.self) { try files.read("escape/key.txt") }
        #expect(throws: LuaError.self) { try files.read("key.txt") }
        #expect(throws: LuaError.self) { try files.write("x", to: "escape/new.txt") }
        #expect(throws: LuaError.self) { try files.list("escape") }
        #expect(!FileManager.default.fileExists(atPath: outside.url.appending(path: "new.txt").path(percentEncoded: false)))
    }

    @Test func refusesALinkIntoTheRepository() throws {
        let folder = try TemporaryFolder()
        try folder.write("[core]", to: ".git/config")
        try FileManager.default.createSymbolicLink(
            at: folder.url.appending(path: "history"),
            withDestinationURL: folder.url.appending(path: ".git", directoryHint: .isDirectory)
        )
        let files = AppletFiles(root: folder.url)
        #expect(throws: LuaError.self) { try files.read("history/config") }
        #expect(throws: LuaError.self) { try files.write("x", to: "history/hooks/pre-commit") }
    }

    @Test func followsLinksThatStayInside() throws {
        let folder = try TemporaryFolder()
        try folder.write("3.1", to: "results/speed.txt")
        try FileManager.default.createSymbolicLink(
            at: folder.url.appending(path: "latest"),
            withDestinationURL: folder.url.appending(path: "results", directoryHint: .isDirectory)
        )
        #expect(try AppletFiles(root: folder.url).read("latest/speed.txt") == "3.1")
    }
}
