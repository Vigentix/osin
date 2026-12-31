import AppKit
import Foundation
import Observation
import OsinCore

/// The Tidy tab: loose files in Downloads or on the Desktop, sorted into folders or moved to the Trash.
/// Nothing moves until the user has seen the list and confirmed.
@MainActor
@Observable
final class TidyModel {
    struct Group: Identifiable {
        let kind: TidyKind
        let items: [TidyItem]

        var id: TidyKind {
            kind
        }
    }

    enum Problem: Equatable {
        case needsAccess
        case other(String)
    }

    /// What the last run did, until it is undone or dismissed.
    struct Result {
        let folder: TidyFolder
        var moved: [TidiedItem]
        var failures: [CleanupFailure]
        let createdFolders: [URL]
        /// Files put back by Undo.
        var restored = 0

        func count(_ action: TidyAction) -> Int {
            moved.count { $0.action == action }
        }
    }

    static let ages = [0, 7, 30, 90]

    private(set) var folder: TidyFolder = .downloads
    private(set) var minAgeDays = 7
    private(set) var groups: [Group] = []
    private(set) var isLoading = false
    private(set) var isWorking = false
    private(set) var problem: Problem?
    private(set) var result: Result?
    /// Ticked kinds. Installers and unknown files start unticked.
    private(set) var selectedKinds = Set(TidyKind.allCases).subtracting([.installers, .other])
    private(set) var actions: [TidyKind: TidyAction] = [.installers: .trash]
    /// Files the user unticked.
    private(set) var excluded: Set<String> = []
    var expanded: Set<TidyKind> = []

    /// Set by the app delegate: through `ScanCoordinator`, one cleanup at a time.
    @ObservationIgnored var runner: (([TidyRequest], TidyFolder) async -> TidyOutcome)?
    @ObservationIgnored var undoer: (([TidiedItem], [URL]) async -> [CleanupFailure])?
    /// Numbers each load, so an older one never replaces newer results.
    @ObservationIgnored private var latestLoad = 0
    @ObservationIgnored private var isDemo = false

    // MARK: Selection

    func action(for kind: TidyKind) -> TidyAction {
        actions[kind] ?? .sort
    }

    func setAction(_ action: TidyAction, for kind: TidyKind) {
        actions[kind] = action
    }

    func isIncluded(_ item: TidyItem) -> Bool {
        selectedKinds.contains(item.kind) && !excluded.contains(item.id)
    }

    func included(_ group: Group) -> [TidyItem] {
        group.items.filter(isIncluded)
    }

    func toggle(_ group: Group) {
        if included(group).isEmpty {
            selectedKinds.insert(group.kind)
            excluded.subtract(group.items.map(\.id))
        } else {
            selectedKinds.remove(group.kind)
        }
    }

    func toggle(_ item: TidyItem) {
        if isIncluded(item) {
            excluded.insert(item.id)
        } else if selectedKinds.contains(item.kind) {
            excluded.remove(item.id)
        } else {
            // Ticking one file of an unticked kind picks only that file.
            selectedKinds.insert(item.kind)
            let others = groups.first { $0.kind == item.kind }?.items.map(\.id) ?? []
            excluded.formUnion(others)
            excluded.remove(item.id)
        }
    }

    var requests: [TidyRequest] {
        groups.flatMap { group in included(group).map { TidyRequest(item: $0, action: action(for: group.kind)) } }
    }

    // MARK: Loading

    func show(_ folder: TidyFolder) {
        guard !isWorking, folder != self.folder else { return }
        self.folder = folder
        groups = []
        excluded = []
        expanded = []
        result = nil
        Task { await load() }
    }

    func setMinAge(_ days: Int) {
        guard !isWorking else { return }
        minAgeDays = days
        Task { await load() }
    }

    func load() async {
        guard !isDemo else { return }
        latestLoad += 1
        let number = latestLoad
        isLoading = true
        let (folder, days) = (folder, minAgeDays)
        let found = await Task.detached(priority: .userInitiated) {
            Swift.Result { try TidyScanner.scan(folder, minAgeDays: days) }
        }.value
        guard number == latestLoad else { return }
        isLoading = false
        switch found {
        case let .success(items):
            problem = nil
            setItems(items)
        case let .failure(error):
            groups = []
            let denied = (error as? CocoaError)?.code == .fileReadNoPermission
            problem = denied ? .needsAccess : .other((error as? CleanupFailure)?.localizedReason ?? error.localizedDescription)
        }
    }

    private func setItems(_ items: [TidyItem]) {
        let byKind = Dictionary(grouping: items, by: \.kind)
        groups = TidyKind.allCases.compactMap { kind in byKind[kind].map { Group(kind: kind, items: $0) } }
    }

    // MARK: Moving

    func run() async {
        let requests = requests
        guard let runner, !isWorking, !isDemo, !requests.isEmpty else { return }
        isWorking = true
        let folder = folder
        let outcome = await runner(requests, folder)
        result = Result(folder: folder, moved: outcome.moved, failures: outcome.failures, createdFolders: outcome.createdFolders)
        isWorking = false
        await load()
    }

    func undo() async {
        guard let undoer, !isWorking, var undone = result, !undone.moved.isEmpty else { return }
        isWorking = true
        let failures = await undoer(undone.moved, undone.createdFolders)
        let failed = Set(failures.map(\.url))
        undone.restored += undone.moved.count { !failed.contains($0.originalURL) }
        // What could not go back can be tried again.
        undone.moved.removeAll { !failed.contains($0.originalURL) }
        undone.failures = failures
        result = undone
        isWorking = false
        await load()
    }

    func dismissResult() {
        result = nil
    }

    static func openFilesAndFoldersSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") {
            NSWorkspace.shared.open(url)
        }
    }

    #if DEBUG
        func loadDemo() {
            isDemo = true
            let root = NSHomeDirectory() + "/Downloads/"
            let files: [(String, Double, Double)] = [
                ("Holiday photo.heic", 3.1, 12), ("Screenshot 2026-11-02.png", 1.2, 34), ("logo-final.svg", 0.1, 60),
                ("Boarding pass.pdf", 0.4, 9), ("Invoice 1042.pdf", 0.2, 41), ("Budget.xlsx", 0.3, 22), ("Meeting notes.md", 0.1, 18),
                ("Screen recording.mov", 84, 27), ("fonts.zip", 12, 75), ("Blender-4.5-macos-arm64.dmg", 412, 48), (
                    "diagram.drawio",
                    0.1,
                    15
                )
            ]
            setItems(files.enumerated().map { index, file in
                let date = Date().addingTimeInterval(-file.2 * 86400)
                return TidyItem(
                    url: URL(fileURLWithPath: root + file.0), bytes: UInt64(file.1 * 1e6), modified: date, date: date,
                    identity: FileIdentity(device: 0, inode: UInt64(index))
                )
            })
            expanded = [.images]
        }
    #endif
}
