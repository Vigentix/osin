import Foundation
import Testing
@testable import OsinCore

private struct FailingTrash: TrashMover {
    func moveToTrash(_: URL) throws -> URL {
        throw CocoaError(.fileWriteNoPermission)
    }
}

struct TidyKindTests {
    @Test(arguments: [
        ("a.PNG", TidyKind.images), ("a.heic", .images), ("a.pdf", .pdfs), ("a.docx", .documents), ("a.xlsx", .documents),
        ("a.md", .documents), ("a.mov", .videos), ("a.wav", .audio), ("a.zip", .archives), ("a.tar.gz", .archives),
        ("a.dmg", .installers), ("a.pkg", .installers), ("a.drawio", .other), ("README", .other)
    ])
    func sortsByExtension(_ name: String, _ kind: TidyKind) {
        #expect(TidyKind(fileName: name) == kind)
    }

    @Test func everyKindHasItsOwnFolder() {
        #expect(Set(TidyKind.allCases.map(\.folderName)).count == TidyKind.allCases.count)
    }
}

struct TidyScannerTests {
    private func names(_ fixture: FixtureHome, days: Int = 0, folder: TidyFolder = .downloads, added: Date? = nil) throws -> [String] {
        try TidyScanner.scan(folder, home: fixture.home, minAgeDays: days, dateAdded: { _ in added }).map(\.url.lastPathComponent).sorted()
    }

    @Test func listsLooseFilesOnly() throws {
        let fixture = try FixtureHome()
        try fixture.file("Downloads/a.png")
        try fixture.file("Downloads/.hidden.png")
        try fixture.file("Downloads/Project/b.png")
        try fixture.file("Downloads/Tool.app/Contents/Info.plist")
        try fixture.file("Desktop/c.png")
        try FileManager.default.createSymbolicLink(
            at: fixture.home.appendingPathComponent("Downloads/link.png"),
            withDestinationURL: fixture.home.appendingPathComponent("Desktop/c.png")
        )
        #expect(try names(fixture) == ["a.png"])
        #expect(try names(fixture, folder: .desktop) == ["c.png"])
    }

    @Test func skipsAliasesAndFilesHiddenByFlag() throws {
        let fixture = try FixtureHome()
        let target = try fixture.file("Downloads/a.png")
        var hidden = try fixture.file("Downloads/hidden.png")
        var values = URLResourceValues()
        values.isHidden = true
        try hidden.setResourceValues(values)
        let alias = try target.bookmarkData(options: .suitableForBookmarkFile)
        try URL.writeBookmarkData(alias, to: fixture.home.appendingPathComponent("Downloads/alias.png"))
        #expect(try names(fixture) == ["a.png"])
    }

    @Test func skipsDownloadsInProgress() throws {
        let fixture = try FixtureHome()
        for name in ["a.crdownload", "b.part", "c.download", "movie.mp4", "movie.mp4.part", "done.zip"] {
            try fixture.file("Downloads/\(name)")
        }
        // Firefox keeps an empty `movie.mp4` beside `movie.mp4.part`.
        #expect(try names(fixture) == ["done.zip"])
    }

    @Test func ageCountsFromTheLaterOfModifiedAndAdded() throws {
        let fixture = try FixtureHome()
        try fixture.file("Downloads/old.pdf", age: 40)
        try fixture.file("Downloads/new.pdf", age: 1)
        #expect(try names(fixture, days: 30) == ["old.pdf"])
        // An old document downloaded yesterday is new here.
        #expect(try names(fixture, days: 30, added: Date().addingTimeInterval(-86400)).isEmpty)
    }

    @Test func aFolderThatCannotBeReadIsAnError() throws {
        let fixture = try FixtureHome()
        #expect(throws: (any Error).self) { try TidyScanner.scan(.downloads, home: fixture.home, minAgeDays: 0) }
    }

    @Test func aLinkedFolderIsRefused() throws {
        let fixture = try FixtureHome()
        try fixture.file("a.png", in: fixture.outside)
        try FileManager.default.createSymbolicLink(
            at: fixture.home.appendingPathComponent("Desktop"), withDestinationURL: fixture.outside
        )
        #expect(throws: (any Error).self) { try TidyScanner.scan(.desktop, home: fixture.home, minAgeDays: 0) }
    }
}

