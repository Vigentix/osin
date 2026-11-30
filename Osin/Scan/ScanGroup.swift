import Foundation
import OsinCore

extension ScanCoordinator {
    /// A report row: a rule result or a built-in action.
    struct Group: Identifiable {
        enum Kind {
            case rule(RuleScanResult)
            case simulators(count: Int)
            case emptyTrash
            /// Docker build cache, cleaned with `docker builder prune` on the daemon at `host`.
            case dockerBuildCache(host: String)
            case dockerImages(host: String, [DockerInventory.Image])
            /// Each volume can be left out on its own (they may hold databases).
            case dockerVolumes(host: String, [DockerInventory.Volume])
        }

        let id: String
        let name: String
        let detail: String
        let tier: CleanupTier
        let bytes: UInt64
        let kind: Kind
        let needsAccess: Bool

        /// Removed immediately (deleted or built-in) rather than moved to the Trash.
        var freesImmediately: Bool {
            if case let .rule(result) = kind {
                return result.rule.action == .delete
            }
            return true
        }

        /// Cannot be undone and is not regenerable (Docker's build cache is rebuilt, so it is not).
        var isIrreversible: Bool {
            switch kind {
            case .rule, .dockerBuildCache: false
            case .simulators, .emptyTrash, .dockerImages, .dockerVolumes: true
            }
        }

        var items: [ScanItem] {
            if case let .rule(result) = kind {
                return result.items
            }
            return []
        }

        /// Waiting for an app to be closed.
        var blockedBytes: UInt64 {
            if case let .rule(result) = kind {
                return result.blockedBytes
            }
            return 0
        }

        var blockingApps: [String] {
            if case let .rule(result) = kind {
                return result.blockingApps
            }
            return []
        }

        /// What Clean can remove right now.
        var cleanableBytes: UInt64 {
            bytes - min(bytes, blockedBytes)
        }
    }

    struct Step: Identifiable {
        let id: Int
        let name: String
        var bytes: UInt64?
    }

    static let dockerBuildCacheID = "builtin.docker-build-cache"
    static let dockerImagesID = "builtin.docker-images"
    static let dockerVolumesID = "builtin.docker-volumes"

    static func volumeItemID(_ name: String) -> String {
        "docker-volume:\(name)"
    }

    static func dockerGroups(_ usage: DockerInventory.Usage) -> [Group] {
        var groups: [Group] = []
        if usage.buildCacheBytes > 0 {
            groups.append(Group(
                id: dockerBuildCacheID, name: String(localized: "Docker build cache"),
                detail: String(
                    localized: "Layers kept from earlier image builds. Docker rebuilds them when needed; the next build may be slower."
                ),
                tier: .safe, bytes: usage.buildCacheBytes, kind: .dockerBuildCache(host: usage.host), needsAccess: false
            ))
        }
        let imageBytes = usage.danglingImages.reduce(UInt64(0)) { $0 + $1.bytes }
        if imageBytes > 0 {
            groups.append(Group(
                id: dockerImagesID, name: String(localized: "Unused Docker images"),
                detail: String(
                    localized: "\(usage.danglingImages.count) untagged images no container uses, usually left over from rebuilds."
                ),
                tier: .review, bytes: imageBytes, kind: .dockerImages(host: usage.host, usage.danglingImages), needsAccess: false
            ))
        }
        let volumeBytes = usage.unusedVolumes.reduce(UInt64(0)) { $0 + $1.bytes }
        if !usage.unusedVolumes.isEmpty {
            groups.append(Group(
                id: dockerVolumesID, name: String(localized: "Unused Docker volumes"),
                detail: String(localized: "Volumes no container uses. They can hold databases or uploads: untick any you still need."),
                tier: .review, bytes: volumeBytes, kind: .dockerVolumes(host: usage.host, usage.unusedVolumes), needsAccess: false
            ))
        }
        return groups
    }

    /// Runs a Docker group's command and logs it. Volumes the user unticked are kept.
    func cleanDocker(_ group: Group, excluded: Set<String>, cleaner: Cleaner) async -> (freed: UInt64, failures: [CleanupFailure]) {
        do {
            switch group.kind {
            case let .dockerBuildCache(host):
                try await DockerInventory.pruneBuildCache(host: host)
                await cleaner.record(builtin: "docker-build-cache", bytes: group.bytes)
                return (group.bytes, [])
            case let .dockerImages(host, images):
                try await DockerInventory.removeImages(images.map(\.id), host: host)
                await cleaner.record(builtin: "docker-images", bytes: group.bytes)
                return (group.bytes, [])
            case let .dockerVolumes(host, volumes):
                let chosen = volumes.filter { !excluded.contains(Self.volumeItemID($0.name)) }
                try await DockerInventory.removeVolumes(chosen, host: host)
                let bytes = chosen.reduce(UInt64(0)) { $0 + $1.bytes }
                await cleaner.record(builtin: "docker-volumes", bytes: bytes)
                return (bytes, [])
            default:
                return (0, [])
            }
        } catch {
            let reason = String(localized: "Docker did not finish the cleanup. Check that Docker is running and try again.")
            return (0, [CleanupFailure(url: URL(fileURLWithPath: "docker"), reason: reason)])
        }
    }
}

extension ScanCoordinator {
    /// Names of the selected groups that cannot be undone, for the confirmation ("Empty Trash and Unused Docker images").
    var irreversibleSelectionNames: String {
        ListFormatter.localizedString(byJoining: groups.filter { selectedGroups.contains($0.id) && $0.isIrreversible }.map(\.name))
    }

