import AppKit
import OsinCore
import SwiftUI

/// Cleanup › Clean with AI: run the user's Claude Code or Codex with Osin's tools, follow along, then
/// review what it proposes and move the chosen items to the Trash.
struct AICleanView: View {
    @Environment(AgentRunner.self) private var runner
    @Environment(AIProposalsModel.self) private var proposals
    @AppStorage(Preferences.Key.aiEnabled) private var enabled = false
    @AppStorage(Preferences.Key.aiProvider) private var providerName = AgentRunner.Provider.claude.rawValue
    @State private var notes = ""
    @State private var checking = false

    var body: some View {
        Group {
            if runner.isRunning {
                running
            } else if let proposal = proposals.proposal {
                // Also proposals from the user's own sessions, even with runs turned off here.
                AIProposalReview(proposal: proposal)
            } else if !enabled {
                intro
            } else {
                start
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            if enabled, !runner.detected {
                await runner.detect()
            }
        }
    }

    // MARK: Off

    private var intro: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                IconTile(systemName: "sparkles", tint: Theme.accent, size: 52)
                Text("Let your AI find what to clean").font(.system(size: 24, weight: .bold)).tracking(-0.4)
                Text(
                    // swiftlint:disable:next line_length
                    "Osin can run Claude Code or Codex, if you use one, to look through your home folder like you would ask it in a chat, and propose what to remove."
                )
                .foregroundStyle(Theme.text2)
                .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 12) {
                    point(
                        "lock.shield",
                        "The AI gets only Osin's tools: folder names and sizes, and what Osin knows about them. No file contents, no terminal, no web."
                    )
                    point(
                        "hand.raised",
                        "It can only propose. You review every item, and what you choose goes to the Trash, restorable from History."
                    )
                    point(
                        "network",
                        // swiftlint:disable:next line_length
                        "Folder names and sizes are sent to Anthropic or OpenAI through your own Claude Code or Codex, with the CLI's usual instruction files (CLAUDE.md, AGENTS.md), and count toward your plan's usage. Osin never signs in or keeps a token."
                    )
                }
                .padding(18)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.cardRadius))
                .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).strokeBorder(Theme.border, lineWidth: 1))
                Button("Turn On Clean with AI") {
                    enabled = true
                    Task { await runner.detect() }
                }
                .buttonStyle(PrimaryButtonStyle(large: true))
            }
            .frame(maxWidth: 620, alignment: .leading)
            .padding(40)
            .frame(maxWidth: .infinity)
        }
    }

    private func point(_ icon: String, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).foregroundStyle(Theme.accent).frame(width: 20)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Ready

    private var provider: AgentRunner.Provider {
        let chosen = AgentRunner.Provider(rawValue: providerName) ?? .claude
        return runner.installed[chosen] != nil ? chosen : (runner.installed.keys.sorted { $0.rawValue < $1.rawValue }.first ?? chosen)
    }

    @ViewBuilder private var start: some View {
        if !runner.detected {
            VStack(spacing: 10) {
                ProgressView()
                Text("Looking for Claude Code and Codex…").foregroundStyle(Theme.text2)
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Clean with AI").font(.system(size: 24, weight: .bold)).tracking(-0.4)
                        Text(
                            // swiftlint:disable:next line_length
                            "Osin runs Claude Code or Codex on this Mac, signed in with your own account, and lets it look at folder sizes through Osin. You get a list to review here; nothing is removed until you choose."
                        )
                        .foregroundStyle(Theme.text2)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    if case let .failed(message) = runner.phase {
                        Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.poorText)
                    } else if case .finished(nil) = runner.phase {
                        Label("The AI finished without proposing anything.", systemImage: "info.circle").foregroundStyle(Theme.text2)
                    }
                    steps
                    providers
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Anything to keep or focus on? (optional)").font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.text2)
                        NotesField(
                            placeholder: "For example: don't touch the weather-api project; I don't use Docker any more",
                            text: $notes
                        )
                    }
                    HStack(spacing: 12) {
                        Button("Start with \(provider.title)") { runner.start(provider, notes: notes) }
                            .buttonStyle(PrimaryButtonStyle(large: true))
                            .keyboardShortcut(.defaultAction)
                            .disabled(runner.installed[provider] == nil)
                        Text("Takes a few minutes. You can keep working meanwhile.").font(.system(size: 12)).foregroundStyle(Theme.text3)
                    }
                }
                .frame(maxWidth: 620, alignment: .leading)
                .padding(40)
                .frame(maxWidth: .infinity)
            }
        }
    }

    /// The run, in order: look, propose, decide.
    private var steps: some View {
        VStack(alignment: .leading, spacing: 14) {
            step(
                1,
                "The AI looks around",
                "It sees folder names and sizes and what Osin knows about them. Never file contents or your documents."
            )
            step(2, "It proposes a list", "Each item comes with a reason. Nothing is touched yet.")
            step(3, "You decide", "Untick what you want to keep and move the rest to the Trash. You can restore it from History.")
        }
    }

    private func step(_ number: Int, _ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(verbatim: "\(number)")
                .font(.system(size: 12, weight: .bold)).monospacedDigit()
                .foregroundStyle(Theme.accent)
                .frame(width: 22, height: 22)
                .background(Theme.accent.opacity(0.14), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.semibold)
                Text(detail).foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Which AI runs: both CLIs with what Osin found, the ready ones selectable.
    private var providers: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Your AI").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text2)
                Spacer()
                Button {
                    checking = true
                    Task {
                        await runner.detect()
                        checking = false
                    }
                } label: {
                    HStack(spacing: 6) {
                        if checking {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.clockwise").font(.system(size: 11, weight: .semibold))
                        }
                        Text("Check Again")
                    }
                }
                .buttonStyle(GhostButtonStyle())
                .disabled(checking)
                .padding(.trailing, -8) // the ghost button's own inset; line it up with the card
            }
            VStack(spacing: 0) {
                ForEach(AgentRunner.Provider.allCases) { option in
                    providerRow(option)
                    if option != AgentRunner.Provider.allCases.last {
                        Divider().overlay(Theme.border).padding(.leading, 44)
                    }
                }
            }
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.border, lineWidth: 1))
        }
    }

    private func providerRow(_ option: AgentRunner.Provider) -> some View {
        ProviderRow(
            option: option,
            availability: runner.availability[option] ?? .notFound,
            selected: runner.installed[option] != nil && option == provider
        ) { providerName = option.rawValue }
    }

    // MARK: Running

    private var running: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                ProgressView().controlSize(.small)
                if case let .running(startedAt) = runner.phase {
                    Text("\(provider.title) is looking around · started \(startedAt.formatted(.relative(presentation: .named)))")
                        .foregroundStyle(Theme.text2)
                }
                Spacer()
                Button("Stop") { runner.stop() }
                    .buttonStyle(SecondaryButtonStyle())
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 14)
            Divider().overlay(Theme.border)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(runner.steps) { step in
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: step
                                    .kind == .tool ? "magnifyingglass" : (step.kind == .note ? "info.circle" : "text.bubble"))
                                    .foregroundStyle(step.kind == .tool ? Theme.accent : Theme.text3)
                                    .frame(width: 18)
                                Text(step.text)
                                    .foregroundStyle(step.kind == .message ? Theme.text : Theme.text2)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .id(step.id)
                        }
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: runner.steps.count) { _, _ in
                    if let last = runner.steps.last {
                        withAnimation(Motion.standard) { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }
            }
        }
    }
}