struct TidierTests {
    let fixture: FixtureHome
    let log: CleanupLog
    let tidier: Tidier

    init() throws {
        fixture = try FixtureHome()
        log = CleanupLog(url: fixture.root.appendingPathComponent("log.jsonl"))
        tidier = Tidier(home: fixture.home, trash: FixtureTrash(directory: fixture.root.appendingPathComponent("trash")), log: log)
    }

    private func exists(_ relative: String) -> Bool {
        FileManager.default.fileExists(atPath: fixture.home.appendingPathComponent(relative).path)
    }

    private func text(_ relative: String) throws -> String {
        try String(contentsOf: fixture.home.appendingPathComponent(relative), encoding: .utf8)
    }

    private func write(_ relative: String, _ text: String) throws {
        try Data(text.utf8).write(to: fixture.file(relative))
    }

    private func scan(_ folder: TidyFolder = .downloads) throws -> [TidyItem] {
        try TidyScanner.scan(folder, home: fixture.home, minAgeDays: 0)
    }

    private func run(_ action: TidyAction, _ folder: TidyFolder = .downloads) async throws -> TidyOutcome {
        try await tidier.run(scan(folder).map { TidyRequest(item: $0, action: action) }, in: folder)
    }

    @Test(arguments: TidyFolder.allCases)
    func sortsInPlaceAndUndoes(_ folder: TidyFolder) async throws {
        try write("\(folder.rawValue)/a.png", "a")
        try write("\(folder.rawValue)/b.pdf", "b")
        let outcome = try await run(.sort, folder)
        #expect(outcome.failures.isEmpty)
        #expect(outcome.moved.count == 2)
        #expect(try text("\(folder.rawValue)/Images/a.png") == "a")
        #expect(try text("\(folder.rawValue)/PDFs/b.pdf") == "b")
        #expect(!exists("\(folder.rawValue)/a.png"))

        #expect(await tidier.undo(outcome.moved).isEmpty)
        #expect(try text("\(folder.rawValue)/a.png") == "a")
        #expect(!exists("\(folder.rawValue)/Images"))
    }

    @Test func undoKeepsFoldersThatWereThereOrHoldSomething() async throws {
        try fixture.directory("Downloads/PDFs")
        try fixture.file("Downloads/a.png")
        try fixture.file("Downloads/b.pdf")
        let outcome = try await run(.sort)
        try fixture.file("Downloads/Images/mine.png")
        #expect(await tidier.undo(outcome.moved).isEmpty)
        #expect(exists("Downloads/PDFs"))
        #expect(exists("Downloads/Images/mine.png"))
    }

    @Test func neverOverwrites() async throws {
        try write("Downloads/Images/a.png", "first")
        try write("Downloads/Images/a 2.png", "second")
        try write("Downloads/a.png", "third")
        let outcome = try await run(.sort)
        #expect(outcome.failures.isEmpty)
        #expect(try text("Downloads/Images/a.png") == "first")
        #expect(try text("Downloads/Images/a 2.png") == "second")
        #expect(try text("Downloads/Images/a 3.png") == "third")
        #expect(await tidier.undo(outcome.moved).isEmpty)
        #expect(try text("Downloads/a.png") == "third")
    }

    @Test func undoNeverOverwritesAFileThatReappeared() async throws {
        try write("Downloads/a.png", "sorted")
        let outcome = try await run(.sort)
        try write("Downloads/a.png", "new")
        let failures = await tidier.undo(outcome.moved)
        #expect(failures.map(\.kind) == [.originalExists])
        #expect(try text("Downloads/a.png") == "new")
        #expect(try text("Downloads/Images/a.png") == "sorted")
    }

    @Test(arguments: TidyFolder.allCases)
    func trashesAndUndoes(_ folder: TidyFolder) async throws {
        try write("\(folder.rawValue)/setup.dmg", "x")
        let outcome = try await run(.trash, folder)
        #expect(outcome.moved.map(\.action) == [.trash])
        #expect(!exists("\(folder.rawValue)/setup.dmg"))
        #expect(await tidier.undo(outcome.moved).isEmpty)
        #expect(try text("\(folder.rawValue)/setup.dmg") == "x")
    }

