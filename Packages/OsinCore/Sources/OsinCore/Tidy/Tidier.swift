import Darwin
import Foundation

public enum TidyAction: String, Sendable, CaseIterable {
    /// Into a folder for its kind, inside the same Downloads or Desktop folder.
    case sort
    case trash
}

public struct TidyRequest: Sendable {
    public let item: TidyItem
    public let action: TidyAction

    public init(item: TidyItem, action: TidyAction) {
        self.item = item
        self.action = action
    }
}

/// A file Tidy moved, with what it takes to put it back.
public struct TidiedItem: Sendable, Equatable, Identifiable {
    public var id: String {
        originalURL.path
    }

    public let originalURL: URL
    public let currentURL: URL
    public let bytes: UInt64
    public let action: TidyAction
    public let folder: TidyFolder
    public let identity: FileIdentity

    public init(originalURL: URL, currentURL: URL, bytes: UInt64, action: TidyAction, folder: TidyFolder, identity: FileIdentity) {
        self.originalURL = originalURL
        self.currentURL = currentURL
        self.bytes = bytes
        self.action = action
        self.folder = folder
        self.identity = identity
    }

    /// A move recorded in the log, or nil when the entry is not one of Tidy's.
    public init?(entry: CleanupLog.Entry) {
        guard let folder = TidyFolder(ruleID: entry.ruleID), let current = entry.trashPath,
              let identity = entry.identity else { return nil }
        let action: TidyAction
        switch entry.action {
        case "move": action = .sort
        case "trash": action = .trash
        default: return nil
        }
        self.init(
            originalURL: URL(fileURLWithPath: entry.path), currentURL: URL(fileURLWithPath: current), bytes: entry.bytes,
            action: action, folder: folder, identity: identity
        )
    }
}

public struct TidyOutcome: Sendable {
    public var moved: [TidiedItem] = []
    public var failures: [CleanupFailure] = []
    /// Kind folders this run made, so undoing can take them away again.
    public var createdFolders: [URL] = []

    public init() {}
}

