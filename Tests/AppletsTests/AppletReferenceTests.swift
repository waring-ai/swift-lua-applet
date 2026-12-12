import Foundation
import Testing
@testable import Applets

struct AppletReferenceTests {
    @Test func theChaptersAreTheWholeManualInOrder() {
        let chapters = AppletReference.chapters
        #expect(chapters.first?.title == "")
        #expect(chapters.first?.text.hasPrefix("# Lua applets") == true)
        #expect(chapters.dropFirst().allSatisfy { $0.text.hasPrefix("## " + $0.title + "\n") })
        #expect(AppletReference.text(replacing: [:]) == chapters.map(\.text).joined(separator: "\n\n"))
        #expect(chapters.map(\.text).joined().count >= AppletReference.text.count - chapters.count * 4)
    }

    @Test func everyNamedChapterIsInTheManual() {
        let titles = Set(AppletReference.chapters.map(\.title))
        let named = [
            AppletReference.ChapterTitle.shape, AppletReference.ChapterTitle.runs, AppletReference.ChapterTitle.files,
            AppletReference.ChapterTitle.modules, AppletReference.ChapterTitle.sandbox,
        ]
        #expect(named.allSatisfy(titles.contains))
    }

    @Test func aHostCanReplaceDropAndAddChapters() {
        let manual = AppletReference.text(
            replacing: [
                AppletReference.ChapterTitle.shape: "## Shape of a script\n\nUse db.query.",
                AppletReference.ChapterTitle.files: nil,
            ],
            appending: ["## Database\n\nOne SQLite file."]
        )
        #expect(manual.contains("## Shape of a script\n\nUse db.query."))
        #expect(!manual.contains("## Files"))
        #expect(manual.hasSuffix("## Database\n\nOne SQLite file."))
        #expect(manual.range(of: "## Shape of a script")!.lowerBound < manual.range(of: "## Elements")!.lowerBound)
    }

    /// A host that gives scripts no files rewrites the chapters about them; nothing else may lean on `fs`, `State`
    /// or `require`, or its manual would teach functions its scripts do not have.
    @Test func onlyTheHostsChaptersMentionFilesStateOrModules() {
        let hostChapters: Set<String> = [
            AppletReference.ChapterTitle.shape, AppletReference.ChapterTitle.files,
            AppletReference.ChapterTitle.modules, AppletReference.ChapterTitle.runs,
            AppletReference.ChapterTitle.sandbox,
        ]
        // Whole words only: Metal's `setMeshSamplerState.` is no `State`.
        let hostGlobals = #/(^|[^A-Za-z_])(fs\.|State\.|require\()/#
        let leaning = AppletReference.chapters.filter { chapter in
            !hostChapters.contains(chapter.title) && chapter.text.contains(hostGlobals)
        }
        #expect(leaning.map(\.title) == [])
    }
}