    /// Scans one rule group again (after the user quit the app that blocked it).
    func rescanGroup(_ id: String) {
        guard !isBusy, let group = groups.first(where: { $0.id == id }), case let .rule(result) = group.kind else { return }
        let rule = result.rule
        Task {
            guard let fresh = try? await Scanner(projectRoots: Preferences.projectRoots).scan([rule]) else { return }
            replaceGroups(with: fresh)
            onScanFinished?()
        }
    }
}

extension ScanCoordinator {
    /// Moves an item picked in Space Lens to the Trash, one cleanup at a time with everything else (an
    /// Empty Trash running meanwhile would otherwise remove it for good).
    func trashSelected(_ item: ScanItem) async -> CleanupFailure? {
        guard !isBusy, !isScanningInBackground, let cleaner else {
            return CleanupFailure(url: item.url, reason: String(localized: "Osin is busy cleaning. Try again in a moment."))
        }
        isTrashingSelection = true
        defer { isTrashingSelection = false }
        let outcome = await cleaner.clean([CleanupSelection(rule: SpaceLensModel.rule, items: [item])])
        historyRevision += 1
        onCleaned?()
        return outcome.failures.first
    }
}

extension ScanCoordinator {
    /// Moves several picked items (an AI proposal) to the Trash in one go, like `trashSelected`.
    func trashSelectedItems(_ items: [ScanItem]) async -> CleanupOutcome {
        guard !isBusy, !isScanningInBackground, let cleaner else {
            let reason = String(localized: "Osin is busy cleaning. Try again in a moment.")
            var outcome = CleanupOutcome()
            outcome.failures = items.map { CleanupFailure(url: $0.url, reason: reason) }
            return outcome
        }
        isTrashingSelection = true
        defer { isTrashingSelection = false }
        let outcome = await cleaner.clean([CleanupSelection(rule: SpaceLensModel.rule, items: items)])
        historyRevision += 1
        onCleaned?()
        return outcome
    }
}

extension ScanCoordinator {
    /// Rule recorded for an app's leftovers moved while uninstalling it.
    static let appLeftoversRule = CleanupRule(
        id: "apps.uninstall.leftovers", name: String(localized: "App leftovers"), detail: "", tier: .review, action: .trash,
        regenerable: false, paths: [], special: .appLeftovers
    )

    /// Uninstalls an app: the bundle to the Trash first, then the chosen leftovers (only if the app went,
    /// and not while another copy of the app is installed: that copy still uses them).
    func uninstall(_ app: InstalledApp, leftovers: [AppLeftover], useFinder: Bool) async -> UninstallOutcome {
        guard !isBusy, !isScanningInBackground, let cleaner else {
            let reason = String(localized: "Osin is busy cleaning. Try again in a moment.")
            return UninstallOutcome(appFailure: CleanupFailure(url: app.url, reason: reason))
        }
        isTrashingSelection = true
        defer { isTrashingSelection = false }
        var outcome = UninstallOutcome()
        let moved = useFinder ? await Self.trashWithFinder(app, cleaner: cleaner) : await cleaner.trashApp(app)
        switch moved {
        case let .success(item): outcome.app = item
        case let .failure(failure):
            outcome.appFailure = failure
            return outcome
        }
        historyRevision += 1
        onCleaned?()
        let bundleID = app.bundleID
        let others = await Task.detached { AppInventory.installations(of: bundleID) }.value.filter { $0 != app.url }
        if let other = others.first {
            outcome.otherCopy = other
            return outcome
        }
        let items = leftovers.filter { !$0.isSystem }.map { leftover in
            ScanItem(url: leftover.url, bytes: leftover.bytes, modified: nil, identity: leftover.identity)
        }
        if !items.isEmpty {
            outcome.leftovers = await cleaner.clean([CleanupSelection(rule: Self.appLeftoversRule, items: items)])
            historyRevision += 1
        }
        return outcome
    }

    /// When macOS does not let Osin move the app: the same checks, then Finder moves it (asking for a
    /// password itself when needed). The path goes to AppleScript as an argument, never as script text,
    /// and the item Finder put in the Trash is logged so History can restore it.
    private static func trashWithFinder(_ app: InstalledApp, cleaner: Cleaner) async -> Result<TrashedItem, CleanupFailure> {
        if let problem = await cleaner.appProblem(app) {
            return .failure(CleanupFailure(url: app.url, kind: problem))
        }
        let script = [
            "on run argv",
            "tell application \"Finder\" to set trashed to delete (POSIX file (item 1 of argv) as alias)",
            "return POSIX path of (trashed as alias)",
            "end run"
        ]
        let arguments = script.flatMap { ["-e", $0] } + ["--", app.url.path]
        let output = await CLILocator.run(URL(fileURLWithPath: "/usr/bin/osascript"), arguments, path: nil, timeout: 300)
        let trashPath = (output ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trashPath.isEmpty, !FileManager.default.fileExists(atPath: app.url.path),
              FileManager.default.fileExists(atPath: trashPath)
        else {
            return .failure(CleanupFailure(url: app.url, reason: String(localized: "Finder did not move the app.")))
        }
        let destination = URL(fileURLWithPath: trashPath.hasSuffix("/") ? String(trashPath.dropLast()) : trashPath)
        return await .success(cleaner.recordTrashedApp(app, at: destination))
    }
}
