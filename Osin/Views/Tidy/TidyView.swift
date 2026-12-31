import AppKit
import OsinCore
import SwiftUI

/// Tidy: loose files in Downloads or on the Desktop by kind, each with where it will go.
struct TidyView: View {
    @Environment(TidyModel.self) private var model
    @State private var confirming = false

    var body: some View {
        VStack(spacing: 0) {
            controls
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let result = model.result {
                        TidyResultCard(result: result)
                    }
                    content
                    Text("Folders, hidden files, links and unfinished downloads are left alone. Files are never deleted or overwritten.")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.text3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 18)
            }
            footer
        }
        .task { await model.load() }
        .confirmationDialog(Text("Tidy \(model.selection.requests.count) files?"), isPresented: $confirming) {
            Button("Tidy") { Task { await model.run() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(verbatim: TidyText.plan(model.selection.requests, in: model.folder))
        }
    }

    private var controls: some View {
        HStack(spacing: 14) {
            SegmentedPicker(
                options: TidyFolder.allCases.map { ($0, TidyText.name($0)) },
                selection: Binding(get: { model.folder }, set: { model.show($0) })
            )
            Picker(selection: Binding(get: { model.minAgeDays }, set: { model.setMinAge($0) })) {
                ForEach(TidyModel.ages, id: \.self) { days in
                    if days == 0 {
                        Text("Any age").tag(days)
                    } else {
                        Text("Older than \(days) days").tag(days)
                    }
                }
            } label: {
                Text("Age")
            }
            .labelsHidden()
            .fixedSize()
            Spacer()
            if model.isLoading {
                ProgressView().controlSize(.small)
            }
        }
        .disabled(model.isWorking)
        .padding(.horizontal, 28)
        .padding(.top, 18)
    }

    @ViewBuilder private var content: some View {
        switch model.problem {
        case .needsAccess:
            Card {
                Text("Osin needs your permission to see this folder.").fontWeight(.semibold)
                Text("Turn it on for Osin in System Settings › Privacy & Security › Files & Folders, then come back here.")
                    .foregroundStyle(Theme.text2)
                HStack {
                    Button("Open System Settings") { TidyModel.openFilesAndFoldersSettings() }.buttonStyle(PrimaryButtonStyle())
                    Button("Try again") { Task { await model.load() } }.buttonStyle(SecondaryButtonStyle())
                }
            }
        case let .other(reason):
            Card { Label(reason, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.fairText) }
        case nil:
            if model.groups.isEmpty, !model.isLoading {
                Card { Text("Nothing to tidy here.").foregroundStyle(Theme.text2) }
            } else {
                ForEach(model.groups) { TidyGroupCard(group: $0) }
            }
        }
    }

    private var footer: some View {
        let requests = model.selection.requests
        return VStack(spacing: 0) {
            Divider().overlay(Theme.border)
            HStack {
                Text(verbatim: requests.isEmpty ? String(localized: "Nothing selected.") : TidyText.plan(requests, in: model.folder))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.text2)
                    .lineLimit(2)
                Spacer(minLength: 16)
                if model.isWorking {
                    ProgressView().controlSize(.small)
                }
                Button("Tidy \(requests.count) files") { confirming = true }
                    .buttonStyle(PrimaryButtonStyle(large: true))
                    .disabled(requests.isEmpty || model.isWorking || model.isLoading)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 12)
        }
    }
}

enum TidyText {
    static func name(_ folder: TidyFolder) -> LocalizedStringResource {
        switch folder {
        case .downloads: "Downloads"
        case .desktop: "Desktop"
        }
    }

    static func name(_ kind: TidyKind) -> LocalizedStringResource {
        switch kind {
        case .images: "Images"
        case .pdfs: "PDFs"
        case .documents: "Documents"
        case .videos: "Videos"
        case .audio: "Audio"
        case .archives: "Archives"
        case .installers: "Installers"
        case .other: "Other files"
        }
    }

    static func symbol(_ kind: TidyKind) -> String {
        switch kind {
        case .images: "photo"
        case .pdfs: "doc.richtext"
        case .documents: "doc.text"
        case .videos: "film"
        case .audio: "waveform"
        case .archives: "doc.zipper"
        case .installers: "shippingbox"
        case .other: "doc"
        }
    }

    /// Where a kind goes: "Downloads/Images" or the Trash.
    static func destination(_ kind: TidyKind, _ action: TidyAction, in folder: TidyFolder) -> String {
        action == .trash ? String(localized: "Trash") : "\(folder.rawValue)/\(kind.folderName)"
    }

    static func plan(_ requests: [TidyRequest], in folder: TidyFolder) -> String {
        let sorted = requests.count { $0.action == .sort }
        let trashed = requests.count - sorted
        var parts: [String] = []
        if sorted > 0 {
            parts.append(String(localized: "\(sorted) files go into folders in \(folder.rawValue)."))
        }
        if trashed > 0 {
            parts.append(String(localized: "\(trashed) files go to the Trash."))
        }
        parts.append(String(localized: "You can undo this."))
        return parts.joined(separator: " ")
    }
}

/// One kind: tick it, choose sort or Trash, and open it to see and untick each file.
private struct TidyGroupCard: View {
    let group: TidyModel.Group
    @Environment(TidyModel.self) private var model

