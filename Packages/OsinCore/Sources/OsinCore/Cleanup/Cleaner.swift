import Darwin
import Foundation

/// Where trashed items go. The live implementation uses the Finder Trash; tests use a fixture folder.
public protocol TrashMover: Sendable {
    /// Moves `url` to the Trash and returns its new location.
    func moveToTrash(_ url: URL) throws -> URL
}

public struct SystemTrash: TrashMover {
    public init() {}

    public func moveToTrash(_ url: URL) throws -> URL {
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        guard let result else { throw CocoaError(.fileWriteUnknown) }
        return result as URL
    }
}

public struct CleanupSelection: Sendable {
    public let rule: CleanupRule
    public let items: [ScanItem]

    public init(rule: CleanupRule, items: [ScanItem]) {
        self.rule = rule
        self.items = items
    }
}

public struct TrashedItem: Sendable, Codable, Hashable {
    public let originalURL: URL
    public let trashURL: URL
    public let bytes: UInt64
    public let ruleID: String
    /// The item as it sits in the Trash. Restore refuses anything else at `trashURL`.
    public let identity: FileIdentity?

    public init(originalURL: URL, trashURL: URL, bytes: UInt64, ruleID: String, identity: FileIdentity? = nil) {
        self.originalURL = originalURL
        self.trashURL = trashURL
        self.bytes = bytes
        self.ruleID = ruleID
        self.identity = identity
    }
}

public struct CleanupFailure: Sendable, Identifiable {
    /// Why an item was not cleaned or restored. The app shows a localized sentence per kind.
    public enum Kind: Sendable, Equatable {
        case deleteNotAllowed
        case symbolicLink
        case throughSymbolicLink
        case outsideHome
        case protectedLocation
        /// Something else now has the scanned path (replaced or recreated since the scan).
        case changedSinceScan
        /// The item no longer meets the rule's minimum age.
        case usedRecently
        /// Part of the item could not be read, so its age could not be confirmed.
        case couldNotCheckAge
        /// The cleanup log cannot be written, so nothing is removed.
        case logUnavailable
        /// Restore: something already exists at the original location.
        case originalExists
        /// Restore: the item in the Trash is not the one Osin put there (or was never recorded).
        case notTheTrashedItem
        /// The file Tidy sorted is no longer where Osin put it.
        case notTheMovedItem
        /// The file Tidy sorted was edited or replaced since; saving often replaces a file.
        case changedSinceMove
        /// The app that owns the item is running (its display name); close it and clean again.
        case appRunning(String)
        /// A leftover's app was installed again since the scan.
        case appInstalled
        /// macOS refused to move an app: Osin needs App Management permission (Privacy & Security).
        case appManagementNeeded
        /// Not an app in an app folder, or Apple's own, or Osin.
        case notAnApp
        /// An error from the system, with its message.
        case system(String)
    }

    public var id: String {
        url.path
    }

    public let url: URL
    public let kind: Kind

    /// English description, for logs and tests.
    public var reason: String {
        switch kind {
        case .deleteNotAllowed: "Rule is not allowed to delete permanently."
        case .symbolicLink: "Item is a symbolic link."
        case .throughSymbolicLink: "Path goes through a symbolic link."
        case .outsideHome: "Item is outside your home folder."
        case .protectedLocation: "Item is in a protected location."
        case .changedSinceScan: "Item changed since the scan."
        case .usedRecently: "Item was used recently."
        case .couldNotCheckAge: "Part of the item could not be read, so its age could not be confirmed."
        case .logUnavailable: "The cleanup log cannot be written, so nothing was removed."
        case .originalExists: "Something already exists at the original location."
        case .notTheTrashedItem: "The item in the Trash is not the one Osin moved there."
        case .notTheMovedItem: "The file is no longer where Osin put it."
        case .changedSinceMove: "The file changed since Osin moved it."
        case let .appRunning(app): "\(app) is running."
        case .appInstalled: "The app it belongs to is installed again."
        case .appManagementNeeded: "macOS needs App Management permission to remove apps."
        case .notAnApp: "Item is not an app Osin can uninstall."
        case let .system(message): message
        }
    }

    public init(url: URL, kind: Kind) {
        self.url = url
        self.kind = kind
    }

    public init(url: URL, reason: String) {
        self.init(url: url, kind: .system(reason))
    }
}

