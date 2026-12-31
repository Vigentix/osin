import Foundation
import OsinCore

/// Tidy moves files through the coordinator, so it never overlaps a scan, a cleanup or an Empty Trash.
extension ScanCoordinator {
    private static var busyReason: String {
        String(localized: "Osin is busy cleaning. Try again in a moment.")
    }

    func tidy(_ requests: [TidyRequest], in folder: TidyFolder) async -> TidyOutcome {
        guard !isBusy, !isScanningInBackground, let log else {
            var outcome = TidyOutcome()
            outcome.failures = requests.map { CleanupFailure(url: $0.item.url, reason: Self.busyReason) }
            return outcome
        }
        isTrashingSelection = true
        defer { isTrashingSelection = false }
        let outcome = await Tidier(log: log).run(requests, in: folder)
        historyRevision += 1
        onCleaned?()
        return outcome
    }

    func undoTidy(_ items: [TidiedItem]) async -> [CleanupFailure] {
        guard !isBusy, !isScanningInBackground, let log else {
            return items.map { CleanupFailure(url: $0.originalURL, reason: Self.busyReason) }
        }
        isTrashingSelection = true
        defer { isTrashingSelection = false }
        let failures = await Tidier(log: log).undo(items)
        historyRevision += 1
        onCleaned?()
        return failures
    }

    /// Undo from History: one file or a whole run. The Tidy page's own Undo is told what went back.
    func undoTidyFromHistory(_ items: [TidiedItem]) async -> [CleanupFailure] {
        let failures = await undoTidy(items)
        let failed = Set(failures.map(\.url.path))
        onTidyPutBack?(items.filter { !failed.contains($0.originalURL.path) })
        return failures
    }
}
