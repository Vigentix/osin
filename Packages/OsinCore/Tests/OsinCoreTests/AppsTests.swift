import Foundation
import Testing
@testable import OsinCore

/// A fake app bundle with an Info.plist.
@discardableResult
private func makeApp(_ relative: String, bundleID: String, in base: URL, name: String? = nil) throws -> URL {
    let url = base.appendingPathComponent(relative)
    let contents = url.appendingPathComponent("Contents")
    try FileManager.default.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
    var info: [String: Any] = ["CFBundleIdentifier": bundleID, "CFBundleShortVersionString": "1.2"]
    if let name {
        info["CFBundleName"] = name
    }
    try (info as NSDictionary).write(to: contents.appendingPathComponent("Info.plist"))
    try Data(repeating: 1, count: 50000).write(to: contents.appendingPathComponent("MacOS/app"))
    return url
}

struct AppInventoryTests {
    @Test func listsAppsInAppFoldersButNotApplesOrOsin() throws {
        let fixture = try FixtureHome()
        let system = fixture.outside
        try makeApp("Applications/Slack.app", bundleID: "com.tinyspeck.slackmacgap", in: system)
        try makeApp("Applications/Adobe/Photoshop.app", bundleID: "com.adobe.Photoshop", in: system)
        try makeApp("Applications/Safari.app", bundleID: "com.apple.Safari", in: system)
        try makeApp("Applications/Osin.app", bundleID: "com.vigentix.osin", in: system)
        try makeApp("Applications/Deep/er/Too.app", bundleID: "com.example.too", in: system)
        try makeApp("Applications/Mine.app", bundleID: "com.example.mine", in: fixture.home)
        let slackPath = system.appendingPathComponent("Applications/Slack.app").standardizedFileURL.path
        let apps = AppInventory.scan(home: fixture.home, system: system, casks: [slackPath: "slack"])
        #expect(Set(apps.map(\.bundleID)) == ["com.tinyspeck.slackmacgap", "com.adobe.Photoshop", "com.example.mine"])
        #expect(apps.first { $0.bundleID == "com.tinyspeck.slackmacgap" }?.source == .homebrew(cask: "slack"))
        #expect(apps.allSatisfy { $0.bytes >= 50000 && $0.identity != nil })
    }

    @Test func linkedAppsAreNotListed() throws {
        let fixture = try FixtureHome()
        let real = try makeApp("Real.app", bundleID: "com.example.real", in: fixture.outside)
        try FileManager.default.createDirectory(
            at: fixture.outside.appendingPathComponent("Applications"),
            withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(
            at: fixture.outside.appendingPathComponent("Applications/Real.app"),
            withDestinationURL: real
        )
        #expect(AppInventory.scan(home: fixture.home, system: fixture.outside, casks: [:]).isEmpty)
    }

    @Test func homebrewReceiptsMapAppsToCasks() throws {
        let fixture = try FixtureHome()
        let receipt = fixture.outside.appendingPathComponent("Caskroom/iterm2/.metadata/INSTALL_RECEIPT.json")
        try FileManager.default.createDirectory(at: receipt.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"uninstall_artifacts":[{"app":["iTerm.app"]},{"zap":[]}]}"#.utf8).write(to: receipt)
        let renamed = fixture.outside.appendingPathComponent("Caskroom/editor/.metadata/INSTALL_RECEIPT.json")
        try FileManager.default.createDirectory(at: renamed.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"uninstall_artifacts":[{"app":["Editor Beta.app",{"target":"Editor.app"}]}]}"#.utf8).write(to: renamed)
        try Data(#"{"appdir":"~/Applications"}"#.utf8).write(to: renamed.deletingLastPathComponent().appendingPathComponent("config.json"))
        let casks = AppInventory.homebrewCasks(caskrooms: [fixture.outside.appendingPathComponent("Caskroom")], home: fixture.home)
        #expect(casks == [
            "/Applications/iTerm.app": "iterm2",
            fixture.home.appendingPathComponent("Applications/Editor.app").standardizedFileURL.path: "editor"
        ])
    }
}

