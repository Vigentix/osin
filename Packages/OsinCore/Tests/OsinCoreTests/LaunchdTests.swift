import Foundation
import Testing
@testable import OsinCore

private func item(
    _ label: String?,
    _ kind: StartupItem.Kind = .userAgent,
    disabledByDefault: Bool = false,
    path: String = "/Library/LaunchAgents/file name.plist"
) -> StartupItem {
    StartupItem(
        url: URL(fileURLWithPath: path), kind: kind, label: label, name: label ?? "x",
        disabledByDefault: disabledByDefault, problem: label == nil ? .invalidLabel : nil
    )
}

/// Tabs and spaces as `launchctl print` writes them.
private let output = """
gui/501 = {
\ttype = login
\tservices = {
\t\t       0      - \tcom.example.waiting
\t\t     540      - \tcom.example.running
\t\t     612   (pe) \tcom.example.stopping
\t}

\tunmanaged processes = {
\t\t     777      - \tcom.example.elsewhere
\t}

\tdisabled services = {
\t\t"com.example.off" => disabled
\t\t"com.example.stopping" => disabled
\t\t"com.example.waiting" => enabled
\t}
}
"""

struct LaunchdDomainTests {
    @Test func readsStates() throws {
        let domain = try #require(LaunchdDomain(printOutput: output))
        #expect(domain.state(of: item("com.example.waiting")) == .waiting)
        #expect(domain.state(of: item("com.example.running")) == .running(pid: 540))
        #expect(domain.state(of: item("com.example.off")) == .off(stillLoaded: false))
        #expect(domain.state(of: item("com.example.stopping")) == .off(stillLoaded: true))
        #expect(domain.state(of: item("com.example.unknown")) == .notLoaded)
        #expect(domain.state(of: item("com.example.elsewhere")) == .notLoaded)
        #expect(domain.state(of: item(nil)) == nil)
    }

    @Test func plistDisabledKeyCountsUntilOverridden() throws {
        let domain = try #require(LaunchdDomain(printOutput: output))
        #expect(domain.state(of: item("com.example.unknown", disabledByDefault: true)) == .off(stillLoaded: false))
        #expect(domain.state(of: item("com.example.waiting", disabledByDefault: true)) == .waiting)
    }

    @Test(arguments: ["", "Bad request."])
    func garbageIsNotADomain(_ text: String) {
        #expect(LaunchdDomain(printOutput: text) == nil)
    }
}

struct StartupCommandTests {
    private func lines(_ item: StartupItem, on enabled: Bool) -> [String] {
        StartupCommand.turn(item, on: enabled, uid: 501).map { ([$0.executable.path] + $0.arguments).joined(separator: " ") }
    }

    @Test func printsTheDomainOfEachKind() {
        #expect(StartupCommand.printDomain(.userAgent, uid: 501).arguments == ["print", "gui/501"])
        #expect(StartupCommand.printDomain(.sharedAgent, uid: 501).arguments == ["print", "gui/501"])
        #expect(StartupCommand.printDomain(.daemon, uid: 501).arguments == ["print", "system"])
    }

    @Test(arguments: [StartupItem.Kind.userAgent, .sharedAgent])
    func agentCommands(_ kind: StartupItem.Kind) {
        let agent = item("com.example.a", kind)
        #expect(lines(agent, on: false) == ["/bin/launchctl disable gui/501/com.example.a", "/bin/launchctl bootout gui/501/com.example.a"])
        #expect(lines(agent, on: true) == [
            "/bin/launchctl enable gui/501/com.example.a", "/bin/launchctl bootstrap gui/501 /Library/LaunchAgents/file name.plist"
        ])
    }

    @Test(arguments: [true, false])
    func daemonsUseOnePrompt(_ enabled: Bool) throws {
        let path = "/Library/LaunchDaemons/it's $(id).plist"
        let commands = StartupCommand.turn(item("com.example.d", .daemon, path: path), on: enabled, uid: 501)
        #expect(commands.count == 1)
        let command = try #require(commands.first)
        #expect(command.executable.path == "/usr/bin/osascript")
        let split = try #require(command.arguments.firstIndex(of: "--"))
        let script = command.arguments[..<split].joined(separator: "\n")
        #expect(Array(command.arguments[(split + 1)...]) == ["system/com.example.d", path])
        #expect(!script.contains("com.example.d") && !script.contains("$(id)"))
        #expect(script.contains("quoted form of"))
        #expect(script.components(separatedBy: "with administrator privileges").count == 2)
        #expect(script.contains(enabled ? "launchctl enable" : "launchctl disable"))
        #expect(script.contains(enabled ? "launchctl bootstrap system" : "launchctl bootout"))
    }

    @Test(arguments: StartupItem.Kind.allCases)
    func noCommandsWithoutALabel(_ kind: StartupItem.Kind) {
        #expect(StartupCommand.turn(item(nil, kind), on: false, uid: 501).isEmpty)
        #expect(StartupCommand.turn(item("x; rm -rf ~", kind), on: false, uid: 501).isEmpty)
    }
}

struct StartupChangeTests {
    @Test func turningOff() {
        #expect(StartupChange(turnedOn: false, state: .off(stillLoaded: false)) == .done)
        #expect(StartupChange(turnedOn: false, state: .off(stillLoaded: true)) == .stillStopping)
        // A cancelled password prompt leaves everything as it was.
        for state in [StartupState.running(pid: 5), .waiting, .notLoaded] {
            #expect(StartupChange(turnedOn: false, state: state) == .nothingChanged)
        }
    }

    @Test func turningOn() {
        for state in [StartupState.running(pid: 5), .waiting] {
            #expect(StartupChange(turnedOn: true, state: state) == .done)
        }
        // Allowed again, but launchd did not load it: the user must hear about it.
        #expect(StartupChange(turnedOn: true, state: .notLoaded) == .onButNotLoaded)
        #expect(StartupChange(turnedOn: true, state: .off(stillLoaded: false)) == .nothingChanged)
        #expect(StartupChange(turnedOn: true, state: .off(stillLoaded: true)) == .nothingChanged)
    }

    @Test(arguments: [true, false])
    func anUnreadableStateIsNotSuccess(_ enabled: Bool) {
        #expect(StartupChange(turnedOn: enabled, state: nil) == .unknown)
    }
}
