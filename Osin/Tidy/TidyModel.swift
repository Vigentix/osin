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

    static let ages = [0, 7, 30, 90]

    private(set) var selection = TidySelection()
    private(set) var minAgeDays = 7
    private(set) var groups: [Group] = []
    private(set) var isLoading = false
    private(set) var isWorking = false
    private(set) var problem: Problem?
    /// Kept when the folder changes, so its Undo is not lost.
    private(set) var result: TidyResult?
    var expanded: Set<TidyKind> = []

    var folder: TidyFolder {
        selection.folder
    }

    /// Set by the app delegate: through `ScanCoordinator`, one cleanup at a time.
    @ObservationIgnored var runner: (([TidyRequest], TidyFolder) async -> TidyOutcome)?
    @ObservationIgnored var undoer: (([TidiedItem]) async -> [CleanupFailure])?
    /// Numbers each load, so an older one never replaces newer results.
    @ObservationIgnored private var latestLoad = 0
    @ObservationIgnored private var isDemo = false

    // MARK: Selection

    func setAction(_ action: TidyAction, for kind: TidyKind) {
        selection.setAction(action, for: kind)
    }

    func set(_ group: Group, ticked: Bool) {
        selection.set(group.kind, ticked: ticked)
    }

    func toggle(_ item: TidyItem) {
        selection.toggle(item)
    }

    // MARK: Loading

    func show(_ folder: TidyFolder) {
        guard !isWorking, folder != self.folder else { return }
        selection.show(folder)
        groups = []
        expanded = []
        problem = nil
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
        guard number == latestLoad, folder == self.folder else { return }
        isLoading = false
        switch found {
        case let .success(items):
            problem = nil
            setItems(items)
        case let .failure(error):
            setItems([])
            let denied = (error as? CocoaError)?.code == .fileReadNoPermission
            problem = denied ? .needsAccess : .other((error as? CleanupFailure)?.localizedReason ?? error.localizedDescription)
        }
    }

    private func setItems(_ items: [TidyItem]) {
        selection.update(items)
        let byKind = Dictionary(grouping: items, by: \.kind)
        groups = TidyKind.allCases.compactMap { kind in byKind[kind].map { Group(kind: kind, items: $0) } }
    }

    // MARK: Moving

    func run() async {
        let requests = selection.requests
        guard let runner, !isWorking, !isDemo, !requests.isEmpty else { return }
        isWorking = true
        let folder = folder
        let outcome = await runner(requests, folder)
        result = TidyResult(outcome, in: folder, after: result)
        isWorking = false
        await load()
    }

    func undo() async {
        guard let undoer, !isWorking, let items = result?.moved, !items.isEmpty else { return }
        isWorking = true
        let failures = await undoer(items)
        result?.finishUndo(failures)
        isWorking = false
        await load()
    }

    /// Files put back from History are no longer this page's to undo.
    func putBackElsewhere(_ items: [TidiedItem]) {
        result?.putBackElsewhere(items)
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
