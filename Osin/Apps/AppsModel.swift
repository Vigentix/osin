import AppKit
import Foundation
import Observation
import OsinCore

/// What uninstalling one app did.
struct UninstallOutcome {
    var app: TrashedItem?
    var appFailure: CleanupFailure?
    var leftovers = CleanupOutcome()
    /// Another copy of the app is still installed, so its data was kept.
    var otherCopy: URL?

    var movedBytes: UInt64 {
        (app?.bytes ?? 0) + leftovers.trashedBytes
    }
}

/// The Apps page: installed apps, the selected app's leftovers, and uninstalling (everything to the Trash).
@MainActor
@Observable
final class AppsModel {
    private(set) var apps: [InstalledApp] = []
    private(set) var isLoading = false
    private(set) var loaded = false
    var query = ""
    var unusedOnly = false
    var selectedID: String?
    /// Leftovers per app path, found when the app is selected.
    private(set) var leftovers: [String: [AppLeftover]] = [:]
    private(set) var loadingLeftovers: Set<String> = []
    /// Apps whose containers were looked at (macOS may ask once without Full Disk Access).
    private(set) var containersIncluded: Set<String> = []
    /// Leftover paths the user unticked (name matches start unticked).
    var excluded: Set<String> = []
    /// Bundle names (`Slack.app`) of running apps.
    private(set) var running: Set<String> = []
    private(set) var isUninstalling = false
    private(set) var outcome: (appID: String, result: UninstallOutcome)?
    /// A dropped item that is not an app Osin can uninstall.
    private(set) var dropError: String?

    /// Set by the app delegate: `ScanCoordinator.uninstall`.
    /// The `Bool` asks Finder to move the app (when macOS did not let Osin).
    @ObservationIgnored var uninstaller: ((InstalledApp, [AppLeftover], Bool) async -> UninstallOutcome)?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    static let unusedDays: Double = 90

    var visibleApps: [InstalledApp] {
        let cutoff = Date().addingTimeInterval(-Self.unusedDays * 86400)
        return apps.filter { app in
            (query.isEmpty || app.name.localizedCaseInsensitiveContains(query))
                && (!unusedOnly || (app.lastUsed.map { $0 < cutoff } ?? false))
        }
    }

    var selected: InstalledApp? {
        apps.first { $0.id == selectedID }
    }

    func isRunning(_ app: InstalledApp) -> Bool {
        running.contains(app.url.lastPathComponent)
    }

    /// Leftovers that will go with the app: in home and ticked.
    func chosenLeftovers(for app: InstalledApp) -> [AppLeftover] {
        (leftovers[app.id] ?? []).filter { !$0.isSystem && !excluded.contains($0.id) }
    }

    func totalBytes(for app: InstalledApp) -> UInt64 {
        app.bytes + chosenLeftovers(for: app).reduce(0) { $0 + $1.bytes }
    }

    // MARK: Loading

    func load() async {
        guard !isLoading else { return }
        isLoading = true
        startWatchingApps()
        let apps = await Task.detached(priority: .userInitiated) { AppInventory.scan() }.value
        self.apps = apps
        isLoading = false
        loaded = true
        if selectedID == nil || !apps.contains(where: { $0.id == selectedID }) {
            selectedID = apps.first?.id
        }
        if let selected {
            await loadLeftovers(for: selected)
        }
    }

    func select(_ app: InstalledApp) {
        selectedID = app.id
        Task { await loadLeftovers(for: app) }
    }

    /// Finds the app's leftovers; containers only with Full Disk Access or when asked for.
    func loadLeftovers(for app: InstalledApp, askForContainers: Bool = false) async {
        let containers = askForContainers || FullDiskAccess.isGranted() || containersIncluded.contains(app.id)
        guard leftovers[app.id] == nil || askForContainers, !loadingLeftovers.contains(app.id) else { return }
        loadingLeftovers.insert(app.id)
        let (bundleID, name) = (app.bundleID, app.name)
        let found = await Task.detached(priority: .userInitiated) {
            AppLeftovers.find(bundleID: bundleID, name: name, includeContainers: containers)
        }.value
        if containers {
            containersIncluded.insert(app.id)
        }
        // Name and related matches are likely but not certain: the user ticks them.
        for leftover in found where leftover.match != .bundleID {
            excluded.insert(leftover.id)
        }
        leftovers[app.id] = found
        loadingLeftovers.remove(app.id)
    }