/// The proposal: grouped items with reasons, each with a checkbox, and Move to Trash.
private struct AIProposalReview: View {
    @Environment(AIProposalsModel.self) private var proposals
    @Environment(AgentRunner.self) private var runner
    let proposal: CleanupProposal

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Proposed by \(sourceName)").font(.system(size: 12)).foregroundStyle(Theme.text3)
                        Text(proposal.summary.isEmpty ? String(localized: "Here is what the AI suggests removing.") : proposal.summary)
                            .font(.system(size: 15))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let moved = proposals.movedBytes, moved > 0 {
                        Label(
                            "Moved \(Format.storage(moved)) to the Trash. Empty the Trash to free the space.",
                            systemImage: "checkmark.circle"
                        )
                        .foregroundStyle(Theme.goodText)
                    }
                    if !proposals.failures.isEmpty {
                        Label(
                            "Some items stayed. They are still listed below, so you can try again.",
                            systemImage: "exclamationmark.circle"
                        )
                        .foregroundStyle(Theme.text2)
                        ForEach(proposals.failures) { failure in
                            Text(verbatim: "\(failure.url.lastPathComponent): \(failure.localizedReason)").font(.caption)
                                .foregroundStyle(Theme.text2)
                        }
                    }
                    ForEach(proposals.groups, id: \.name) { group in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(group.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text2)
                            VStack(spacing: 0) {
                                ForEach(group.items) { item in
                                    row(item)
                                    if item.id != group.items.last?.id {
                                        Divider().overlay(Theme.border).padding(.leading, 44)
                                    }
                                }
                            }
                            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.border, lineWidth: 1))
                        }
                    }
                }
                .padding(24)
                .frame(maxWidth: 900, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            Divider().overlay(Theme.border)
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(Format.storage(proposals.selectedBytes)).font(.system(size: 22, weight: .bold)).monospacedDigit()
                    Group {
                        if proposals.waitingCount > 0 {
                            Text(
                                "\(proposals.movableItems.count) items to the Trash · \(proposals.waitingCount) waiting for an app to close"
                            )
                        } else {
                            Text("\(proposals.selectedItems.count) items to the Trash (restorable)")
                        }
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.text2)
                }
                Spacer()
                Button(proposal.items.isEmpty ? "Done" : "Discard") {
                    proposals.discard()
                    runner.reset()
                }
                .buttonStyle(SecondaryButtonStyle(large: true))
                .disabled(proposals.isTrashing)
                if !proposal.items.isEmpty {
                    Button("Move to Trash") { Task { await proposals.moveSelectedToTrash() } }
                        .buttonStyle(PrimaryButtonStyle(large: true))
                        .disabled(proposals.movableItems.isEmpty || proposals.isTrashing)
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 14)
            .background(Theme.surface)
        }
    }

    private var sourceName: String {
        switch proposal.source {
        case "claude": "Claude Code"
        case "codex": "Codex"
        default: String(localized: "your AI session")
        }
    }

    private func row(_ item: CleanupProposal.Item) -> some View {
        let included = !proposals.excluded.contains(item.id)
        return HStack(alignment: .top, spacing: 12) {
            Toggle(isOn: Binding(get: { included }, set: { _ in proposals.toggle(item.id) })) { EmptyView() }
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(proposals.isTrashing)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(URL(fileURLWithPath: item.path).lastPathComponent).fontWeight(.semibold)
                    if let advice = item.advice.flatMap(FolderGuide.Advice.init(rawValue:)) {
                        Text(SpaceColors.adviceText(advice)).font(.system(size: 11)).foregroundStyle(SpaceColors.tint(
                            for: advice,
                            skipped: false
                        ))
                    }
                }
                Text(item.reason).foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true)
                if let app = proposals.blockedBy[item.path] {
                    HStack(spacing: 10) {
                        Label("Waits until \(app) is closed", systemImage: "lock").font(.system(size: 11)).foregroundStyle(Theme.fairText)
                        Button("Quit \(app)") { proposals.quit(app: app) }
                            .buttonStyle(SecondaryButtonStyle())
                    }
                }
                Text(item.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Theme.text3)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 12)
            Text(Format.storage(item.bytes)).monospacedDigit().fontWeight(.semibold)
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)])
            } label: {
                Image(systemName: "magnifyingglass").frame(width: 22, height: 22)
            }
            .buttonStyle(SecondaryButtonStyle())
            .accessibilityLabel(Text("Show in Finder"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .opacity(included ? 1 : 0.55)
    }
}

