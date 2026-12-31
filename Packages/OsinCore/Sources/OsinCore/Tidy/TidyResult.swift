import Foundation

/// What the last run did, and what of it can still be undone.
public struct TidyResult: Sendable {
    public private(set) var folder: TidyFolder
    public private(set) var moved: [TidiedItem]
    public private(set) var failures: [CleanupFailure]
    /// Files that were gone by the time Osin got to them.
    public private(set) var missing: Int
    /// Files put back since.
    public private(set) var restored = 0

    /// A run that moved nothing (Osin was busy, say) keeps the Undo of the one before it.
    public init(_ outcome: TidyOutcome, in folder: TidyFolder, after previous: TidyResult? = nil) {
        self.folder = folder
        moved = outcome.moved
        failures = outcome.failures
        missing = outcome.missing
        if outcome.moved.isEmpty, let previous, !previous.moved.isEmpty {
            self.folder = previous.folder
            moved = previous.moved
            restored = previous.restored
        }
    }

    public func count(_ action: TidyAction) -> Int {
        moved.count { $0.action == action }
    }

    /// What could not go back stays, so it can be tried again.
    public mutating func finishUndo(_ failures: [CleanupFailure]) {
        let failed = Set(failures.map(\.url.path))
        let before = moved.count
        moved.removeAll { !failed.contains($0.originalURL.path) }
        restored += before - moved.count
        self.failures = failures
        missing = 0
    }

    /// Keeps the Undo in step with files put back from History.
    public mutating func putBackElsewhere(_ items: [TidiedItem]) {
        let places = Set(items.map(\.currentURL.path))
        let back = moved.filter { places.contains($0.currentURL.path) }
        guard !back.isEmpty else { return }
        let originals = Set(back.map(\.originalURL.path))
        moved.removeAll { places.contains($0.currentURL.path) }
        failures.removeAll { originals.contains($0.url.path) }
        restored += back.count
    }
}

/// One run of Tidy as recorded in the log, with the files that can still go back.
public struct TidyRun: Sendable, Identifiable, Equatable {
    public let id: String
    public let date: Date
    public let folder: TidyFolder
    public let items: [TidiedItem]

    /// Runs with something left to undo, newest first. `entries` are oldest first, as the log keeps them.
    /// A file counts only while it is still where that run put it.
    public static func undoable(in entries: [CleanupLog.Entry]) -> [TidyRun] {
        // The last entry for a place decides: a file put back and sorted again belongs to the later run.
        var latest: [String: Int] = [:]
        for (index, entry) in entries.enumerated() where TidyFolder(ruleID: entry.ruleID) != nil {
            if let place = entry.trashPath {
                latest[place] = index
            }
        }
        var order: [String] = []
        var runs: [String: (date: Date, folder: TidyFolder, items: [TidiedItem])] = [:]
        for index in latest.values.sorted() {
            let entry = entries[index]
            guard let run = entry.run, let item = TidiedItem(entry: entry),
                  RegularFile(path: item.currentURL.path)?.identity == item.identity else { continue }
            if runs[run] == nil {
                order.append(run)
            }
            runs[run, default: (entry.date, item.folder, [])].items.append(item)
        }
        return order.reversed().compactMap { id in
            runs[id].map { TidyRun(id: id, date: $0.date, folder: $0.folder, items: $0.items) }
        }
    }
}

public extension CleanupLog {
    /// What History lists, newest first: the last `limit` entries, with Tidy's counted apart so sorting
    /// many files does not push other cleanups, and their Restore, off the list. `entries` are oldest first.
    static func historyRows(_ entries: [Entry], limit: Int) -> [Entry] {
        var (tidy, other) = (0, 0)
        return entries.reversed().filter { entry in
            if TidyFolder(ruleID: entry.ruleID) != nil {
                tidy += 1
                return tidy <= limit
            }
            other += 1
            return other <= limit
        }
    }
}