    /// An app dropped on the page: selected if it is in the list, added if it can be uninstalled.
    func add(_ url: URL) {
        dropError = nil
        let url = url.standardizedFileURL
        // Read again even when listed: the app may have been updated since.
        Task {
            let app = await Task.detached { AppInventory.read(url) }.value
            guard let app else {
                dropError = String(localized: "Osin can only uninstall apps in Applications. Apple's apps stay.")
                return
            }
            forget(app)
            apps.removeAll { $0.id == app.id }
            apps.append(app)
            apps.sort { $0.bytes > $1.bytes }
            select(app)
        }
    }

    #if DEBUG
        func loadDemo() {
            let day: TimeInterval = 86400
            let now = Date()
            func app(
                _ name: String,
                _ id: String,
                _ gigabytes: Double,
                _ days: Double?,
                _ source: InstalledApp.Source = .other
            ) -> InstalledApp {
                InstalledApp(
                    url: URL(fileURLWithPath: "/Applications/\(name).app"), name: name, bundleID: id, version: "4.2.1",
                    bytes: UInt64(gigabytes * 1e9), lastUsed: days.map { now.addingTimeInterval(-$0 * day) }, source: source, identity: nil
                )
            }
            apps = [
                app("Blender", "org.blenderfoundation.blender", 1.21, 140),
                app("Google Chrome", "com.google.Chrome", 1.57, 0.1),
                app("Spotify", "com.spotify.client", 0.42, 3, .homebrew(cask: "spotify")),
                app("Zoom", "us.zoom.xos", 0.35, 200),
                app("TablePlus", "com.tinyapp.TablePlus", 0.21, 95),
                app("Rectangle", "com.knollsoft.Rectangle", 0.02, 0.5, .appStore)
            ].sorted { $0.bytes > $1.bytes }
            guard let selected = apps.first(where: { $0.name == "Blender" }) else { return }
            selectedID = selected.id
            let library = NSHomeDirectory() + "/Library/"
            func leftover(
                _ path: String,
                _ megabytes: Double,
                _ kind: AppLeftover.Kind,
                _ match: AppLeftover.Match = .bundleID
            ) -> AppLeftover {
                AppLeftover(
                    url: URL(fileURLWithPath: library + path),
                    bytes: UInt64(megabytes * 1e6),
                    kind: kind,
                    match: match,
                    identity: nil
                )
            }
            leftovers[selected.id] = [
                leftover("Application Support/Blender", 812, .appSupport, .name),
                leftover("Caches/org.blenderfoundation.blender", 96, .caches),
                leftover("Saved Application State/org.blenderfoundation.blender.savedState", 0.4, .savedState),
                leftover("Preferences/org.blenderfoundation.blender.plist", 0.01, .preferences)
            ]
            containersIncluded.insert(selected.id)
            excluded.insert(NSHomeDirectory() + "/Library/Application Support/Blender")
            loaded = true
        }
    #endif

    // MARK: Running apps

    private func startWatchingApps() {
        refreshRunning()
        guard observers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        observers = [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification].map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshRunning() }
            }
        }
    }

    private func refreshRunning() {
        running = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.lastPathComponent })
            .union(AppActivity.runningAppNames())
    }

    /// Asks the app to quit (it may ask to save first).
    func quit(_ app: InstalledApp) {
        for running in NSWorkspace.shared.runningApplications where running.bundleURL?.standardizedFileURL == app.url {
            running.terminate()
        }
    }

    // MARK: Uninstalling

    func uninstall(_ app: InstalledApp, useFinder: Bool = false) async {
        guard let uninstaller, !isUninstalling else { return }
        isUninstalling = true
        let result = await uninstaller(app, chosenLeftovers(for: app), useFinder)
        isUninstalling = false
        outcome = (app.id, result)
        if result.app != nil {
            forget(app)
            apps.removeAll { $0.id == app.id }
            if selectedID == app.id {
                selectedID = nil
            }
        } else {
            // Look again (files may have changed) but keep what the user unticked.
            leftovers[app.id] = nil
            await loadLeftovers(for: app)
        }
    }

    /// Drops what was found for an app (its files changed or it is gone).
    private func forget(_ app: InstalledApp) {
        for leftover in leftovers[app.id] ?? [] {
            excluded.remove(leftover.id)
        }
        leftovers[app.id] = nil
        containersIncluded.remove(app.id)
    }

    func dismissOutcome() {
        outcome = nil
    }

    static func openAppManagementSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AppBundles") {
            NSWorkspace.shared.open(url)
        }
    }
}
