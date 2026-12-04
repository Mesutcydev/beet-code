import AppKit
import SwiftUI

// MARK: - Steps
//
// One step model for the transcript's quiet step list and the agent lane, so
// the two always agree about what ran, what is running and what waits.

struct HyStep: Identifiable, Equatable {
    let id: String
    let label: String
    let meta: String
    let state: HyNode.State

    static func verb(for tool: String) -> String {
        switch tool {
        case "read_file", "list_directory", "find_files", "glob": "Read"
        case "search": "Search"
        case "write_file", "move_file", "apply_patch": "Edit"
        case "run_command": "Run"
        case "build_diagnostics", "sim_build_run", "macos_build_run": "Build"
        case "apple_ship": "Ship"
        case "task": "Delegate"
        default: tool.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    /// "Read" + "GGUFEngine.swift", unless the summary already says "Edit …".
    static func label(tool: String, summary: String) -> String {
        let verb = verb(for: tool)
        let first = summary.split(separator: " ", maxSplits: 1).first.map(String.init) ?? ""
        return first.caseInsensitiveCompare(verb) == .orderedSame ? summary : verb + " " + summary
    }

    /// Steps for a run of transcript items. The last call is "now" while the
    /// agent runs; a failed result marks its call.
    static func steps(from items: [AgentSessionController.TranscriptItem], running: Bool) -> [HyStep] {
        var failed = Set<UUID>()
        var finished = Set<UUID>()
        for item in items {
            if case .toolResult(let id, _, let didFail, _) = item.kind {
                finished.insert(id)
                if didFail { failed.insert(id) }
            }
        }
        var steps: [HyStep] = []
        for item in items {
            switch item.kind {
            case .toolCall(let call):
                let state: HyNode.State = failed.contains(call.id) ? .failed
                    : finished.contains(call.id) ? .done : (running ? .now : .done)
                steps.append(HyStep(id: item.id.uuidString,
                                    label: label(tool: call.name, summary: call.summary),
                                    meta: failed.contains(call.id) ? "Failed" : "",
                                    state: state))
            case .reasoning(let text):
                if steps.last?.id.hasPrefix("think-") == true { continue }
                steps.append(HyStep(id: "think-" + item.id.uuidString,
                                    label: AgentActivityCard.reasoningPreview(text),
                                    meta: "Thought", state: .done))
            default:
                break
            }
        }
        return steps
    }

    static func steps(from plan: [AgentSessionController.PlanEntry]) -> [HyStep] {
        plan.map { entry in
            HyStep(id: "plan-" + entry.step, label: entry.step, meta: "",
                   state: entry.isComplete ? .done : entry.isInProgress ? .now : .todo)
        }
    }
}

/// Rows 28 = 20 + 2 × 4; node 16; label 13 / 20; meta caption on the right.
struct HyStepRow: View {
    let step: HyStep
    var tall = false

    var body: some View {
        HStack(spacing: 12) {
            HyNode(state: step.state)
            Text(step.label)
                .font(.system(size: 13))
                .foregroundStyle(step.state == .now ? Hy.text : Hy.text2)
                // The lane is narrow: two lines there, one in the transcript.
                .lineLimit(tall ? 2 : 1)
                .truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: tall)
                .hyShimmer(step.state == .now)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !step.meta.isEmpty {
                Text(step.meta)
                    .font(.system(size: 11))
                    .foregroundStyle(step.state == .failed ? Hy.bad : Hy.text3)
                    .lineLimit(1)
            }
        }
        .frame(minHeight: tall ? 40 : 28)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(step.label), \(accessibilityState)")
    }

    private var accessibilityState: String {
        switch step.state {
        case .done: "done"
        case .now: "running"
        case .wait: "waiting for you"
        case .skip: "skipped"
        case .failed: "failed"
        case .todo: "to do"
        }
    }
}

// MARK: - Title pill

/// The window's one title: search glyph, chat title, a live dot while the
/// agent works, ⌘K. Opens the chat and command switcher.
struct HyTitlePill: View {
    let title: String
    let live: Bool
    let compact: Bool
    /// Changes with the theme so the pill redraws with it.
    var themeKey = ""
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Hy.text3)
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(activeState == .inactive ? Hy.text2 : Hy.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if live { HyLiveDot() }
                if !compact { HyKbd(text: "⌘K") }
            }
            .padding(.leading, 14)
            .padding(.trailing, 8)
            // 36: the height of the native toolbar glass on either side.
            .frame(height: 36)
            .background(Capsule().fill(Hy.oled ? Color.clear : (hovering ? Hy.text.opacity(0.14) : Hy.sel)))
            .overlay(Capsule().strokeBorder(Hy.oled ? Hy.line2 : .clear, lineWidth: 0.5))
            .contentShape(Capsule())
        }
        .buttonStyle(HyTactilePressStyle(pressedScale: 0.985))
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : Hy.Motion.hover, value: hovering)
        .help("Switch chat or run a command (⌘K)")
        .accessibilityLabel("\(title). Switch chat or run a command")
        .accessibilityIdentifier("command-palette-toggle")
    }
}