    @Test func aTrashThatRefusesLosesNothing() async throws {
        try fixture.file("Desktop/a.png")
        let stuck = Tidier(home: fixture.home, trash: FailingTrash(), log: log)
        let outcome = try await stuck.run(scan(.desktop).map { TidyRequest(item: $0, action: .trash) }, in: .desktop)
        #expect(outcome.failures.count == 1)
        #expect(exists("Desktop/a.png"))
    }

    @Test func refusesItemsFromAnywhereElse() async throws {
        for path in ["Documents/a.png", "Downloads/Project/a.png", "Desktop/a.png"] {
            let url = try fixture.file(path).resolvingSymlinksInPath()
            let item = try TidyItem(
                url: url,
                bytes: 1,
                modified: modified(url),
                date: Date(),
                identity: #require(FileIdentity(path: url.path))
            )
            for action in [TidyAction.sort, .trash] {
                let outcome = await tidier.run([TidyRequest(item: item, action: action)], in: .downloads)
                #expect(outcome.failures.map(\.kind) == [.protectedLocation])
            }
            #expect(exists(path))
        }
    }

    private func modified(_ url: URL) throws -> Date {
        try #require(FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)
    }

    @Test func refusesAFileReplacedOrEditedSinceTheScan() async throws {
        try fixture.file("Downloads/replaced.png")
        let edited = try fixture.file("Downloads/edited.png", age: 5)
        let items = try scan()
        let replaced = fixture.home.appendingPathComponent("Downloads/replaced.png")
        let kept = fixture.home.appendingPathComponent("Downloads/kept-inode")
        try FileManager.default.moveItem(at: replaced, to: kept)
        try fixture.file("Downloads/replaced.png")
        try Data("edited".utf8).write(to: edited)
        let outcome = await tidier.run(items.map { TidyRequest(item: $0, action: .trash) }, in: .downloads)
        #expect(outcome.moved.isEmpty)
        #expect(outcome.failures.map(\.kind) == [.changedSinceScan, .changedSinceScan])
    }

    @Test func aMissingFileIsCountedNotFailed() async throws {
        let file = try fixture.file("Downloads/a.png")
        let items = try scan()
        try FileManager.default.removeItem(at: file)
        let outcome = await tidier.run(items.map { TidyRequest(item: $0, action: .sort) }, in: .downloads)
        #expect(outcome.moved.isEmpty && outcome.failures.isEmpty)
        #expect(outcome.missing == 1)
        #expect(!exists("Downloads/Images"))
    }

    @Test func aLinkedDestinationIsRefused() async throws {
        try fixture.file("Downloads/a.png")
        try FileManager.default.createSymbolicLink(
            at: fixture.home.appendingPathComponent("Downloads/Images"), withDestinationURL: fixture.outside
        )
        let outcome = try await run(.sort)
        #expect(outcome.failures.map(\.kind) == [.throughSymbolicLink])
        #expect(exists("Downloads/a.png"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.outside.path).isEmpty)
    }

    @Test func aFileInTheWayOfTheFolderIsReported() async throws {
        try fixture.file("Downloads/a.png")
        try fixture.file("Downloads/Images", age: 0)
        let items = try scan().filter { $0.kind == .images }
        let outcome = await tidier.run(items.map { TidyRequest(item: $0, action: .sort) }, in: .downloads)
        #expect(outcome.failures.count == 1)
        #expect(exists("Downloads/a.png"))
    }

    @Test func nothingMovesWithoutALog() async throws {
        try fixture.file("Downloads/a.png")
        let blocked = Tidier(home: fixture.home, log: CleanupLog(url: URL(fileURLWithPath: "/nonexistent/osin/log.jsonl")))
        let outcome = try await blocked.run(scan().map { TidyRequest(item: $0, action: .sort) }, in: .downloads)
        #expect(outcome.failures.map(\.kind) == [.logUnavailable])
        #expect(exists("Downloads/a.png"))
    }

    @Test func historyCanUndoLater() async throws {
        try write("Desktop/a.png", "a")
        try write("Desktop/b.dmg", "b")
        let items = try scan(.desktop)
        _ = await tidier.run(items.map { TidyRequest(item: $0, action: $0.kind == .installers ? .trash : .sort) }, in: .desktop)
        let entries = try log.entries()
        #expect(Set(entries.map(\.action)) == ["move", "trash"])
        let moved = entries.compactMap(TidiedItem.init(entry:))
        #expect(moved.count == 2)
        #expect(await tidier.undo(moved).isEmpty)
        #expect(try text("Desktop/a.png") == "a")
        #expect(try text("Desktop/b.dmg") == "b")
        #expect(try log.entries().filter { $0.action == "restore" }.count == 2)
        #expect(try log.freedBytesTotal() == 0)
    }