    var body: some View {
        let included = group.items.filter(model.selection.isTicked)
        let expanded = model.expanded.contains(group.kind)
        let action = model.selection.action(for: group.kind)
        let size = (included.isEmpty ? group.items : included).reduce(0) { $0 + $1.bytes }
        Card(padding: 8) {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    // Two sources that differ when only some files are ticked: the checkbox then shows a dash.
                    Toggle(sources: [
                        Binding(get: { !included.isEmpty }, set: { model.set(group, ticked: $0) }),
                        Binding(get: { included.count == group.items.count }, set: { model.set(group, ticked: $0) })
                    ], isOn: \.self) {
                        Text(TidyText.name(group.kind))
                    }
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                    Button {
                        if expanded {
                            model.expanded.remove(group.kind)
                        } else {
                            model.expanded.insert(group.kind)
                        }
                    } label: {
                        HStack(spacing: 12) {
                            IconTile(systemName: TidyText.symbol(group.kind), tint: Theme.accent, size: 30)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(TidyText.name(group.kind)).fontWeight(.semibold)
                                Text(
                                    "\(included.count) of \(group.items.count) files · \(Format.storage(size))"
                                )
                                .font(.system(size: 11)).foregroundStyle(Theme.text3).monospacedDigit()
                            }
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Theme.text3)
                                .rotationEffect(.degrees(expanded ? 90 : 0))
                                .accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(RowButtonStyle())
                    .accessibilityValue(expanded ? Text("Expanded") : Text("Collapsed"))
                    Picker(selection: Binding(get: { action }, set: { model.setAction($0, for: group.kind) })) {
                        ForEach(TidyAction.allCases, id: \.self) { choice in
                            Text(verbatim: "→ " + TidyText.destination(group.kind, choice, in: model.folder)).tag(choice)
                        }
                    } label: {
                        Text("Where to: \(String(localized: TidyText.name(group.kind)))")
                    }
                    .labelsHidden()
                    .frame(width: 210, alignment: .trailing)
                }
                .padding(8)
                if expanded {
                    LazyVStack(spacing: 0) {
                        ForEach(group.items) { TidyFileRow(item: $0) }
                    }
                    .padding(.leading, 28)
                }
            }
        }
        .disabled(model.isWorking)
    }
}

private struct TidyFileRow: View {
    let item: TidyItem
    @Environment(TidyModel.self) private var model
    @FocusState private var finderFocused: Bool

    var body: some View {
        let included = model.selection.isTicked(item)
        HoverRow { hovering in
            HStack(spacing: 12) {
                Toggle(isOn: Binding(get: { included }, set: { _ in model.toggle(item) })) {
                    Text(verbatim: item.url.lastPathComponent)
                }
                .toggleStyle(.checkbox)
                .labelsHidden()
                Text(verbatim: item.url.lastPathComponent)
                    .foregroundStyle(included ? Theme.text : Theme.text3)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                Text(item.date.formatted(date: .abbreviated, time: .omitted)).font(.system(size: 11)).foregroundStyle(Theme.text3)
                Text(Format.storage(item.bytes)).monospacedDigit().foregroundStyle(Theme.text2).frame(width: 76, alignment: .trailing)
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([item.url])
                } label: {
                    Image(systemName: "magnifyingglass").frame(width: 22, height: 22)
                }
                .buttonStyle(SecondaryButtonStyle())
                .focused($finderFocused)
                .opacity(hovering || finderFocused ? 1 : 0)
                .accessibilityLabel(Text("Show in Finder"))
            }
            .padding(.horizontal, 8)
            .frame(height: 34)
        }
    }
}

/// What the last run did, with Undo and anything that stayed.
private struct TidyResultCard: View {
    let result: TidyResult
    @Environment(TidyModel.self) private var model

    var body: some View {
        Card(padding: 14) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    if result.folder != model.folder {
                        Text(TidyText.name(result.folder)).fontWeight(.semibold)
                    }
                    if result.restored > 0 {
                        Label("Put back \(result.restored) files.", systemImage: "arrow.uturn.backward").foregroundStyle(Theme.goodText)
                        Text("They count as new again: choose Any age to see them all.").font(.system(size: 12))
                            .foregroundStyle(Theme.text2)
                    } else if !result.moved.isEmpty {
                        Label(
                            "Sorted \(result.count(.sort)) files, moved \(result.count(.trash)) to the Trash.",
                            systemImage: "checkmark.circle"
                        )
                        .foregroundStyle(Theme.goodText)
                    }
                    if result.missing > 0 {
                        Text("\(result.missing) files were no longer there.").font(.system(size: 12)).foregroundStyle(Theme.text2)
                    }
                    if !result.failures.isEmpty {
                        Label("\(result.failures.count) files stayed where they were:", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(Theme.fairText)
                        ForEach(result.failures.prefix(5)) { failure in
                            Text(verbatim: "\(failure.url.lastPathComponent): \(failure.localizedReason)")
                                .font(.system(size: 12)).foregroundStyle(Theme.text2).lineLimit(2)
                        }
                    }
                }
                Spacer(minLength: 8)
                if !result.moved.isEmpty {
                    Button("Undo") { Task { await model.undo() } }
                        .buttonStyle(SecondaryButtonStyle())
                        .disabled(model.isWorking)
                }
                Button {
                    model.dismissResult()
                } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                }
                .buttonStyle(GhostButtonStyle())
                .accessibilityLabel(Text("Dismiss"))
            }
        }
    }
}