struct AppLeftoverTests {
    @Test func findsLeftoversByBundleIDAndExactName() throws {
        let fixture = try FixtureHome()
        let id = "com.example.chat"
        try fixture.file("Library/Caches/\(id)/a")
        try fixture.file("Library/Preferences/\(id).plist")
        try fixture.file("Library/Preferences/ByHost/\(id).1996A7C2-228C-5588-B72D-6E55B39C0146.plist")
        try fixture.file("Library/Preferences/ByHost/\(id).beta.plist") // another app, not a host
        try fixture.file("Library/Application Support/Chat/db")
        try fixture.file("Library/Saved Application State/\(id).savedState/x")
        try fixture.file("Library/LaunchAgents/\(id).helper.plist")
        try fixture.file("Library/Containers/\(id)/Data/x")
        try fixture.file("Library/Group Containers/ABCDE12345.\(id)/x")
        try fixture.file("Library/Caches/com.example.chatter/a") // a different app
        try fixture.file("Library/Application Support/Chatty/a")
        let found = AppLeftovers.find(bundleID: id, name: "Chat", home: fixture.home, system: fixture.outside, includeContainers: false)
        let names = Set(found.map { $0.url.path.replacingOccurrences(of: fixture.home.path + "/Library/", with: "") })
        #expect(names == [
            "Caches/\(id)", "Preferences/\(id).plist", "Preferences/ByHost/\(id).1996A7C2-228C-5588-B72D-6E55B39C0146.plist",
            "Application Support/Chat",
            "Saved Application State/\(id).savedState", "LaunchAgents/\(id).helper.plist"
        ])
        #expect(found.first { $0.url.lastPathComponent == "Chat" }?.match == .name)
        #expect(found.first { $0.kind == .launchAgent }?.match == .related)
        let withContainers = AppLeftovers.find(
            bundleID: id,
            name: "Chat",
            home: fixture.home,
            system: fixture.outside,
            includeContainers: true
        )
        #expect(withContainers.contains { $0.kind == .containers })
        #expect(withContainers.first { $0.kind == .groupContainers }?.match == .related)
    }

    @Test func differentlyCasedAndGenericNamesAreNotMatched() throws {
        let fixture = try FixtureHome()
        try fixture.file("Library/Caches/COM.EXAMPLE.APP/a")
        try fixture.file("Library/Application Support/Code/a")
        let found = AppLeftovers.find(
            bundleID: "com.example.app",
            name: "Code",
            home: fixture.home,
            system: fixture.outside,
            includeContainers: false
        )
        #expect(found.isEmpty)
    }

    @Test func bundleIDsCannotReachOtherFolders() throws {
        let fixture = try FixtureHome()
        try fixture.file("Library/Application Support/Firefox/profile")
        #expect(AppLeftovers.find(
            bundleID: "../Application Support/Firefox",
            name: "X",
            home: fixture.home,
            system: fixture.outside,
            includeContainers: false
        ).isEmpty)
        #expect(!AppFolders.isValidBundleID("com.foo/../bar"))
        #expect(!AppFolders.isValidBundleID("com..foo"))
        #expect(AppFolders.isValidBundleID("com.foo.Bar-2_x"))
    }

    @Test func helpersOfAppsOnOtherVolumesAreNotOrphans() {
        #expect(!AppLeftovers.isOrphaned("com.vendor.editor.ShipIt", installed: []) { $0 == "com.vendor.editor" })
    }

    @Test func systemLeftoversAreListedOnly() throws {
        let fixture = try FixtureHome()
        try fixture.file("Library/LaunchDaemons/com.example.app.helper.plist", in: fixture.outside)
        let found = AppLeftovers.find(
            bundleID: "com.example.app",
            name: "Example",
            home: fixture.home,
            system: fixture.outside,
            includeContainers: false
        )
        #expect(found.count == 1)
        #expect(found.first?.isSystem == true)
    }

    @Test func bundleIDsAreReadFromLibraryEntries() {
        #expect(AppLeftovers.bundleID(fromEntry: "com.foo.bar.plist") == "com.foo.bar")
        #expect(AppLeftovers.bundleID(fromEntry: "com.foo.bar.savedState") == "com.foo.bar")
        #expect(AppLeftovers.bundleID(fromEntry: "com.foo.Bar-2") == "com.foo.Bar-2")
        #expect(AppLeftovers.bundleID(fromEntry: "com.apple.Safari") == nil)
        #expect(AppLeftovers.bundleID(fromEntry: "group.com.foo.bar") == nil)
        #expect(AppLeftovers.bundleID(fromEntry: "Google") == nil)
        #expect(AppLeftovers.bundleID(fromEntry: "foo.bar") == nil)
        #expect(AppLeftovers.bundleID(fromEntry: "1.2.3") == nil)
    }

    @Test func helpersOfInstalledAppsAreNotOrphans() {
        let installed: Set = ["com.tinyspeck.slackmacgap"]
        #expect(!AppLeftovers.isOrphaned("com.tinyspeck.slackmacgap", installed: installed) { _ in false })
        #expect(!AppLeftovers.isOrphaned("com.tinyspeck.slackmacgap.ShipIt", installed: installed) { _ in false })
        #expect(!AppLeftovers.isOrphaned("com.example.elsewhere", installed: installed) { _ in true })
        #expect(AppLeftovers.isOrphaned("com.example.gone", installed: installed) { _ in false })
    }

    @Test func smartScanFindsOnlyOldLeftoversOfRemovedApps() async throws {
        let fixture = try FixtureHome()
        try fixture.file("Library/Preferences/com.osin-test.gone.plist", age: 60)
        try fixture.file("Library/Preferences/com.osin-test.recent.plist", age: 2)
        try fixture.file("Library/Preferences/com.apple.finder.plist", age: 60)
        try fixture.file("Library/Preferences/loginwindow.plist", age: 60)
        let rule = try #require(try CleanupRule.bundled().first { $0.id == "apps.leftovers" })
        let result = try await Scanner(home: fixture.home).scan([rule])
        #expect(result[0].items.map(\.url.lastPathComponent) == ["com.osin-test.gone.plist"])
    }
}