    @Test func undoOnlyWritesDirectlyIntoItsFolder() async throws {
        try fixture.file("Downloads/a.png")
        let moved = try #require(try await run(.sort).moved.first)
        for path in ["Documents/a.png", "Downloads/Project/a.png", "Downloads/../.ssh/a.png"] {
            let forged = TidiedItem(
                originalURL: fixture.home.appendingPathComponent(path), currentURL: moved.currentURL, bytes: 1, action: .sort,
                folder: .downloads, identity: moved.identity
            )
            #expect(await tidier.undo([forged]).map(\.kind) == [.protectedLocation])
        }
        #expect(exists("Downloads/Images/a.png"))
    }

    @Test func undoRefusesAnotherFileAtTheSamePlace() async throws {
        try fixture.file("Downloads/a.png")
        let outcome = try await run(.sort)
        let sorted = try #require(outcome.moved.first).currentURL
        try FileManager.default.moveItem(at: sorted, to: fixture.outside.appendingPathComponent("elsewhere.png"))
        try fixture.file("Downloads/Images/a.png")
        #expect(await tidier.undo(outcome.moved).map(\.kind) == [.changedSinceMove])
        #expect(!exists("Downloads/a.png"))
        try FileManager.default.removeItem(at: sorted)
        #expect(await tidier.undo(outcome.moved).map(\.kind) == [.notTheMovedItem])
    }

    @Test func undoOnlyTakesFromAKindFolder() async throws {
        try fixture.file("Downloads/a.png")
        let moved = try #require(try await run(.sort).moved.first)
        let elsewhere = try fixture.file("Documents/a.png")
        let forged = try TidiedItem(
            originalURL: moved.originalURL, currentURL: elsewhere, bytes: 1, action: .sort, folder: .downloads,
            identity: #require(FileIdentity(path: elsewhere.path))
        )
        #expect(await tidier.undo([forged]).map(\.kind) == [.notTheMovedItem])
        #expect(exists("Documents/a.png"))
    }

    @Test func undoNeedsTheLog() async throws {
        try fixture.file("Downloads/a.png")
        let outcome = try await run(.sort)
        let blocked = Tidier(home: fixture.home, log: CleanupLog(url: URL(fileURLWithPath: "/nonexistent/osin/log.jsonl")))
        #expect(await blocked.undo(outcome.moved).map(\.kind) == [.logUnavailable])
        #expect(exists("Downloads/Images/a.png"))
    }

    @Test func aFolderLinkedSinceTheScanIsRefused() async throws {
        try fixture.file("Desktop/a.png")
        let items = try scan(.desktop)
        let desktop = fixture.home.appendingPathComponent("Desktop")
        let real = fixture.outside.appendingPathComponent("Desktop")
        try FileManager.default.moveItem(at: desktop, to: real)
        try FileManager.default.createSymbolicLink(at: desktop, withDestinationURL: real)
        for action in TidyAction.allCases {
            let outcome = await tidier.run(items.map { TidyRequest(item: $0, action: action) }, in: .desktop)
            #expect(outcome.failures.map(\.kind) == [.throughSymbolicLink])
        }
        #expect(FileManager.default.fileExists(atPath: real.appendingPathComponent("a.png").path))
    }

    @Test func otherCleanupsStillRefuseTheDesktop() async throws {
        let url = try fixture.file("Desktop/a.png").resolvingSymlinksInPath()
        let cleaner = Cleaner(home: fixture.home, trash: FixtureTrash(directory: fixture.outside), log: log)
        let rule = CleanupRule(
            id: "space-lens", name: "", detail: "", tier: .review, action: .trash, regenerable: false, paths: ["~/*"],
            special: .userSelected
        )
        let item = ScanItem(url: url, bytes: 1, modified: nil, identity: FileIdentity(path: url.path))
        let outcome = await cleaner.clean([CleanupSelection(rule: rule, items: [item])])
        #expect(outcome.failures.map(\.kind) == [.protectedLocation])
        #expect(exists("Desktop/a.png"))
    }
}
