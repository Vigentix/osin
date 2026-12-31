import Foundation
import Testing
@testable import OsinCore

private func item(_ name: String, in folder: TidyFolder = .downloads) -> TidyItem {
    TidyItem(
        url: URL(fileURLWithPath: "/h/\(folder.rawValue)/\(name)"), bytes: 1, modified: Date(), date: Date(),
        identity: FileIdentity(device: 1, inode: UInt64(name.utf8.reduce(0) { Int($0) * 31 % 99991 + Int($1) }))
    )
}

struct TidySelectionTests {
    private func names(_ selection: TidySelection, _ action: TidyAction) -> [String] {
        selection.requests.filter { $0.action == action }.map(\.item.url.lastPathComponent).sorted()
    }

    @Test func installersAndUnknownFilesStartUnticked() {
        var selection = TidySelection()
        selection.update([item("a.png"), item("b.dmg"), item("c.drawio")])
        #expect(names(selection, .sort) == ["a.png"])
        #expect(names(selection, .trash).isEmpty)
        #expect(selection.action(for: .installers) == .trash)
    }

    @Test func choosingTheTrashUnticksTheKind() {
        var selection = TidySelection()
        selection.update([item("a.png"), item("b.png")])
        selection.setAction(.trash, for: .images)
        #expect(selection.requests.isEmpty)
        selection.toggle(item("a.png"))
        #expect(names(selection, .trash) == ["a.png"])
    }

    @Test func switchingFolderStartsAfresh() {
        var selection = TidySelection()
        selection.update([item("a.png"), item("b.dmg")])
        selection.setAction(.trash, for: .images)
        selection.set(.images, ticked: true)
        selection.set(.installers, ticked: true)
        selection.show(.desktop)
        #expect(selection.items.isEmpty)
        selection.update([item("family.png", in: .desktop), item("work.dmg", in: .desktop)])
        #expect(names(selection, .trash).isEmpty)
        #expect(names(selection, .sort) == ["family.png"])
    }

    @Test func newlyListedFilesNeverJoinTheTrash() {
        var selection = TidySelection()
        selection.update([item("old.dmg")])
        selection.set(.installers, ticked: true)
        selection.update([item("old.dmg"), item("recent.dmg")])
        #expect(names(selection, .trash) == ["old.dmg"])
        // Not even for a kind that starts ticked and was ticked again after choosing the Trash.
        selection.update([item("old.png")])
        selection.setAction(.trash, for: .images)
        selection.set(.images, ticked: true)
        selection.update([item("old.png"), item("recent.png")])
        #expect(names(selection, .trash) == ["old.png"])
    }

    @Test func aNewFileUnderATrashedNameIsNotTicked() {
        var selection = TidySelection()
        selection.update([item("setup.dmg")])
        selection.set(.installers, ticked: true)
        selection.update([])
        selection.update([item("setup.dmg")])
        #expect(selection.requests.isEmpty)
    }

    @Test func newlyListedFilesJoinOnlyKindsTickedByDefault() {
        var selection = TidySelection()
        selection.update([item("a.png"), item("a.pdf"), item("a.drawio")])
        selection.set(.pdfs, ticked: false)
        selection.set(.other, ticked: true)
        selection.update(["a.png", "b.png", "a.pdf", "b.pdf", "a.drawio", "b.drawio"].map { item($0) })
        #expect(names(selection, .sort) == ["a.drawio", "a.png", "b.png"])
    }

    @Test func anUntickedFileStaysUntickedWhenListedAgain() {
        var selection = TidySelection()
        selection.update([item("a.png"), item("b.png")])
        selection.toggle(item("a.png"))
        selection.update([item("b.png")])
        selection.update([item("a.png"), item("b.png")])
        #expect(names(selection, .sort) == ["b.png"])
    }

    @Test func aTickedFileThatIsNoLongerListedIsNotMoved() {
        var selection = TidySelection()
        selection.update([item("a.png"), item("b.png")])
        selection.update([item("b.png")])
        #expect(names(selection, .sort) == ["b.png"])
    }

    @Test func tickingOneFileOfAnUntickedKindPicksOnlyThatFile() {
        var selection = TidySelection()
        selection.update([item("a.dmg"), item("b.dmg")])
        selection.toggle(item("b.dmg"))
        #expect(names(selection, .trash) == ["b.dmg"])
    }
}

struct TidyResultTests {
    private func moved(_ name: String) -> TidiedItem {
        TidiedItem(
            originalURL: URL(fileURLWithPath: "/h/Downloads/\(name)"), currentURL: URL(fileURLWithPath: "/h/Downloads/Images/\(name)"),
            bytes: 1, action: .sort, folder: .downloads, identity: FileIdentity(device: 1, inode: 1)
        )
    }

    private func outcome(_ names: [String], failing: [String] = []) -> TidyOutcome {
        var outcome = TidyOutcome()
        outcome.moved = names.map(moved)
        outcome.failures = failing.map { CleanupFailure(url: URL(fileURLWithPath: "/h/Desktop/\($0)"), kind: .changedSinceScan) }
        return outcome
    }

    @Test func aRunThatMovedNothingKeepsTheEarlierUndo() {
        let first = TidyResult(outcome(["a.png"]), in: .downloads)
        let second = TidyResult(outcome([], failing: ["b.png"]), in: .desktop, after: first)
        #expect(second.moved == first.moved)
        #expect(second.folder == .downloads)
        #expect(second.failures.count == 1)
    }

