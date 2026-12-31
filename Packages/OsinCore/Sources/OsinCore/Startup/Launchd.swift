import Foundation

public enum StartupState: Sendable, Equatable {
    case running(pid: Int32)
    /// Loaded, and started when its schedule or an event asks for it.
    case waiting
    /// On, but not loaded in this session.
    case notLoaded
    /// Turned off. It may still be loaded until it stops or the next login.
    case off(stillLoaded: Bool)
}

/// What launchd knows about one domain, from `launchctl print <domain>` (no administrator needed).
public struct LaunchdDomain: Sendable, Equatable {
    /// Loaded services; the process ID is nil when not running.
    private var loaded: [String: Int32?] = [:]
    /// Explicit settings: true means disabled.
    private var overrides: [String: Bool] = [:]

    public init?(printOutput: String) {
        var section: Substring?
        var foundServices = false
        for line in printOutput.split(separator: "\n") {
            if line == "\tservices = {" || line == "\tdisabled services = {" {
                section = line
                foundServices = foundServices || line == "\tservices = {"
            } else if line == "\t}" {
                section = nil
            } else if section == "\tservices = {" {
                // `  540      - <tab>com.example.label`
                let fields = line.split(whereSeparator: \.isWhitespace)
                guard fields.count >= 3, let pid = Int32(fields[0]), let label = fields.last else { continue }
                loaded[String(label)] = .some(pid > 0 ? pid : nil)
            } else if section != nil {
                // `"com.example.label" => disabled`
                let parts = line.components(separatedBy: "\" => ")
                guard parts.count == 2, let quote = parts[0].firstIndex(of: "\"") else { continue }
                overrides[String(parts[0][parts[0].index(after: quote)...])] = parts[1] == "disabled"
            }
        }
        guard foundServices else { return nil }
    }

    /// Nil when the item has no label Osin can use.
    public func state(of item: StartupItem) -> StartupState? {
        guard let label = item.label else { return nil }
        let service = loaded[label]
        if overrides[label] ?? item.disabledByDefault {
            return .off(stillLoaded: service != nil)
        }
        guard let service else { return .notLoaded }
        return service.map { .running(pid: $0) } ?? .waiting
    }
}

/// A command that reads or changes launchd's settings. Files are never written, moved or deleted.
public struct StartupCommand: Sendable, Equatable {
    public let executable: URL
    public let arguments: [String]

    public static func printDomain(_ kind: StartupItem.Kind, uid: uid_t) -> StartupCommand {
        launchctl(["print", domain(kind, uid: uid)])
    }

    /// Commands to run in order; empty when the item has no valid label.
    /// Off: stays off at the next login, and stops now. On: allowed again, and loaded now.
    public static func turn(_ item: StartupItem, on enabled: Bool, uid: uid_t) -> [StartupCommand] {
        guard let label = item.label, StartupInventory.isValidLabel(label) else { return [] }
        let domain = domain(item.kind, uid: uid)
        let service = "\(domain)/\(label)"
        if item.kind == .daemon {
            return [asAdministrator(on: enabled, service: service, path: item.url.path)]
        }
        return [
            launchctl([enabled ? "enable" : "disable", service]),
            launchctl(enabled ? ["bootstrap", domain, item.url.path] : ["bootout", service])
        ]
    }

    private static func domain(_ kind: StartupItem.Kind, uid: uid_t) -> String {
        kind == .daemon ? "system" : "gui/\(uid)"
    }

    private static func launchctl(_ arguments: [String]) -> StartupCommand {
        StartupCommand(executable: URL(fileURLWithPath: "/bin/launchctl"), arguments: arguments)
    }

    /// Both steps behind one password prompt. The service and path are arguments, quoted for the shell by
    /// AppleScript, never script text.
    private static func asAdministrator(on enabled: Bool, service: String, path: String) -> StartupCommand {
        let shell = enabled
            ? #""/bin/launchctl enable " & quoted form of (item 1 of argv) & "; /bin/launchctl bootstrap system " & quoted form of (item 2 of argv)"#
            : #""/bin/launchctl disable " & quoted form of (item 1 of argv) & "; /bin/launchctl bootout " & quoted form of (item 1 of argv)"#
        let script = ["on run argv", "do shell script \(shell) with administrator privileges", "end run"]
        return StartupCommand(
            executable: URL(fileURLWithPath: "/usr/bin/osascript"),
            arguments: script.flatMap { ["-e", $0] } + ["--", service, path]
        )
    }
}

/// What a change did, judged from the state launchd reports afterwards rather than from exit codes.
public enum StartupChange: Sendable, Equatable {
    case done
    /// Off, but the job has not stopped yet.
    case stillStopping
    /// On again, but launchd did not load it now.
    case onButNotLoaded
    /// Cancelled at the password prompt, or refused by macOS.
    case nothingChanged
    case unknown

    public init(turnedOn: Bool, state: StartupState?) {
        self = switch state {
        case nil: .unknown
        case .off(stillLoaded: true) where !turnedOn: .stillStopping
        case .off: turnedOn ? .nothingChanged : .done
        case .notLoaded where turnedOn: .onButNotLoaded
        default: turnedOn ? .done : .nothingChanged
        }
    }
}