// MARK: - Deck status

/// The deck's foot: a live dot, the model and where it runs, plus Settings.
struct HyDeckStatus: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var sessions: AgentSessionController
    var onModels: () -> Void
    var onDevices: () -> Void
    var onSettings: () -> Void
    var settingsSelected = false
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 4) {
            Menu {
                Button("Models & connections…", action: onModels)
                Button("Devices", action: onDevices)
            } label: {
                HStack(spacing: 8) {
                    HyPulseDot(color: dotColor, live: isLive)
                    // The model's full name gets its own line; where it runs
                    // and the project sit under it.
                    VStack(alignment: .leading, spacing: 0) {
                        Text(modelName)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Hy.text)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if !detail.isEmpty {
                            Text(detail)
                                .font(.system(size: 11))
                                .foregroundStyle(Hy.text3)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .frame(height: 40)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Hy.oled ? Color.clear : (hovering ? Hy.sel : Hy.hover)))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Hy.oled ? Hy.line : .clear, lineWidth: 0.5))
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .onHover { hovering = $0 }
            .help("Model and connections")
            .accessibilityLabel("Model: \(modelName). \(detail)")

            Button(action: onSettings) { Image(systemName: "gearshape") }
                .buttonStyle(HyIconButtonStyle(size: 40, radius: 6, isOn: settingsSelected))
                .help("Settings (⌘,)")
                .accessibilityLabel("Settings")
        }
    }

    private var modelName: String {
        switch appState.enginePhase {
        case .ready(let name), .loading(let name): name
        case .failed: "Model failed"
        case .idle: appState.remoteSessionRunning ? "Remote" : "No model"
        }
    }

    private var detail: String {
        var parts: [String] = []
        if case .loading = appState.enginePhase { parts.append("Loading") }
        if case .ready = appState.enginePhase { parts.append("Ready") }
        if let workspace = sessions.workspaceURL { parts.append(workspace.lastPathComponent) }
        return parts.joined(separator: " · ")
    }

    private var dotColor: Color {
        switch appState.enginePhase {
        case .ready: Hy.ok
        case .loading: Hy.warn
        case .failed: Hy.bad
        case .idle: Hy.text3
        }
    }

    // ponytail: pulse only while loading. A loaded model sitting idle is
    // steady state; a forever-pulsing ring kept the window animating.
    private var isLive: Bool {
        if case .loading = appState.enginePhase { return true }
        return false
    }
}

// MARK: - Agent lane