    @Test func aRunThatMovedSomethingReplacesIt() {
        let first = TidyResult(outcome(["a.png"]), in: .downloads)
        let second = TidyResult(outcome(["b.png"]), in: .desktop, after: first)
        #expect(second.moved.map(\.originalURL.lastPathComponent) == ["b.png"])
        #expect(second.folder == .desktop)
    }

    @Test func whatCouldNotGoBackCanBeTriedAgain() {
        var result = TidyResult(outcome(["a.png", "b.png"]), in: .downloads)
        result.finishUndo([CleanupFailure(url: moved("b.png").originalURL, kind: .originalExists)])
        #expect(result.restored == 1)
        #expect(result.moved == [moved("b.png")])
        #expect(result.failures.count == 1)
    }

    @Test func filesPutBackFromHistoryLeaveTheUndo() {
        var result = TidyResult(outcome(["a.png", "b.png"]), in: .downloads)
        result.finishUndo([
            CleanupFailure(url: moved("a.png").originalURL, kind: .originalExists),
            CleanupFailure(url: moved("b.png").originalURL, kind: .originalExists)
        ])
        result.putBackElsewhere([moved("a.png"), moved("other.png")])
        #expect(result.moved == [moved("b.png")])
        #expect(result.failures.map(\.url) == [moved("b.png").originalURL])
        #expect(result.restored == 1)
    }
}

struct TidyRunTests {
    let fixture: FixtureHome
    let log: CleanupLog
    let tidier: Tidier

    init() throws {
        fixture = try FixtureHome()
        log = CleanupLog(url: fixture.root.appendingPathComponent("log.jsonl"))
        tidier = Tidier(home: fixture.home, trash: FixtureTrash(directory: fixture.root.appendingPathComponent("trash")), log: log)
    }

    private func sortAll() async throws -> TidyOutcome {
        let items = try TidyScanner.scan(.downloads, home: fixture.home, minAgeDays: 0)
        return await tidier.run(items.map { TidyRequest(item: $0, action: $0.kind == .installers ? .trash : .sort) }, in: .downloads)
    }

    private func exists(_ relative: String) -> Bool {
        FileManager.default.fileExists(atPath: fixture.home.appendingPathComponent(relative).path)
    }

    @Test func aWholeRunLongerThanTheHistoryListCanBeUndone() async throws {
        for number in 0 ..< 320 {
            try fixture.file("Downloads/\(number).png")
        }
        try fixture.file("Downloads/setup.dmg")
        _ = try await sortAll()
        let run = try #require(try TidyRun.undoable(in: log.entries()).first)
        #expect(run.items.count == 321)
        #expect(run.folder == .downloads)
        #expect(await tidier.undo(run.items).isEmpty)
        #expect(exists("Downloads/319.png") && exists("Downloads/setup.dmg"))
        // The folder this run made goes too, even when undone from the log.
        #expect(!exists("Downloads/Images"))
        #expect(try TidyRun.undoable(in: log.entries()).isEmpty)
    }

    @Test func eachRunIsSeparateAndNewestFirst() async throws {
        try fixture.file("Downloads/a.png")
        _ = try await sortAll()
        try fixture.file("Downloads/b.png")
        _ = try await sortAll()
        let runs = try TidyRun.undoable(in: log.entries())
        #expect(runs.map { $0.items.map(\.originalURL.lastPathComponent) } == [["b.png"], ["a.png"]])
    }

    @Test func aFileSortedAgainBelongsOnlyToTheLaterRun() async throws {
        try fixture.file("Downloads/a.png")
        #expect(try await tidier.undo(sortAll().moved).isEmpty)
        _ = try await sortAll()
        #expect(try TidyRun.undoable(in: log.entries()).count == 1)
    }

    @Test func filesThatWentElsewhereAreNotCounted() async throws {
        try fixture.file("Downloads/a.png")
        try fixture.file("Downloads/b.png")
        _ = try await sortAll()
        try FileManager.default.removeItem(at: fixture.home.appendingPathComponent("Downloads/Images/a.png"))
        let run = try #require(try TidyRun.undoable(in: log.entries()).first)
        #expect(run.items.map(\.originalURL.lastPathComponent) == ["b.png"])
    }

    @Test func undoingFromTheLogKeepsAFolderThatWasThereBefore() async throws {
        try fixture.directory("Downloads/Images")
        try fixture.file("Downloads/a.png")
        _ = try await sortAll()
        let run = try #require(try TidyRun.undoable(in: log.entries()).first)
        #expect(await tidier.undo(run.items).isEmpty)
        #expect(exists("Downloads/Images"))
    }

    @Test func aBigTidyDoesNotPushOtherCleanupsOutOfHistory() {
        let old = CleanupLog.Entry(ruleID: "old-downloads", action: "trash", path: "/h/x", bytes: 1)
        let tidied = (0 ..< 400).map { CleanupLog.Entry(ruleID: "tidy.downloads", action: "move", path: "/h/\($0)", bytes: 1) }
        let rows = CleanupLog.historyRows([old] + tidied, limit: 300)
        #expect(rows.count == 301)
        #expect(rows.first?.path == "/h/399")
        #expect(rows.last == old)
    }

    @Test func entriesWrittenBeforeRunsWereRecordedStillDecode() throws {
        let line = #"{"action":"trash","bytes":1,"date":"2026-01-01T00:00:00Z","path":"/h/a","ruleID":"r"}"#
        try Data((line + "\n").utf8).write(to: log.url)
        #expect(try log.entries().first?.run == nil)
        #expect(try log.entries().count == 1)
    }
}
