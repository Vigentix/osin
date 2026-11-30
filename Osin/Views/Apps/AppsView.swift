import AppKit
import OsinCore
import SwiftUI

/// Apps: installed apps by size, and uninstalling one with what it left in the Library folders.
/// Everything goes to the Trash and can be restored from History.
struct AppsView: View {
    enum Filter: Hashable {
        case all
        case unused
    }

    @Environment(AppsModel.self) private var model
    @State private var filter: Filter = .all
    @State private var dropTargeted = false
    @FocusState private var searchFocused: Bool

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: "Apps", subtitle: summary) {
                SegmentedPicker(options: [(Filter.all, "All"), (Filter.unused, "Not used in 90 days")], selection: $filter)
                searchField(text: $model.query)
            }
            if !model.loaded {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Measuring your apps…").foregroundStyle(Theme.text2)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(alignment: .top, spacing: 16) {
                    list
                    if let app = model.selected {
                        AppDetail(app: app)
                            .id(app.id)
                            .transition(.opacity.combined(with: .offset(x: 6)))
                            .frame(width: 400)
                    }
                }
            }
        }
        .padding(.horizontal, 32)
        .padding(.vertical, 28)
        .motion(Motion.standard, value: model.selectedID)
        .onChange(of: filter) { _, value in model.unusedOnly = value == .unused }
        .task {
            if !model.loaded {
                await model.load()
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            urls.forEach(model.add)
            return !urls.isEmpty
        } isTargeted: { dropTargeted = $0 }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .padding(12)
                    .allowsHitTesting(false)
            }
        }
        .background {
            Button("") { searchFocused = true }.keyboardShortcut("f").opacity(0).accessibilityHidden(true)
        }
    }

    private var summary: String? {
        guard model.loaded else { return nil }
        let total = model.apps.reduce(0) { $0 + $1.bytes }
        return String(localized: "\(model.apps.count) apps · \(Format.storage(total)) · drop an app here to uninstall it")
    }

    private func searchField(text: Binding<String>) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.text3).accessibilityHidden(true)
            TextField("Search apps", text: text)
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

    private var list: some View {
        let apps = model.visibleApps
        let largest = Double(max(apps.map(\.bytes).max() ?? 1, 1))
        return VStack(spacing: 0) {
            // Shown here whenever that app's own detail is not on screen (it is gone, or another app is selected).
            if let outcome = model.outcome, outcome.appID != model.selectedID {
                HStack(alignment: .top, spacing: 8) {
                    UninstallSummary(outcome: outcome.result)
                    Spacer(minLength: 8)
                    Button {
                        model.dismissOutcome()
                    } label: {
                        Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                    }
                    .buttonStyle(GhostButtonStyle())
                    .accessibilityLabel(Text("Dismiss"))
                }
                .padding(10)
            }
            if let error = model.dropError {
                Label(error, systemImage: "exclamationmark.triangle").font(.system(size: 12)).foregroundStyle(Theme.fairText)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if apps.isEmpty {
                Text(model.unusedOnly ? "No app has gone unused for 90 days." : "No apps match.")
                    .foregroundStyle(Theme.text2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(apps) { app in
                            row(app, selected: app.id == model.selectedID, largest: largest)
                        }
                    }
                }
            }
            Text("Apple's apps are not listed: macOS keeps them. Last used comes from Spotlight.")
                .font(.system(size: 11))
                .foregroundStyle(Theme.text3)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.cardRadius))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).strokeBorder(Theme.border, lineWidth: 1))
    }

    private func row(_ app: InstalledApp, selected: Bool, largest: Double) -> some View {
        HoverRowButton(selected: selected) {
            model.select(app)
        } label: { _ in
            HStack(spacing: 12) {
                AppAvatar(name: app.name, bundlePath: app.url.path, size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(app.name).fontWeight(.semibold).lineLimit(1)
                    Text(AppsText.lastUsed(app.lastUsed)).font(.system(size: 11)).foregroundStyle(Theme.text3)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: 4) {
                    Text(Format.storage(app.bytes)).monospacedDigit().fontWeight(.semibold)
                    Capsule().fill(Theme.border).frame(width: 90, height: 4).overlay(alignment: .leading) {
                        Capsule().fill(Theme.accent.opacity(0.7)).frame(width: max(4, 90 * Double(app.bytes) / largest), height: 4)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
    }
}

enum AppsText {
    static func lastUsed(_ date: Date?) -> String {
        guard let date else { return String(localized: "Last used: unknown") }
        return String(localized: "Last used \(date.formatted(.relative(presentation: .named)))")
    }

    // swiftlint:disable:next cyclomatic_complexity
    static func kind(_ kind: AppLeftover.Kind) -> String {
        switch kind {
        case .appSupport: String(localized: "App data")
        case .caches: String(localized: "Cache")
        case .preferences: String(localized: "Settings")
        case .savedState: String(localized: "Saved windows")
        case .webData: String(localized: "Web data")
        case .logs: String(localized: "Logs")
        case .launchAgent: String(localized: "Login item")
        case .cookies: String(localized: "Cookies")
        case .containers: String(localized: "App container")
        case .groupContainers: String(localized: "Shared container")
        case .appScripts: String(localized: "Scripts")
        case .systemSupport: String(localized: "App data for all users")
        case .systemLaunchItem: String(localized: "Background service")
        case .systemPreferences: String(localized: "Settings for all users")
        case .helperTool: String(localized: "Helper tool")
        }
    }
}

/// The selected app: what goes with it, and Uninstall.
private struct AppDetail: View {
    let app: InstalledApp
    @Environment(AppsModel.self) private var model
    @State private var confirming = false
    @State private var copied = false

    var body: some View {
        let leftovers = model.leftovers[app.id]
        let home = (leftovers ?? []).filter { !$0.isSystem }
        let system = (leftovers ?? []).filter(\.isSystem)
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    if let outcome = model.outcome, outcome.appID == app.id {
                        result(outcome.result)
                    }
                    if model.isRunning(app) {
                        notice("lock", String(localized: "\(app.name) is open. Quit it before uninstalling.")) {
                            Button("Quit \(app.name)") { model.quit(app) }.buttonStyle(SecondaryButtonStyle())
                        }
                    }
                    if case let .homebrew(cask) = app.source {
                        homebrewNote(cask)
                    }
                    section(String(localized: "Goes to the Trash with the app")) {
                        if leftovers == nil {
                            ProgressView().controlSize(.small).padding(12)
                        } else if home.isEmpty {
                            Text("Nothing else found in your Library folder.").font(.system(size: 12)).foregroundStyle(Theme.text2)
                                .padding(12)
                        } else {
                            ForEach(home) { leftover in
                                leftoverRow(leftover)
                                if leftover.id != home.last?.id {
                                    Divider().overlay(Theme.border).padding(.leading, 40)
                                }
                            }
                        }
                    }
                    if !model.containersIncluded.contains(app.id), leftovers != nil {
                        containersNote
                    }
                    if !system.isEmpty {
                        section(String(localized: "For all users (not removed)")) {
                            ForEach(system) { leftover in
                                systemRow(leftover)
                            }
                        }
                        Text("Removing these needs an administrator. Show them in Finder to remove them yourself.")
                            .font(.system(size: 11)).foregroundStyle(Theme.text3)
                    }
                }
                .padding(18)
            }
            Divider().overlay(Theme.border)
            footer
        }
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.cardRadius))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).strokeBorder(Theme.border, lineWidth: 1))
        .confirmationDialog(Text("Uninstall \(app.name)?"), isPresented: $confirming) {
            Button("Move to Trash", role: .destructive) { Task { await model.uninstall(app) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "\(app.name) and \(model.chosenLeftovers(for: app).count) items it left go to the Trash. You can restore them from History."
            )
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            AppAvatar(name: app.name, bundlePath: app.url.path, size: 52)
            VStack(alignment: .leading, spacing: 3) {
                Text(app.name).font(.system(size: 18, weight: .bold)).lineLimit(2)
                Text(verbatim: [app.version.map { "v\($0)" }, app.bundleID].compactMap(\.self).joined(separator: " · "))
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.text3).lineLimit(1).truncationMode(.middle)
                HStack(spacing: 8) {
                    Text(AppsText.lastUsed(app.lastUsed))
                    switch app.source {
                    case .appStore: Text("App Store")
                    case .homebrew: Text("Homebrew")
                    case .other: EmptyView()
                    }
                }
                .font(.system(size: 12)).foregroundStyle(Theme.text2)
            }
        }
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text2)
            VStack(spacing: 0) { content() }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.background.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.border, lineWidth: 1))
        }
    }

    private func leftoverRow(_ leftover: AppLeftover) -> some View {
        let included = !model.excluded.contains(leftover.id)
        return HStack(alignment: .top, spacing: 10) {
            Toggle(isOn: Binding(get: { included }, set: { isOn in
                if isOn {
                    model.excluded.remove(leftover.id)
                } else {
                    model.excluded.insert(leftover.id)
                }
            })) { EmptyView() }
                .toggleStyle(.checkbox)
                .labelsHidden()
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(AppsText.kind(leftover.kind)).fontWeight(.medium)
                    if leftover.match == .name {
                        Text("matched by name").font(.system(size: 11)).foregroundStyle(Theme.fairText)
                    }
                }
                Text(leftover.url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.text3)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Text(Format.storage(leftover.bytes)).font(.system(size: 12)).monospacedDigit().foregroundStyle(Theme.text2)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .opacity(included ? 1 : 0.55)
    }

    private func systemRow(_ leftover: AppLeftover) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(AppsText.kind(leftover.kind)).fontWeight(.medium)
                Text(verbatim: leftover.url.path).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.text3)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([leftover.url])
            } label: {
                Image(systemName: "magnifyingglass").frame(width: 20, height: 20)
            }
            .buttonStyle(SecondaryButtonStyle())
            .accessibilityLabel(Text("Show in Finder"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private var containersNote: some View {
        notice(
            "shield.lefthalf.filled",
            String(localized: "App containers are not included yet. Looking at them may make macOS ask for permission once.")
        ) {
            Button("Include Containers") { Task { await model.loadLeftovers(for: app, askForContainers: true) } }
                .buttonStyle(SecondaryButtonStyle())
        }
    }

    private func homebrewNote(_ cask: String) -> some View {
        let command = "brew uninstall --zap --cask \(cask)"
        return VStack(alignment: .leading, spacing: 8) {
            Text(
                "Installed with Homebrew. Uninstalling here leaves Homebrew thinking it is still installed; this command removes it the Homebrew way:"
            )
            .font(.system(size: 12)).foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Text(verbatim: command).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(Theme.background, in: RoundedRectangle(cornerRadius: 6))
                Button(copied ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(command, forType: .string)
                    copied = true
                }
                .buttonStyle(SecondaryButtonStyle())
            }
        }
    }

    private func notice(_ icon: String, _ text: String, @ViewBuilder action: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(text, systemImage: icon).font(.system(size: 12)).foregroundStyle(Theme.fairText)
                .fixedSize(horizontal: false, vertical: true)
            action()
        }
    }

    @ViewBuilder private func result(_ outcome: UninstallOutcome) -> some View {
        if let failure = outcome.appFailure {
            VStack(alignment: .leading, spacing: 8) {
                Label(failure.localizedReason, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.poorText)
                    .fixedSize(horizontal: false, vertical: true)
                if failure.kind == .appManagementNeeded {
                    Text("Allow Osin under Privacy & Security › App Management, or let Finder move it (Finder may ask for your password).")
                        .font(.system(size: 12)).foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button("Open App Management") { AppsModel.openAppManagementSettings() }.buttonStyle(SecondaryButtonStyle())
                        Button("Use Finder") { Task { await model.uninstall(app, useFinder: true) } }.buttonStyle(SecondaryButtonStyle())
                    }
                }
            }
        } else {
            UninstallSummary(outcome: outcome)
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(Format.storage(model.totalBytes(for: app))).font(.system(size: 20, weight: .bold)).monospacedDigit()
                Text("App and \(model.chosenLeftovers(for: app).count) items it left").font(.system(size: 11)).foregroundStyle(Theme.text2)
            }
            Spacer()
            Button("Uninstall") { confirming = true }
                .buttonStyle(PrimaryButtonStyle(large: true))
                .disabled(model.isRunning(app) || model.isUninstalling || model.leftovers[app.id] == nil)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }
}

/// What uninstalling did: moved, kept because another copy is installed, and anything that stayed.
private struct UninstallSummary: View {
    let outcome: UninstallOutcome

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let failure = outcome.appFailure {
                Label(
                    "\(failure.url.deletingPathExtension().lastPathComponent): \(failure.localizedReason)",
                    systemImage: "exclamationmark.triangle"
                )
                .foregroundStyle(Theme.poorText)
            }
            if outcome.movedBytes > 0 {
                Label(
                    "Moved \(Format.storage(outcome.movedBytes)) to the Trash. Restore it from History if you need it back.",
                    systemImage: "checkmark.circle"
                )
                .foregroundStyle(Theme.goodText)
            }
            if let other = outcome.otherCopy {
                Text("Its settings and data were kept: another copy is installed at \(other.path).")
                    .foregroundStyle(Theme.text2)
            }
            ForEach(outcome.leftovers.failures) { failure in
                Text(verbatim: "\(failure.url.lastPathComponent): \(failure.localizedReason)").font(.caption).foregroundStyle(Theme.text2)
            }
        }
        .font(.system(size: 12))
        .fixedSize(horizontal: false, vertical: true)
    }
}
