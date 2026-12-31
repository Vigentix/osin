import Foundation

/// A launch agent or daemon installed by something other than macOS.
public struct StartupItem: Sendable, Identifiable, Equatable {
    public enum Kind: Sendable, CaseIterable {
        /// `~/Library/LaunchAgents`: runs in this user's session.
        case userAgent
        /// `/Library/LaunchAgents`: runs in every user's session.
        case sharedAgent
        /// `/Library/LaunchDaemons`: runs as the system, before anyone logs in.
        case daemon
    }

    public enum Problem: Sendable, Equatable {
        /// Empty, damaged or readable only by an administrator.
        case unreadable
        /// The label holds characters Osin will not pass to a command.
        case invalidLabel
    }

    public var id: String {
        url.path
    }

    public let url: URL
    public let kind: Kind
    /// What launchd calls the item; often, but not always, the file name. Nil when there is a problem.
    public let label: String?
    public let program: String?
    /// The outermost app the program lives in.
    public let appURL: URL?
    public let name: String
    /// The plist's `Disabled` key, which counts until launchd holds a setting of its own.
    public let disabledByDefault: Bool
    /// The program is certainly gone (not merely out of reach).
    public let programMissing: Bool
    /// From a maker of VPN, security or device management tools.
    public let isSensitive: Bool
    public let problem: Problem?

    public init(
        url: URL, kind: Kind, label: String?, program: String? = nil, appURL: URL? = nil, name: String,
        disabledByDefault: Bool = false, programMissing: Bool = false, isSensitive: Bool = false, problem: Problem? = nil
    ) {
        self.url = url
        self.kind = kind
        self.label = label
        self.program = program
        self.appURL = appURL
        self.name = name
        self.disabledByDefault = disabledByDefault
        self.programMissing = programMissing
        self.isSensitive = isSensitive
        self.problem = problem
    }
}

/// A helper inside an app that the app can register as a login item. Whether it is on is not known.
public struct LoginHelper: Sendable, Identifiable, Equatable {
    public var id: String {
        url.path
    }

    public let url: URL
    public let appURL: URL
    public let appName: String

    public init(url: URL, appURL: URL, appName: String) {
        self.url = url
        self.appURL = appURL
        self.appName = appName
    }
}