/// One CLI in "Your AI": selectable when ready, with what Osin found.
private struct ProviderRow: View {
    let option: AgentRunner.Provider
    let availability: AgentRunner.Availability
    let selected: Bool
    let select: () -> Void
    @State private var hovering = false

    private var ready: Bool {
        if case .ready = availability {
            return true
        }
        return false
    }

    var body: some View {
        Button(action: select) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selected ? Theme.accent : Theme.text3)
                    .frame(width: 20)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: option.title).fontWeight(.semibold).foregroundStyle(ready ? Theme.text : Theme.text3)
                    Group {
                        switch availability {
                        case .ready:
                            Text("Ready. Uses the account you signed in with in Terminal.")
                        case .outdated:
                            Text("Too old to be limited to Osin's tools. Update it, then check again.")
                        case .notFound:
                            Text("Not found. Install it and sign in from Terminal (\(option.rawValue)), then check again.")
                        }
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.text2)
                    .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(hovering && ready && !selected ? Theme.hover : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
        .disabled(!ready)
        .onHover { inside in
            withAnimation(HoverMotion.animation(entering: inside)) { hovering = inside }
        }
    }
}

/// A multi-line field in Osin's style: surface fill, quiet border, accent outline while typing.
private struct NotesField: View {
    let placeholder: LocalizedStringKey
    @Binding var text: String
    @FocusState private var focused: Bool
    @State private var hovering = false

    var body: some View {
        TextField("", text: $text, axis: .vertical)
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .lineLimit(3 ... 6)
            .focused($focused)
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text(placeholder)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.text3)
                        .allowsHitTesting(false)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        focused ? Theme.accent.opacity(0.7) : (hovering ? Theme.borderHover : Theme.border),
                        lineWidth: focused ? 1.5 : 1
                    )
            )
            .focusEffectDisabled()
            .contentShape(Rectangle())
            .onTapGesture { focused = true }
            .onHover { inside in
                withAnimation(HoverMotion.animation(entering: inside)) { hovering = inside }
            }
            .animation(.easeOut(duration: 0.15), value: focused)
    }
}
