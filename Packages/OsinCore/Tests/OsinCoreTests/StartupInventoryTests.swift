import Foundation
import Testing
@testable import OsinCore

private let userAgents = "Library/LaunchAgents"

@discardableResult
private func plist(_ file: String, _ contents: [String: Any], in base: URL, folder: String = userAgents) throws -> URL {
    let url = base.appendingPathComponent(folder).appendingPathComponent(file)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try PropertyListSerialization.data(fromPropertyList: contents, format: .xml, options: 0).write(to: url)
    return url
}

struct StartupInventoryTests {
    private func items(_ fixture: FixtureHome) -> [StartupItem] {
        StartupInventory.items(home: fixture.home, system: fixture.outside)
    }

    private func item(_ contents: [String: Any]) throws -> StartupItem {
        let fixture = try FixtureHome()
        try plist("a.plist", contents, in: fixture.home)
        return try #require(items(fixture).first)
    }

    @Test func readsTheThreeFolders() throws {
        let fixture = try FixtureHome()
        try plist("c.plist", ["Label": "com.example.c"], in: fixture.outside, folder: "Library/LaunchDaemons")
        try plist("b.plist", ["Label": "com.example.b"], in: fixture.outside)
        try plist("a.plist", ["Label": "com.example.a"], in: fixture.home)
        try fixture.file("Library/LaunchAgents/notes.txt")
        #expect(items(fixture).map(\.kind) == [.userAgent, .sharedAgent, .daemon])
        #expect(items(fixture).map(\.label) == ["com.example.a", "com.example.b", "com.example.c"])
    }

    @Test func usesTheLabelInsideTheFile() throws {
        #expect(try item(["Label": "com.example.b"]).label == "com.example.b")
    }

    @Test func unreadablePlistsAreListedWithoutALabel() throws {
        let fixture = try FixtureHome()
        try fixture.file("Library/LaunchAgents/com.example.empty.plist", bytes: 0)
        let locked = try plist("com.example.locked.plist", ["Label": "com.example.locked"], in: fixture.home)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        let found = items(fixture)
        #expect(found.map(\.name) == ["com.example.empty", "com.example.locked"])
        #expect(found.allSatisfy { $0.problem == .unreadable && $0.label == nil })
    }

    @Test(arguments: ["x; rm -rf ~", "../x", "a b", "", "$(id)", "a\nb", "é", String(repeating: "a", count: 256)])
    func rejectsUnsafeLabels(_ label: String) throws {
        #expect(!StartupInventory.isValidLabel(label))
        let found = try item(["Label": label])
        #expect(found.problem == .invalidLabel)
        #expect(found.label == nil)
    }

    @Test(arguments: ["homebrew.mxcl.postgresql@15", "Pluely", "postgresql-14", "com.adobe.GC.Scheduler-1.0"])
    func acceptsOrdinaryLabels(_ label: String) {
        #expect(StartupInventory.isValidLabel(label))
    }

    @Test func appleItemsAreHidden() throws {
        let fixture = try FixtureHome()
        try plist("a.plist", ["Label": "com.apple.x"], in: fixture.home)
        try plist("b.plist", ["Label": "COM.Apple.x"], in: fixture.home)
        #expect(items(fixture).isEmpty)
    }

    @Test func findsTheOutermostApp() throws {
        let found = try item(["Label": "z.u", "ProgramArguments": ["/Applications/Z.app/Contents/Library/U.app/Contents/MacOS/U", "-x"]])
        #expect(found.appURL?.path == "/Applications/Z.app")
        #expect(found.name == "Z")
        #expect(found.program == "/Applications/Z.app/Contents/Library/U.app/Contents/MacOS/U")
    }

    @Test func readsProgramAndDisabled() throws {
        let found = try item(["Label": "z.u", "Program": "/bin/ls", "ProgramArguments": ["other"], "Disabled": true])
        #expect(found.program == "/bin/ls")
        #expect(found.disabledByDefault)
        #expect(found.name == "z.u")
    }

    @Test func missingProgram() throws {
        #expect(try item(["Label": "a", "Program": "/nonexistent/osin/tool"]).programMissing)
        #expect(try !item(["Label": "a", "Program": "/bin/ls"]).programMissing)
        #expect(try !item(["Label": "a", "Program": "tool"]).programMissing)
        #expect(try !item(["Label": "a"]).programMissing)
    }

    @Test func programInAPrivateFolderIsNotMissing() throws {
        let fixture = try FixtureHome()
        let tool = try fixture.file("private/tool")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: tool.deletingLastPathComponent().path)
        #expect(try !item(["Label": "a", "Program": tool.path]).programMissing)
    }

    @Test(arguments: ["com.paloaltonetworks.gp.pangps", "com.cloudflare.warp.updater", "com.vmware.deemd", "Com.VMware.x"])
    func sensitiveVendors(_ label: String) throws {
        #expect(try item(["Label": label]).isSensitive)
    }

    @Test func ordinaryVendorsAreNotSensitive() throws {
        #expect(try !item(["Label": "us.zoom.updater"]).isSensitive)
    }

    @Test func findsLoginHelpersInsideApps() throws {
        let fixture = try FixtureHome()
        try fixture.file("Applications/A.app/Contents/Library/LoginItems/H.app/Contents/Info.plist", in: fixture.outside)
        try fixture.file("Applications/B.app/Contents/Info.plist", in: fixture.outside)
        let helpers = StartupInventory.loginHelpers(home: fixture.home, system: fixture.outside)
        #expect(helpers.map(\.appName) == ["A"])
        #expect(helpers.first?.url.lastPathComponent == "H.app")
    }
}