struct AppUninstallTests {
    private func cleaner(_ fixture: FixtureHome, running: Set<String> = []) -> Cleaner {
        Cleaner(
            home: fixture.home,
            trash: FixtureTrash(directory: fixture.root.appendingPathComponent("trash")),
            log: CleanupLog(url: fixture.root.appendingPathComponent("log.jsonl")),
            runningApps: { running },
            system: fixture.outside.resolvingSymlinksInPath()
        )
    }

    @Test func appsGoToTheTrashAndComeBack() async throws {
        let fixture = try FixtureHome()
        let system = fixture.outside.resolvingSymlinksInPath()
        let url = try makeApp("Applications/Chat.app", bundleID: "com.example.chat", in: system)
        let app = try #require(AppInventory.read(url, home: fixture.home, system: system, casks: [:]))
        let cleaner = cleaner(fixture)
        let trashed = try await cleaner.trashApp(app).get()
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(await cleaner.undo([trashed]).isEmpty)
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    @Test func restoreRefusesALinkedAppFolder() async throws {
        let fixture = try FixtureHome()
        let home = fixture.home.resolvingSymlinksInPath()
        let url = try makeApp("Applications/Chat.app", bundleID: "com.example.chat", in: home)
        let app = try #require(AppInventory.read(url, home: home, system: fixture.outside.resolvingSymlinksInPath(), casks: [:]))
        let cleaner = cleaner(fixture)
        let trashed = try await cleaner.trashApp(app).get()
        let elsewhere = fixture.outside.appendingPathComponent("elsewhere")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.removeItem(at: home.appendingPathComponent("Applications"))
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent("Applications"), withDestinationURL: elsewhere)
        #expect(await cleaner.undo([trashed]).map(\.kind) == [.throughSymbolicLink])
        #expect(!FileManager.default.fileExists(atPath: elsewhere.appendingPathComponent("Chat.app").path))
    }

    @Test func runningOrReplacedAppsStay() async throws {
        let fixture = try FixtureHome()
        let system = fixture.outside.resolvingSymlinksInPath()
        let url = try makeApp("Applications/Chat.app", bundleID: "com.example.chat", in: system)
        let app = try #require(AppInventory.read(url, home: fixture.home, system: system, casks: [:]))
        let running = await cleaner(fixture, running: ["Chat.app"]).trashApp(app)
        #expect((try? running.get()) == nil)
        try FileManager.default.removeItem(at: url)
        try makeApp("Applications/Chat.app", bundleID: "com.example.other", in: system)
        if case let .failure(failure) = await cleaner(fixture).trashApp(app) {
            #expect(failure.kind == .notAnApp)
        } else {
            Issue.record("A different app was moved")
        }
    }

    @Test func leftoversGoButLibraryFoldersStay() async throws {
        let fixture = try FixtureHome()
        let plist = try fixture.file("Library/Preferences/com.example.chat.plist")
        let library = try fixture.directory("Library/Preferences")
        let rule = CleanupRule(
            id: "apps.uninstall.leftovers", name: "", detail: "", tier: .review, action: .trash, regenerable: false, paths: [],
            special: .appLeftovers
        )
        let items = [plist, library].map { ScanItem(
            url: $0.resolvingSymlinksInPath(),
            bytes: 1,
            modified: nil,
            identity: FileIdentity(path: $0.path)
        ) }
        let outcome = await cleaner(fixture).clean([CleanupSelection(rule: rule, items: items)])
        #expect(outcome.trashed.map(\.originalURL.lastPathComponent) == ["com.example.chat.plist"])
        #expect(outcome.failures.map(\.kind) == [.protectedLocation])
    }
}
