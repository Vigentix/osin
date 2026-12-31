import AppKit
import Foundation
import Observation
import OsinCore

/// The Startup page: launch agents, daemons and login helpers, and turning them off and on.
@MainActor
@Observable
final class StartupModel {
    struct Row: Identifiable {
        let item: StartupItem
        /// Nil when Osin cannot tell.
        let state: StartupState?

        var id: String {
            item.id
        }
    }

    private(set) var rows: [Row] = []
    private(set) var helpers: [LoginHelper] = []
    private(set) var loaded = false
    /// Items being turned off or on.
    private(set) var changing: Set<String> = []
    /// What went wrong with the last change, per item.
    private(set) var messages: [String: String] = [:]
    var query = ""
    @ObservationIgnored private var isDemo = false
    /// Numbers each load, so one that started earlier never replaces newer results.
    @ObservationIgnored private var latestLoad = 0

    func rows(of kind: StartupItem.Kind) -> [Row] {
        rows.filter { row in
            row.item.kind == kind && (query.isEmpty || row.item.name.localizedCaseInsensitiveContains(query)
                || (row.item.label ?? "").localizedCaseInsensitiveContains(query))
        }
    }

    var visibleHelpers: [LoginHelper] {
        helpers.filter { query.isEmpty || $0.appName.localizedCaseInsensitiveContains(query) }
    }

    // MARK: Loading

    /// For the page and its Refresh button: old messages may no longer be true.
    func refresh() async {
        messages = messages.filter { changing.contains($0.key) }
        await load()
    }

    private func load() async {
        guard !isDemo else { return }
        latestLoad += 1
        let number = latestLoad
        let home = FileManager.default.homeDirectoryForCurrentUser
        async let found = Task.detached(priority: .userInitiated) {
            (StartupInventory.items(home: home), StartupInventory.loginHelpers(home: home))
        }.value
        async let session = Self.readDomain(.userAgent)
        async let system = Self.readDomain(.daemon)
        let (items, helpers) = await found
        let domains = await (session: session, system: system)
        guard number == latestLoad else { return }
        rows = items.map { item in
            Row(item: item, state: (item.kind == .daemon ? domains.system : domains.session)?.state(of: item))
        }
        self.helpers = helpers
        loaded = true
    }

    private nonisolated static func readDomain(_ kind: StartupItem.Kind) async -> LaunchdDomain? {
        let command = StartupCommand.printDomain(kind, uid: getuid())
        return await CLILocator.run(command.executable, command.arguments, path: nil).flatMap(LaunchdDomain.init)
    }

    // MARK: Changing

    /// Runs the change (a password prompt for daemons), then trusts only what launchd reports.
    func turn(_ item: StartupItem, on enabled: Bool) async {
        guard !isDemo, !changing.contains(item.id) else { return }
        changing.insert(item.id)
        messages[item.id] = nil
        if enabled {
            // Loading fails while the old job is still stopping.
            for _ in 0 ..< 10 {
                guard await Self.readDomain(item.kind)?.state(of: item) == .off(stillLoaded: true) else { break }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        for command in StartupCommand.turn(item, on: enabled, uid: getuid()) {
            _ = await CLILocator.run(command.executable, command.arguments, path: nil, timeout: item.kind == .daemon ? 300 : 20)
        }
        var change = await Self.result(of: item, turnedOn: enabled)
        // A job may take a few seconds to stop.
        for _ in 0 ..< 10 where change == .stillStopping {
            try? await Task.sleep(for: .milliseconds(500))
            change = await Self.result(of: item, turnedOn: enabled)
        }
        await load()
        messages[item.id] = Self.message(for: change, daemon: item.kind == .daemon)
        changing.remove(item.id)
    }

    private static func message(for change: StartupChange, daemon: Bool) -> String? {
        switch (change, daemon) {
        case (.done, _): nil
        case (.stillStopping, true): String(localized: "Off from the next restart, but it has not stopped yet.")
        case (.stillStopping, false): String(localized: "Off from the next login, but it has not stopped yet.")
        case (.onButNotLoaded, true): String(localized: "On from the next restart, but macOS could not start it now.")
        case (.onButNotLoaded, false): String(localized: "On from the next login, but macOS could not start it now.")
        case (.nothingChanged, _): String(localized: "Nothing changed. The request was cancelled or macOS refused it.")
        case (.unknown, _): String(localized: "Osin could not check whether this worked.")
        }
    }

    private nonisolated static func result(of item: StartupItem, turnedOn: Bool) async -> StartupChange {
        await StartupChange(turnedOn: turnedOn, state: readDomain(item.kind)?.state(of: item))
    }

    static func openLoginItemsSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    #if DEBUG
        func loadDemo() {
            isDemo = true
            func row(
                _ name: String, _ label: String, _ kind: StartupItem.Kind, _ state: StartupState?, missing: Bool = false,
                sensitive: Bool = false, problem: StartupItem.Problem? = nil
            ) -> Row {
                let folder = kind == .userAgent ? NSHomeDirectory() + "/Library/LaunchAgents"
                    : kind == .sharedAgent ? "/Library/LaunchAgents" : "/Library/LaunchDaemons"
                return Row(item: StartupItem(
                    url: URL(fileURLWithPath: "\(folder)/\(label).plist"), kind: kind, label: problem == nil ? label : nil, name: name,
                    programMissing: missing, isSensitive: sensitive, problem: problem
                ), state: state)
            }
            rows = [
                row("Notes Sync", "com.example.notes.sync", .userAgent, .running(pid: 812)),
                row("Old Player", "com.example.oldplayer.helper", .userAgent, .waiting, missing: true),
                row("Meeting Updater", "com.example.meeting.updater", .sharedAgent, .off(stillLoaded: false)),
                row("Database", "com.example.database", .daemon, .running(pid: 340)),
                row("Work VPN", "com.example.vpn.daemon", .daemon, .running(pid: 351), sensitive: true),
                row("com.example.private", "com.example.private", .daemon, nil, problem: .unreadable)
            ]
            helpers = [LoginHelper(
                url: URL(fileURLWithPath: "/Applications/Timer.app/Contents/Library/LoginItems/TimerHelper.app"),
                appURL: URL(fileURLWithPath: "/Applications/Timer.app"), appName: "Timer"
            )]
            loaded = true
        }
    #endif
}