/// Sorts or trashes files the user picked on the Tidy page (ADR 0012).
///
/// This is the only code that may move things on the Desktop, and it is kept apart from `Cleaner`, whose
/// deny-list still covers it. It only takes regular files lying directly in Downloads or on the Desktop,
/// checks each again right before moving it, never overwrites, and never deletes.
public actor Tidier {
    private let home: URL
    private let trash: TrashMover
    private let log: CleanupLog

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser, trash: TrashMover = SystemTrash(), log: CleanupLog) {
        self.home = home
        self.trash = trash
        self.log = log
    }

    public func run(_ requests: [TidyRequest], in folder: TidyFolder) -> TidyOutcome {
        var outcome = TidyOutcome()
        guard log.isWritable() else {
            outcome.failures = requests.map { CleanupFailure(url: $0.item.url, kind: .logUnavailable) }
            return outcome
        }
        let root = folder.url(home: home)
        for request in requests {
            let item = request.item
            var info = stat()
            if isDirectly(item.url, in: root), lstat(item.url.path, &info) != 0, errno == ENOENT {
                continue
            }
            do {
                try check(item, root: root)
                let destination = switch request.action {
                case .sort: try sort(item, root: root, created: &outcome.createdFolders)
                case .trash: try trash.moveToTrash(item.url)
                }
                let moved = TidiedItem(
                    originalURL: item.url, currentURL: destination, bytes: item.bytes, action: request.action, folder: folder,
                    identity: FileIdentity(path: destination.path) ?? item.identity
                )
                outcome.moved.append(moved)
                record(moved, action: request.action == .sort ? "move" : "trash")
            } catch {
                outcome.failures.append(failure(error, at: item.url))
            }
        }
        // A folder made for a file that then could not move is left behind empty: take it away.
        outcome.createdFolders.removeAll { rmdir($0.path) == 0 }
        return outcome
    }

    /// Puts files back where they were, never over something that is there now. `folders` are removed if
    /// that leaves them empty.
    public func undo(_ items: [TidiedItem], removing folders: [URL] = []) -> [CleanupFailure] {
        guard log.isWritable() else { return items.map { CleanupFailure(url: $0.originalURL, kind: .logUnavailable) } }
        var failures: [CleanupFailure] = []
        for item in items {
            do {
                try checkUndo(item)
                try restore(item)
                record(item, action: "restore")
            } catch {
                failures.append(failure(error, at: item.originalURL))
            }
        }
        for folder in folders where isKindFolder(folder) {
            rmdir(folder.path) // only succeeds when empty
        }
        return failures
    }

    // MARK: Checks

    private func isDirectly(_ url: URL, in root: URL) -> Bool {
        let name = url.lastPathComponent
        return !name.hasPrefix(".") && url.standardizedFileURL.path == root.appendingPathComponent(name).path
    }

    private func isKindFolder(_ url: URL) -> Bool {
        TidyKind.allCases.contains { $0.folderName == url.lastPathComponent }
            && TidyFolder.allCases.contains { isDirectly(url, in: $0.url(home: home)) } && Cleaner.hasNoLinks(url)
    }

    private func check(_ item: TidyItem, root: URL) throws {
        guard isDirectly(item.url, in: root) else { throw CleanupFailure(url: item.url, kind: .protectedLocation) }
        guard Cleaner.hasNoLinks(root) else { throw CleanupFailure(url: item.url, kind: .throughSymbolicLink) }
        guard let file = RegularFile(path: item.url.path), file.identity == item.identity,
              abs(file.modified.timeIntervalSince(item.modified)) < 0.001
        else { throw CleanupFailure(url: item.url, kind: .changedSinceScan) }
    }

    private func checkUndo(_ item: TidiedItem) throws {
        let root = item.folder.url(home: home)
        guard isDirectly(item.originalURL, in: root) else { throw CleanupFailure(url: item.originalURL, kind: .protectedLocation) }
        guard Cleaner.hasNoLinks(root) else { throw CleanupFailure(url: item.originalURL, kind: .throughSymbolicLink) }
        if item.action == .sort, !isKindFolder(item.currentURL.deletingLastPathComponent()) {
            throw CleanupFailure(url: item.originalURL, kind: .notTheMovedItem)
        }
        guard RegularFile(path: item.currentURL.path)?.identity == item.identity else {
            throw CleanupFailure(url: item.originalURL, kind: item.action == .sort ? .notTheMovedItem : .notTheTrashedItem)
        }
    }

    // MARK: Moving

    private func sort(_ item: TidyItem, root: URL, created: inout [URL]) throws -> URL {
        let folder = root.appendingPathComponent(item.kind.folderName)
        if mkdir(folder.path, 0o755) == 0 {
            created.append(folder)
        } else if errno != EEXIST {
            throw posixError()
        }
        guard Cleaner.hasNoLinks(folder) else {
            var info = stat()
            let isLink = lstat(folder.path, &info) == 0 && info.st_mode & S_IFMT == S_IFLNK
            throw CleanupFailure(url: item.url, kind: isLink ? .throughSymbolicLink : .originalExists)
        }
        let name = item.url.lastPathComponent as NSString
        for number in 1 ... 1000 {
            let suffix = name.pathExtension.isEmpty ? "" : ".\(name.pathExtension)"
            let candidate = number == 1 ? name as String : "\(name.deletingPathExtension) \(number)\(suffix)"
            let destination = folder.appendingPathComponent(candidate)
            if try Self.moveExclusively(item.url, to: destination) {
                return destination
            }
        }
        throw CleanupFailure(url: item.url, kind: .originalExists)
    }

    private func restore(_ item: TidiedItem) throws {
        guard try Self.moveExclusively(item.currentURL, to: item.originalURL) else {
            throw CleanupFailure(url: item.originalURL, kind: .originalExists)
        }
    }

    /// False when something is already there: the system call itself refuses to overwrite, so nothing can
    /// slip in between a check and the move.
    private static func moveExclusively(_ source: URL, to destination: URL) throws -> Bool {
        if renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) == 0 {
            return true
        }
        if errno == EEXIST {
            return false
        }
        throw posixError()
    }

    private static func posixError() -> Error {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    private func posixError() -> Error {
        Self.posixError()
    }

    private func failure(_ error: Error, at url: URL) -> CleanupFailure {
        (error as? CleanupFailure) ?? CleanupFailure(url: url, kind: .system(error.localizedDescription))
    }

    private func record(_ item: TidiedItem, action: String) {
        try? log.append(.init(
            ruleID: item.folder.ruleID, action: action, path: item.originalURL.path, bytes: item.bytes,
            trashPath: item.currentURL.path, identity: item.identity
        ))
    }
}
