import OsinCore
import SwiftUI

/// Startup: what starts by itself on this Mac, with a switch for each launch agent and daemon.
/// Turning something off never deletes or changes its files.
struct StartupView: View {
    @Environment(StartupModel.self) private var model
    @State private var confirming: StartupItem?
    @FocusState private var searchFocused: Bool

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: "Startup", subtitle: summary) {
                searchField(text: $model.query)
                Button {
                    Task { await model.refresh() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(SecondaryButtonStyle())
                .help(Text("Refresh"))
                .accessibilityLabel(Text("Refresh"))
            }
            if model.loaded {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        section(.userAgent, "Yours", "Starts when you log in.")
                        section(.sharedAgent, "For every user", "Starts when anyone logs in. Turning one off affects only your account.")
                        section(
                            .daemon, "System background",
                            "Runs as the system, before anyone logs in. macOS asks for an administrator password to change one.",
                            locked: true
                        )
                        loginItems
                        VStack(alignment: .leading, spacing: 2) {
                            Text(
                                "Not listed: items labelled com.apple, and background items that apps register with macOS directly (see System Settings)."
                            )
                            Text("Turning an item off keeps its files, so you can turn it back on here.")
                        }
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.text3)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.horizontal, 32)
        .padding(.top, 28)
        .task { await model.refresh() }
        .background {
            Button("") { searchFocused = true }.keyboardShortcut("f").opacity(0).accessibilityHidden(true)
        }
        .confirmationDialog(
            Text("Turn off \(confirming?.name ?? "")?"),
            isPresented: Binding(get: { confirming != nil }, set: {
                if !$0 {
                    confirming = nil
                }
            }),
            presenting: confirming
        ) { item in
            Button("Turn off", role: .destructive) { Task { await model.turn(item, on: false) } }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            // Several items of one app can share its name.
            let label = Text(verbatim: "\(item.label ?? item.url.lastPathComponent)\n\n")
            if item.isSensitive {
                label + Text(
                    "This looks like a VPN, security or device management tool. Turning it off may cut you off from your work network or break company rules."
                )
            } else {
                label + Text("It stops now, which may interrupt what it is doing, and stays off until you turn it back on.")
            }
        }
    }

    private var summary: String? {
        guard model.loaded else { return nil }
        let off = model.rows.filter(\.isOff).count
        return String(localized: "\(model.rows.count) items · \(off) off")
    }

    private func searchField(text: Binding<String>) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.text3).accessibilityHidden(true)
            TextField("Search startup items", text: text)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .frame(width: 160)
            KeyHint(keys: "⌘F")
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.border, lineWidth: 1))
    }

    // MARK: Sections

    private func heading(_ title: LocalizedStringKey, _ detail: LocalizedStringKey, locked: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                SectionLabel(text: title, color: Theme.text)
                if locked {
                    Image(systemName: "lock.fill").font(.system(size: 10)).foregroundStyle(Theme.text3).accessibilityHidden(true)
                }
            }
            Text(detail).font(.system(size: 12)).foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func section(
        _ kind: StartupItem.Kind, _ title: LocalizedStringKey, _ detail: LocalizedStringKey, locked: Bool = false
    ) -> some View {
        let rows = model.rows(of: kind)
        return VStack(alignment: .leading, spacing: 10) {
            heading(title, detail, locked: locked)
            Card(padding: 6) {
                VStack(spacing: 0) {
                    ForEach(rows) { row in
                        StartupRow(row: row) { confirming = row.item }
                    }
                    if rows.isEmpty {
                        empty
                    }
                }
            }
        }
    }

    private var empty: some View {
        Text(model.query.isEmpty ? "Nothing here." : "No items match.").foregroundStyle(Theme.text2).padding(10)
    }

    private var loginItems: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .bottom) {
                heading(
                    "Login Items (approximate)",
                    "macOS does not let apps read the full list. These helpers were found inside your apps."
                )
                Spacer(minLength: 12)
                Button("Open System Settings") { StartupModel.openLoginItemsSettings() }.buttonStyle(SecondaryButtonStyle())
            }
            Card(padding: 6) {
                VStack(spacing: 0) {
                    ForEach(model.visibleHelpers) { helper in
                        HStack(spacing: 12) {
                            AppAvatar(name: helper.appName, bundlePath: helper.appURL.path, size: 28)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(helper.appName).fontWeight(.semibold)
                                Text(verbatim: helper.url.lastPathComponent).font(.system(size: 11)).foregroundStyle(Theme.text3)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                    }
                    if model.visibleHelpers.isEmpty {
                        empty
                    }
                }
            }
        }
    }
}

extension StartupModel.Row {
    var isOff: Bool {
        if case .off = state {
            true
        } else {
            false
        }
    }
}

private struct StartupRow: View {
    let row: StartupModel.Row
    let confirmOff: () -> Void
    @Environment(StartupModel.self) private var model

    private var item: StartupItem {
        row.item
    }

    var body: some View {
        HoverRow(radius: 9) { _ in
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 12) {
                    AppAvatar(name: item.name, bundlePath: item.programMissing ? nil : item.appURL?.path, size: 28)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 8) {
                            Text(item.name).fontWeight(.semibold).lineLimit(1)
                            if item.programMissing {
                                Badge(text: "App is gone", color: Theme.fairText)
                            }
                            if item.isSensitive {
                                Badge(text: "Work or security", color: Theme.accentText)
                            }
                        }
                        Text(verbatim: item.label ?? item.url.lastPathComponent)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Theme.text3)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .help(Text(verbatim: item.program ?? item.url.path))
                    Spacer(minLength: 12)
                    status
                }
                if let message = model.messages[item.id] {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.fairText)
                        .padding(.leading, 40)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
    }

    @ViewBuilder private var status: some View {
        if item.problem != nil {
            Text("Osin cannot read this file").font(.system(size: 12)).foregroundStyle(Theme.text3)
        } else {
            HStack(spacing: 6) {
                Circle().fill(stateColor).frame(width: 6, height: 6)
                Text(stateText)
            }
            .font(.system(size: 12))
            .foregroundStyle(Theme.text2)
            if model.changing.contains(item.id) {
                ProgressView().controlSize(.small).frame(width: 38)
            } else if row.state != nil {
                Toggle(isOn: Binding(
                    get: { !row.isOff },
                    set: { enabled in
                        if enabled {
                            Task { await model.turn(item, on: true) }
                        } else {
                            confirmOff()
                        }
                    }
                )) {
                    Text(verbatim: "\(item.name), \(item.label ?? "")")
                }
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(Theme.accent)
                .frame(width: 38)
            }
        }
    }

    private var stateText: LocalizedStringKey {
        switch row.state {
        case .running: "Running"
        case .waiting: "Waiting"
        case .notLoaded: "Not running"
        case .off: "Off"
        case nil: "Unknown"
        }
    }

    private var stateColor: Color {
        if case .running = row.state {
            Theme.good
        } else {
            Theme.text3
        }
    }
}