public struct CleanupOutcome: Sendable {
    /// Space reclaimed immediately (deleted items and built-in actions).
    public var freedBytes: UInt64 = 0
    /// Space moved to the Trash: restorable, reclaimed only when the Trash is emptied.
    public var trashedBytes: UInt64 = 0
    public var trashed: [TrashedItem] = []
    public var failures: [CleanupFailure] = []
    /// `proceed` said no: this item and the ones after it were left untouched.
    public var stopped = false

    public init() {}
}

/// Performs cleanups chosen from a scan report.
///
/// Every item is re-checked at the moment of action, so anything that changed since the scan
/// (became a symlink, moved outside home, entered a protected folder) is refused. `delete` is only
/// honoured for safe, regenerable rules; everything else goes to the Trash (ADR 0003).
public actor Cleaner {
    private let home: URL
    private let protected: ProtectedPaths
    private let trash: TrashMover
    private let log: CleanupLog
    private let runningApps: @Sendable () -> Set<String>
    private let projectRoots: @Sendable () -> [URL]
    /// The root of `/Applications` and `/Library` (a fixture folder in tests).
    private let system: URL

    public init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        trash: TrashMover = SystemTrash(),
        log: CleanupLog,
        runningApps: @escaping @Sendable () -> Set<String> = AppActivity.runningAppNames,
        projectRoots: @escaping @Sendable () -> [URL] = { [] },
        system: URL = URL(fileURLWithPath: "/")
    ) {
        self.projectRoots = projectRoots
        self.system = system.standardizedFileURL
        let resolved = home.resolvingSymlinksInPath().standardizedFileURL
        self.home = resolved
        protected = ProtectedPaths(home: resolved)
        self.trash = trash
        self.log = log
        self.runningApps = runningApps
    }

    /// `proceed` is asked right before each removal, after the item's checks (which can take a while
    /// for large folders); when it returns false, cleaning stops and `stopped` is set.
    public func clean(_ selections: [CleanupSelection], proceed: @Sendable () -> Bool = { true }) -> CleanupOutcome {
        var outcome = CleanupOutcome()
        guard log.isWritable() else {
            outcome.failures = selections.flatMap { $0.items.map { CleanupFailure(url: $0.url, kind: .logUnavailable) } }
            return outcome
        }
        let apps = RunningApps(read: runningApps)
        for selection in selections {
            let rule = selection.rule
            let cutoff = rule.minAgeDays.map { Date().addingTimeInterval(-Double($0) * 86400) }
            let coldCutoff = rule.find?.coldDays.map { Date().addingTimeInterval(-Double($0) * 86400) }
            // Toolchain usage is worked out again: a default or pin may have changed since the scan.
            let inUse = rule.special == .unusedToolchains
                ? ToolchainUsage.keptPaths(home: home, projectRoots: ProjectRoots.all(home: home, extra: projectRoots())) : []
            // Apps installed now: a leftover whose app came back is kept.
            let installed = rule.special == .uninstalledApps ? AppInventory.installedBundleIDs(home: home, system: system) : []
            let context = Context(rule: rule, cutoff: cutoff, coldCutoff: coldCutoff, inUse: inUse, apps: apps, installed: installed)
            for item in selection.items {
                switch verdict(item, context) {
                case .ok: break
                case .missing: continue
                case let .refused(kind):
                    outcome.failures.append(CleanupFailure(url: item.url, kind: kind))
                    continue
                }
                guard proceed() else {
                    outcome.stopped = true
                    return outcome
                }
                do {
                    switch rule.action {
                    case .delete:
                        try FileManager.default.removeItem(at: item.url)
                        outcome.freedBytes += item.bytes
                        try? log.append(.init(ruleID: rule.id, action: "delete", path: item.url.path, bytes: item.bytes))
                    case .trash:
                        let destination = try trash.moveToTrash(item.url)
                        let identity = FileIdentity(path: destination.path)
                        outcome.trashedBytes += item.bytes
                        outcome.trashed.append(TrashedItem(
                            originalURL: item.url,
                            trashURL: destination,
                            bytes: item.bytes,
                            ruleID: rule.id,
                            identity: identity
                        ))
                        try? log.append(.init(
                            ruleID: rule.id,
                            action: "trash",
                            path: item.url.path,
                            bytes: item.bytes,
                            trashPath: destination.path,
                            identity: identity
                        ))
                    }
                } catch {
                    outcome.failures.append(CleanupFailure(url: item.url, kind: .system(error.localizedDescription)))
                }
            }
        }
        return outcome
    }

    /// The rule recorded for uninstalled app bundles; restoring them goes back to the app folders.
    public static let uninstallRuleID = "apps.uninstall"

    /// Why `app` may not be uninstalled now, or nil: still the listed bundle (ID and file identity), in
    /// an app folder, reached without links, not Apple's or Osin, and not running.
    public func appProblem(_ app: InstalledApp) -> CleanupFailure.Kind? {
        // Nothing moves unless History can record it.
        guard log.isWritable() else { return .logUnavailable }
        let url = app.url.standardizedFileURL
        // The slow check first, so the path checks run right before the move.
        if runningApps().contains(url.lastPathComponent) {
            return .appRunning(url.deletingPathExtension().lastPathComponent)
        }
        return appPathProblem(app)
    }

    private func appPathProblem(_ app: InstalledApp) -> CleanupFailure.Kind? {
        let url = app.url.standardizedFileURL
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return .changedSinceScan }
        guard info.st_mode & S_IFMT == S_IFDIR else { return .symbolicLink }
        let bundleID = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist"))?["CFBundleIdentifier"] as? String
        guard bundleID == app.bundleID, AppFolders.isUninstallable(url, bundleID: bundleID, home: home, system: system),
              Self.hasNoLinks(url.deletingLastPathComponent())
        else { return .notAnApp }
        guard let identity = app.identity, FileIdentity(path: url.path) == identity else { return .changedSinceScan }
        return nil
    }

    /// Every folder from `/` down to `url` is a real folder (not a link). macOS's own `/var`, `/tmp` and
    /// `/etc` links into `/private` are allowed (root-owned; URLs drop the `/private` part).
    static func hasNoLinks(_ url: URL) -> Bool {
        var current = URL(fileURLWithPath: "/")
        for (index, component) in url.standardizedFileURL.pathComponents.dropFirst().enumerated() {
            current.appendPathComponent(component)
            if index == 0, ["var", "tmp", "etc"].contains(component),
               (try? FileManager.default.destinationOfSymbolicLink(atPath: current.path)) == "private/\(component)"
            {
                continue
            }
            var info = stat()
            guard lstat(current.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return false }
        }
        return true
    }

    /// Moves an app bundle to the Trash after `appProblem`, with the path checks repeated just before.
    public func trashApp(_ app: InstalledApp) -> Result<TrashedItem, CleanupFailure> {
        let url = app.url.standardizedFileURL
        guard log.isWritable() else { return .failure(CleanupFailure(url: url, kind: .logUnavailable)) }
        if let problem = appProblem(app) ?? appPathProblem(app) {
            return .failure(CleanupFailure(url: url, kind: problem))
        }
        do {
            let destination = try trash.moveToTrash(url)
            return .success(recordTrashedApp(app, at: destination))
        } catch let error as CocoaError where error.code == .fileWriteNoPermission {
            return .failure(CleanupFailure(url: url, kind: .appManagementNeeded))
        } catch {
            return .failure(CleanupFailure(url: url, kind: .system(error.localizedDescription)))
        }
    }

    /// Logs an app that went to the Trash (also when Finder moved it), so History can put it back.
    @discardableResult
    public func recordTrashedApp(_ app: InstalledApp, at destination: URL) -> TrashedItem {
        let trashed = TrashedItem(
            originalURL: app.url.standardizedFileURL, trashURL: destination, bytes: app.bytes, ruleID: Self.uninstallRuleID,
            identity: FileIdentity(path: destination.path)
        )
        try? log.append(.init(
            ruleID: Self.uninstallRuleID, action: "trash", path: trashed.originalURL.path, bytes: app.bytes,
            trashPath: destination.path, identity: trashed.identity
        ))
        return trashed
    }

    /// Moves trashed items back. Never overwrites something that now exists at the original path, and
    /// only moves the exact item Osin trashed: the Trash reuses names once earlier items are gone.
    public func undo(_ items: [TrashedItem]) -> [CleanupFailure] {
        var failures: [CleanupFailure] = []
        for item in items {
            guard let identity = item.identity, FileIdentity(path: item.trashURL.path) == identity else {
                failures.append(CleanupFailure(url: item.originalURL, kind: .notTheTrashedItem))
                continue
            }
            if let problem = destinationProblem(item.originalURL, ruleID: item.ruleID) {
                failures.append(CleanupFailure(url: item.originalURL, kind: problem))
                continue
            }
            var info = stat()
            if lstat(item.originalURL.path, &info) == 0 {
                failures.append(CleanupFailure(url: item.originalURL, kind: .originalExists))
                continue
            }
            do {
                try FileManager.default.createDirectory(at: item.originalURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: item.trashURL, to: item.originalURL)
                try? log.append(.init(
                    ruleID: item.ruleID,
                    action: "restore",
                    path: item.originalURL.path,
                    bytes: item.bytes,
                    trashPath: item.trashURL.path,
                    identity: identity
                ))
            } catch {
                failures.append(CleanupFailure(url: item.originalURL, kind: .system(error.localizedDescription)))
            }
        }
        return failures
    }

    /// Permanently removes everything in `~/.Trash`, one item at a time. An item that cannot be
    /// removed (locked, owned by root) is reported and the rest still go; each removal is logged
    /// with the size measured right before it.
    public func emptyTrash() -> (freedBytes: UInt64, failures: [CleanupFailure]) {
        let trashURL = EmptyTrash.trashURL(home: home)
        var freed: UInt64 = 0
        var failures: [CleanupFailure] = []
        guard log.isWritable() else {
            return (0, [CleanupFailure(url: trashURL, kind: .logUnavailable)])
        }
        // The Trash must be a real folder: listing a linked one would delete another folder's contents.
        var info = stat()
        guard lstat(trashURL.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            return (0, [CleanupFailure(url: trashURL, kind: .symbolicLink)])
        }
        let contents: [URL]
        do {
            contents = try FileManager.default.contentsOfDirectory(at: trashURL, includingPropertiesForKeys: nil)
        } catch {
            return (0, [CleanupFailure(url: trashURL, kind: .system(error.localizedDescription))])
        }
        for item in contents.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let bytes = (try? DiskUsage.allocatedSize(of: item)) ?? 0
            do {
                try FileManager.default.removeItem(at: item)
                freed += bytes
                try? log.append(.init(ruleID: "builtin.empty-trash", action: "builtin:empty-trash", path: item.path, bytes: bytes))
            } catch {
                failures.append(CleanupFailure(url: item, kind: .system(error.localizedDescription)))
            }
        }
        return (freed, failures)
    }

    /// Records a built-in action that the caller performed.
    public func record(builtin kind: String, bytes: UInt64) {
        try? log.append(.init(ruleID: "builtin.\(kind)", action: "builtin:\(kind)", path: "", bytes: bytes))
    }

    // MARK: - Time-of-use checks

    /// Where a restore would write must be inside home, outside protected locations, and reached
    /// without links: a parent swapped for a symlink would redirect the restore elsewhere.
    private func destinationProblem(_ url: URL, ruleID: String) -> CleanupFailure.Kind? {
        let path = url.standardizedFileURL.path
        var root = home
        // An uninstalled app goes back to its app folder (`/Applications` is outside home).
        if ruleID == Self.uninstallRuleID {
            guard url.pathExtension == "app",
                  let appRoot = AppFolders.roots(home: home, system: system)
                      .first(where: { path.hasPrefix($0.standardizedFileURL.path + "/") }),
                  (1 ... 2).contains(path.dropFirst(appRoot.standardizedFileURL.path.count + 1).split(separator: "/").count)
            else { return .notAnApp }
            // The app folder itself and everything above it must be real folders, not links elsewhere.
            guard Self.hasNoLinks(appRoot) else { return .throughSymbolicLink }
            root = appRoot.standardizedFileURL
        } else {
            guard path.hasPrefix(home.path + "/") else { return .outsideHome }
            guard !protected.denies(URL(fileURLWithPath: path)) else { return .protectedLocation }
        }
        var current = root
        for component in path.dropFirst(root.path.count + 1).split(separator: "/").dropLast() {
            current.appendPathComponent(String(component))
            var info = stat()
            guard lstat(current.path, &info) == 0 else { break } // missing parents are created as real folders
            if info.st_mode & S_IFMT == S_IFLNK {
                return .throughSymbolicLink
            }
        }
        return nil
    }

    private enum Check {
        case ok
        case missing
        case refused(CleanupFailure.Kind)
    }

    /// What one selection's checks need.
    private struct Context {
        let rule: CleanupRule
        let cutoff: Date?
        let coldCutoff: Date?
        let inUse: Set<String>
        let apps: RunningApps
        let installed: Set<String>
    }

    /// Every check an item must pass, cheapest first and the path checks last of all, just before removal.
    private func verdict(_ item: ScanItem, _ context: Context) -> Check {
        let rule = context.rule
        if rule.action == .delete, rule.tier != .safe || !rule.regenerable {
            return .refused(.deleteNotAllowed)
        }
        let first = check(item, cutoff: context.cutoff)
        guard case .ok = first else { return first }
        if let kind = appRefusal(item, rule: rule, installed: context.installed)
            ?? ruleRefusal(item, rule: rule, inUse: context.inUse, coldCutoff: context.coldCutoff)
        {
            return .refused(kind)
        }
        // The checks above can take minutes: the app still closed, and the path checks again.
        return finalCheck(item, rule: rule, apps: context.apps)
    }

    /// The last checks before removing: the owning app is closed (fresh process list), and the path
    /// is still the scanned item with no links, inside home and not protected.
    private func finalCheck(_ item: ScanItem, rule: CleanupRule, apps: RunningApps) -> Check {
        if let app = rule.closedApps(for: item.url, home: home).first(where: { apps.isRunning($0.app) }) {
            return .refused(.appRunning(app.displayName))
        }
        return check(item, cutoff: nil)
    }

    /// App leftovers: still an orphan, or (when uninstalling) still an entry of a Library folder.
    private func appRefusal(_ item: ScanItem, rule: CleanupRule, installed: Set<String>) -> CleanupFailure.Kind? {
        switch rule.special {
        case .uninstalledApps:
            guard let id = AppLeftovers.bundleID(fromEntry: item.url.lastPathComponent) else { return .changedSinceScan }
            return AppLeftovers.isOrphaned(id, installed: installed) ? nil : .appInstalled
        case .appLeftovers:
            // `~/Library/<folder>/<entry>` or deeper: never a Library folder itself.
            let library = home.appendingPathComponent("Library").path
            let path = item.url.standardizedFileURL.path
            guard path.hasPrefix(library + "/"), path.dropFirst(library.count + 1).split(separator: "/").count >= 2 else {
                return .protectedLocation
            }
            return nil
        default:
            return nil
        }
    }

    /// Rule-specific reasons to keep an item, checked at the moment of cleaning.
    private func ruleRefusal(_ item: ScanItem, rule: CleanupRule, inUse: Set<String>, coldCutoff: Date?) -> CleanupFailure.Kind? {
        if rule.special == .userSelected, !SpaceScanner.canTrash(item.url, home: home) {
            return .protectedLocation
        }
        if inUse.contains(item.url.standardizedFileURL.path) {
            return .usedRecently
        }
        // A found folder must still be what the rule looks for (`.venv` still holding `pyvenv.cfg`).
        if let find = rule.find, let target = find.targets.first(where: { $0.name == item.url.lastPathComponent }),
           !Scanner.hasMarker(target, at: item.url)
        {
            return .changedSinceScan
        }
        // A cold project that was opened again since the scan is left alone.
        if let coldCutoff, ProjectActivity.isActive(
            project: item.url.deletingLastPathComponent(), target: item.url, within: home, since: coldCutoff
        ) {
            return .usedRecently
        }
        return nil
    }

    private func check(_ item: ScanItem, cutoff: Date?) -> Check {
        let url = item.url
        let path = url.standardizedFileURL.path
        var info = stat()
        guard lstat(path, &info) == 0 else { return .missing }
        if info.st_mode & S_IFMT == S_IFLNK {
            return .refused(.symbolicLink)
        }
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
        guard resolved == path else { return .refused(.throughSymbolicLink) }
        guard path.hasPrefix(home.path + "/") else { return .refused(.outsideHome) }
        guard !protected.denies(URL(fileURLWithPath: path)) else { return .refused(.protectedLocation) }
        // Items must come from a scan, which records what each path referred to.
        guard let identity = item.identity, FileIdentity(path: path) == identity else {
            return .refused(.changedSinceScan)
        }
        if let cutoff {
            guard let usage = try? DiskUsage.measure(url), usage.isComplete else {
                return .refused(.couldNotCheckAge)
            }
            if let newest = usage.newestModification, newest > cutoff {
                return .refused(.usedRecently)
            }
            // Walking a large folder takes time: make sure it is still the same item afterwards.
            guard FileIdentity(path: path) == identity else {
                return .refused(.changedSinceScan)
            }
        }
        return .ok
    }
}

/// The running apps, read fresh for every item that belongs to one.
private struct RunningApps {
    let read: @Sendable () -> Set<String>

    func isRunning(_ app: String) -> Bool {
        read().contains(app)
    }
}

/// So `trashApp` can return `Result<TrashedItem, CleanupFailure>`.
extension CleanupFailure: Error {}