/// Theater's right lane: the run as steps, the context it uses, and what it
/// changed. Docks at 1168 and floats over the conversation below that.
struct HyAgentLane: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject var sessions: AgentSessionController
    var topInset: CGFloat
    var onReview: () -> Void
    var onClose: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Agent")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Hy.text)
                Spacer(minLength: 4)
                Text(stateLabel)
                    .font(.system(size: 11))
                    .foregroundStyle(stateTint)
                if let onClose {
                    Button(action: onClose) { Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)) }
                        .buttonStyle(HyIconButtonStyle(size: 24, radius: 6))
                        .accessibilityLabel("Close agent lane")
                }
            }
            .frame(height: 40)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if steps.isEmpty {
                        Text(sessions.isRunning ? "Starting…" : "Steps appear here while Vamp works.")
                            .font(.system(size: 13))
                            .foregroundStyle(Hy.text3)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.vertical, 8)
                    } else {
                        ForEach(steps) { step in
                            HyStepRow(step: step, tall: true)
                                .transition(.hySlide(.trailing))
                        }
                    }
                }
                .animation(Hy.Motion.out(), value: steps.map(\.id))
            }
            .scrollIndicators(.never)
            .frame(maxHeight: .infinity, alignment: .top)

            sep
            contextGauge
            if sessions.workspaceURL != nil {
                sep
                HStack(spacing: 8) {
                    Button("Undo checkpoint") { sessions.undoLastCheckpoint() }
                        .buttonStyle(HyButtonStyle(kind: .tint))
                        .frame(maxWidth: .infinity)
                    Button("Review", action: onReview)
                        .buttonStyle(HyButtonStyle(kind: .fill))
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .padding(.top, topInset)
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
        .frame(maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Agent lane")
    }

    private var sep: some View {
        Rectangle().fill(Hy.line2).frame(height: 0.5).padding(.vertical, 4)
    }

    private var steps: [HyStep] {
        var result: [HyStep]
        if !sessions.livePlan.isEmpty {
            result = HyStep.steps(from: sessions.livePlan)
        } else {
            let transcript = sessions.transcript
            let start = transcript.lastIndex(where: { if case .user = $0.kind { true } else { false } })
                .map { transcript.index(after: $0) } ?? transcript.startIndex
            result = HyStep.steps(from: Array(transcript[start...]), running: sessions.isRunning)
        }
        if let approval = sessions.pendingApproval {
            result.append(HyStep(id: "approval", label: HyStep.label(tool: approval.invocation.name, summary: approval.invocation.summary), meta: "Needs your OK", state: .wait))
        } else if sessions.pendingQuestion != nil {
            result.append(HyStep(id: "question", label: "Answer a question", meta: "Needs you", state: .wait))
        } else if sessions.pendingPlan != nil {
            result.append(HyStep(id: "plan", label: "Review the plan", meta: "Needs you", state: .wait))
        }
        return result
    }

    private var stateLabel: String {
        switch sessions.currentPhase {
        case .idle: "Idle"
        case .planning: "Planning"
        case .awaitingPlanApproval: "Plan ready"
        case .working: "Working"
        case .awaitingApproval: "Waiting for you"
        case .awaitingQuestion: "Question"
        case .verifying: "Verifying"
        case .finished: "Done"
        }
    }

    private var stateTint: Color {
        switch sessions.currentPhase {
        case .awaitingApproval, .awaitingPlanApproval, .awaitingQuestion: Hy.warn
        case .finished: Hy.ok
        default: Hy.text3
        }
    }

    private var usedTokens: Int {
        appState.lastEngineStats.promptTokens + appState.lastEngineStats.generatedTokens
    }

    private var contextWindow: Int { max(1, sessions.contextWindowHandler() ?? 32_768) }

    private var contextGauge: some View {
        let fraction = min(1, Double(usedTokens) / Double(contextWindow))
        return HStack(spacing: 12) {
            ZStack {
                Circle().stroke(Hy.line2, lineWidth: 4)
                Circle().trim(from: 0, to: fraction)
                    .stroke(Hy.accent, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(Hy.Motion.out(Hy.Motion.t5), value: fraction)
            }
            .frame(width: 32, height: 32)
            .padding(4)
            VStack(alignment: .leading, spacing: 0) {
                Text(usedTokens > 0 ? Self.tokens(usedTokens) + " tokens" : "No tokens yet")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Hy.text)
                Text("of a \(Self.tokens(contextWindow)) context")
                    .font(.system(size: 11))
                    .foregroundStyle(Hy.text3)
            }
        }
        .accessibilityElement(children: .combine)
    }

    static func tokens(_ count: Int) -> String {
        count >= 1000 ? String(format: count >= 10_000 ? "%.0fk" : "%.1fk", Double(count) / 1000) : "\(count)"
    }
}

/// The dimmed layer under a floating panel: a real button, so a click,
/// VoiceOver and Full Keyboard Access all close the panel.
struct HyScrim: View {
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Hy.scrim.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

extension ToolbarContent {
    /// The pill draws its own capsule; on macOS 26 the toolbar would add a
    /// glass one behind the whole item, spacer included.
    @ToolbarContentBuilder
    func hySharedBackgroundHidden() -> some ToolbarContent {
        if #available(macOS 26.0, *) {
            sharedBackgroundVisibility(.hidden)
        } else {
            self
        }
    }
}
