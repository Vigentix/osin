import Foundation

/// What the Tidy page has listed and which of it is ticked.
///
/// Ticks are kept per file. A file listed for the first time is ticked for the user only when its kind starts
/// ticked, was not unticked since, and goes into a folder: nothing is ever ticked for the Trash by itself.
public struct TidySelection: Sendable {
    /// Installers and unknown files start unticked.
    private static let tickedByDefault = Set(TidyKind.allCases).subtracting([.installers, .other])

    public private(set) var folder: TidyFolder
    public private(set) var items: [TidyItem] = []
    private var actions: [TidyKind: TidyAction] = [.installers: .trash]
    private var ticked: Set<TidyItem.ID> = []
    /// Every file listed so far, so one the user unticked stays unticked when it is listed again.
    private var seen: Set<TidyItem.ID> = []
    /// Kinds whose new files are ticked as they appear.
    private var joining = Self.tickedByDefault

    public init(folder: TidyFolder = .downloads) {
        self.folder = folder
    }

    /// Another folder starts from the defaults: ticks and Trash choices never carry over.
    public mutating func show(_ folder: TidyFolder) {
        self = TidySelection(folder: folder)
    }

    public mutating func update(_ items: [TidyItem]) {
        self.items = items
        for item in items where !seen.contains(item.id) && joining.contains(item.kind) && action(for: item.kind) == .sort {
            ticked.insert(item.id)
        }
        seen.formUnion(items.map(\.id))
        // A later file with the same name must not inherit a tick for the Trash.
        let listed = Set(items.map(\.id))
        ticked = ticked.filter { listed.contains($0) || action(for: Self.kind(of: $0)) == .sort }
    }

    public func action(for kind: TidyKind) -> TidyAction {
        actions[kind] ?? .sort
    }

    /// Choosing the Trash unticks the kind, so its files are ticked for the Trash on purpose.
    public mutating func setAction(_ action: TidyAction, for kind: TidyKind) {
        guard action != self.action(for: kind) else { return }
        actions[kind] = action
        if action == .trash {
            joining.remove(kind)
            ticked = ticked.filter { Self.kind(of: $0) != kind }
        }
    }

    public func isTicked(_ item: TidyItem) -> Bool {
        ticked.contains(item.id)
    }

    /// Ticks or unticks every listed file of a kind.
    public mutating func set(_ kind: TidyKind, ticked isTicked: Bool) {
        let ids = items.filter { $0.kind == kind }.map(\.id)
        if isTicked {
            ticked.formUnion(ids)
            if Self.tickedByDefault.contains(kind) {
                joining.insert(kind)
            }
        } else {
            ticked.subtract(ids)
            joining.remove(kind)
        }
    }

    public mutating func toggle(_ item: TidyItem) {
        if ticked.remove(item.id) == nil {
            ticked.insert(item.id)
        }
    }

    public var requests: [TidyRequest] {
        items.filter(isTicked).map { TidyRequest(item: $0, action: action(for: $0.kind)) }
    }

    private static func kind(of id: TidyItem.ID) -> TidyKind {
        TidyKind(fileName: (id as NSString).lastPathComponent)
    }
}
