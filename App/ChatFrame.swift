import AppKit
import SwiftUI

// MARK: - Instrument frame
//
// The window is a device with an even 46pt frame: left rail, top tab strip,
// right control column, and the bottom key bar all share one thickness. The
// middle is the chat — the writing well belongs to the middle, while every
// button lives on the frame, each under its own sliding cap.

enum ChatFrameMetrics {
    /// Every frame bar is the same thickness as the navigation rail, so the
    /// window reads as one device with an even bezel.
    static let columnWidth: CGFloat = InstrumentScale.bar
    static let barHeight: CGFloat = InstrumentScale.bar
    /// The writing well in the middle of the device.
    static let inputMinHeight: CGFloat = 72
    /// Below this content width the key row is split into two rows: the
    /// single row needs ~455–535 pt, and the minimum window leaves ~400 pt.
    static let keyRowCompactWidth: CGFloat = 620
}

// MARK: - Middle: the writing well

/// The middle of the device: one large recessed well for the draft. No keys
/// live in here — the caret and the text are the only things inside, and the
/// well grows with real content.
struct ChatInputWell: View {
    @Environment(\.workspaceWindowID) private var workspaceWindowID
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var controller: AgentSessionController
    @ObservedObject private var settings = SettingsStore.shared
    var store: ComposerStore

    @State private var showsTurnContext = false
    @FocusState private var editorFocused: Bool
    /// Whether the resident engine can see image bytes itself (a GGUF model
    /// launched with a staged mmproj). Drives the attachment lane's label so
    /// the user knows if a picture will be seen or only described.
    @State private var engineSeesImages = false
    /// Measured content width of the composer; drives the key-row layout.
    @State private var availableWidth: CGFloat = 800

    /// Theater's composer: mode tabs on top, one raised card, a flat
    /// progress line while the agent runs, the hint underneath.
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !store.attachments.isEmpty {
                attachmentLane.transition(.hyRise)
            }
            card
            hintRow
        }
        .animation(Hy.Motion.spring, value: store.attachments.map(\.id))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { availableWidth = $0 }
        // Ask the resident engine once per attachment change whether images
        // reach it as pixels (projector loaded) or as a sidecar description.
        .task(id: store.attachments.map(\.id)) {
            guard store.attachments.contains(where: { $0.isImage }) else {
                engineSeesImages = false
                return
            }
            engineSeesImages = await appState.engine.supportsImageInput
        }
        // The window's first key view would otherwise be the deck's search
        // field; the composer is where a new window should start.
        .task {
            try? await Task.sleep(for: .milliseconds(200))
            editorFocused = true
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Message composer")
    }

    private enum ComposerMode: String, CaseIterable, Identifiable {
        case auto = "Auto", plan = "Plan", goal = "Goal"
        var id: String { rawValue }
        var help: String {
            switch self {
            case .auto: AgentMode.auto.help
            case .plan: "Propose a plan and wait for your approval before working."
            case .goal: AgentMode.goal.help
            }
        }
    }

    private var currentMode: ComposerMode {
        if settings.agentMode == .goal { return .goal }
        return settings.planMode ? .plan : .auto
    }

    private func select(_ mode: ComposerMode) {
        switch mode {
        case .auto: settings.agentMode = .auto; settings.planMode = false
        case .plan: settings.agentMode = .auto; settings.planMode = true
        case .goal: settings.agentMode = .goal; settings.planMode = false
        }
    }

    /// AUTO / PLAN / GOAL as one switch cut into the chassis: the chosen
    /// position is the inverted plate with its LED lit.
    private var modeSwitch: some View {
        HStack(spacing: 2) {
            ForEach(ComposerMode.allCases) { mode in
                let on = currentMode == mode
                Button { withAnimation(Hy.Motion.spring) { select(mode) } } label: {
                    HStack(spacing: 6) {
                        FieldLED(color: Hy.accent, lit: on, size: 5)
                        Text(mode.rawValue.uppercased())
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .tracking(0.8)
                    }
                    .foregroundStyle(on ? Hy.plateInk : Hy.text2)
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(on ? Hy.plate : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(mode.help)
                .accessibilityLabel("\(mode.rawValue) mode")
                .accessibilityAddTraits(on ? [.isSelected] : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Hy.track))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Mode")
    }

    /// The Field Unit chassis: mode switch and status on top, the draft in a
    /// recessed slot, the key deck underneath.
    private var card: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let slot = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                modeSwitch
                Spacer(minLength: 8)
                statusReadout
            }
            editor
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(minHeight: 64, alignment: .topLeading)
                .background(slot.fill(Hy.track))
                .overlay(slot.strokeBorder(editorFocused ? Hy.accent : Hy.line,
                                           lineWidth: editorFocused ? 1.5 : 1)
                    .allowsHitTesting(false))
                .contentShape(slot)
                .onTapGesture { editorFocused = true }
                .animation(Hy.Motion.hover, value: editorFocused)
            keyRow
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(shape.fill(Hy.chassis))
        .background(shape.fill(Hy.keyLip).offset(y: 2))
        .overlay(shape.strokeBorder(Hy.keyRim, lineWidth: 1).allowsHitTesting(false))
        .shadow(color: Hy.shadow, radius: 10, y: 6)
        .defaultFocus($editorFocused, true)
    }

    private var isWaiting: Bool {
        controller.pendingApproval != nil || controller.pendingQuestion != nil || controller.pendingPlan != nil
    }

    /// Truthful run state: the scanner sweeps while the agent works (amber
    /// while it waits for you), otherwise one LED says whether a model is up.
    private var statusReadout: some View {
        HStack(spacing: 8) {
            if controller.isRunning || isWaiting {
                FieldScanner(segments: 7, height: 6, lit: isWaiting ? Hy.warn : Hy.accent)
                    .frame(width: 64)
                    .transition(.opacity)
            } else {
                FieldLED(color: Hy.led, lit: appState.isModelReady)
            }
            FieldPrint(text: statusWord, color: Hy.text2)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Status: \(statusWord)")
    }

    private var statusWord: String {
        if isWaiting { return "Waiting on you" }
        if controller.isRunning { return "Running" }
        return appState.isModelReady ? "Ready" : "No model"
    }

    /// One row under the draft: attach, context and model on the leading side,
    /// the context ring and the single primary action on the trailing side.
    private var keyRow: some View {
        let populated = !store.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        // One family of quiet 32 pt controls on one line: what the message
        // carries on the left, the model in the middle taking the free width,
        // then the turn's options, the context ring and the one action.
        return HStack(spacing: 6) {
            Button(action: attachFiles) { keyGlyph("plus") }
                .buttonStyle(FieldKeyStyle())
                .help("Attach files")
                .accessibilityLabel("Attach files")
            Button { showsTurnContext = true } label: { keyGlyph("at") }
                .buttonStyle(FieldKeyStyle(tone: showsTurnContext ? .plate : .key))
                .help("Roles and context for this turn")
                .accessibilityLabel("Context")
                .popover(isPresented: $showsTurnContext) { IntentPicker(store: store).background(Hy.raise) }
            ModelSelectionPill(plainStyle: true)
                .layoutPriority(1)
            Spacer(minLength: 4)
            projectIcon
            toolsIcon
            if !compactRow { contextRing.padding(.horizontal, 4) }
            if controller.isRunning && populated {
                Button { _ = store.queue() } label: {
                    Text("QUEUE")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .tracking(0.8)
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                }
                    .buttonStyle(FieldKeyStyle())
                    .disabled(!store.canQueue)
                    .help("Queue this follow-up; it runs when the current turn finishes")
                    .accessibilityIdentifier("queue-follow-up")
                    .contextMenu {
                        Button("Steer current work") { _ = store.steer() }.disabled(!store.canSteer)
                    }
            }
            sendKey
        }
    }

    private func keyGlyph(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 13, weight: .medium))
            .frame(width: 32, height: 30)
    }

    private var contextRing: some View {
        let fraction = min(1, max(0, store.estimate.utilization ?? 0))
        return HStack(spacing: 4) {
            ZStack {
                Circle().stroke(Hy.track, lineWidth: 2)
                Circle().trim(from: 0, to: fraction)
                    .stroke(fraction > 0.85 ? Hy.warn : Hy.text2, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 14, height: 14)
            Text(HyAgentLane.tokens(store.estimate.requestTokens))
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(Hy.text3)
                .monospacedDigit()
        }
        .help(store.estimate.contextWindow.map { "≈\(store.estimate.requestTokens) of \($0) context tokens" }
              ?? "≈\(store.estimate.requestTokens) tokens")
        .accessibilityElement(children: .combine)
        .accessibilityLabel("About \(store.estimate.requestTokens) tokens in context")
    }

    /// The composer's honest status line, or the key hint when nothing is wrong.
    private var hintRow: some View {
        Group {
            if let composerNote {
                Text(composerNote)
                    .font(.system(size: 11))
                    .foregroundStyle(composerNoteIsFault ? Hy.warn : Hy.text3)
            } else {
                FieldPrint(text: keyHint, color: Hy.text3, size: 9.5)
            }
        }
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity)
            .frame(height: 16)
            .accessibilityLabel(composerNote.map { "Composer status: \($0)" } ?? keyHint)
    }

    private var keyHint: String {
        if controller.isRunning { return "Esc stops · ⌘. stops from anywhere" }
        return settings.enterSends ? "Return sends · ⇧Return adds a line" : "⌘Return sends · Return adds a line"
    }

    /// Below this the menus collapse; the editor still needs its full width.
    private var compactRow: Bool {
        availableWidth < ChatFrameMetrics.keyRowCompactWidth
    }

    private var editor: some View {
        TextField("", text: Binding(get: { store.prompt }, set: { store.prompt = $0 }),
                  prompt: Text(controller.isRunning ? "Add a follow-up…" : "Ask Vamp to build, fix or explain…")
                      .foregroundStyle(Hy.text3),
                  axis: .vertical)
            .textFieldStyle(.plain)
            .lineLimit(2...8)
            .fixedSize(horizontal: false, vertical: true)
            .font(.system(size: 16))
            .lineSpacing(4)
            .foregroundStyle(Hy.text)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .accessibilityLabel("Task description")
            .focused($editorFocused)
            .onKeyPress(phases: .down) { press in
                if press.key == .escape && controller.isRunning {
                    controller.stop()
                    return .handled
                }
                if press.key == .return,
                   let editor = NSApp.keyWindow?.firstResponder as? NSTextView {
                    if editor.hasMarkedText() { return .ignored }
                    if press.modifiers == .shift || press.modifiers == .option
                        || (press.modifiers.isEmpty && !settings.enterSends) {
                        editor.insertNewlineIgnoringFieldEditor(nil)
                        return .handled
                    }
                }
                if ShortcutBinding(rawValue: settings.sendShortcut).matches(press) {
                    _ = store.submit()
                    return .handled
                }
                if press.key == .return && press.modifiers.contains(.command) {
                    _ = store.submit()
                    return .handled
                }
                if press.key == .return && press.modifiers.isEmpty && settings.enterSends {
                    _ = store.submit()
                    return .handled
                }
                return .ignored
            }
    }

    private var composerNote: String? {
        if controller.isRunning {
            if let blocked = store.runningActionBlocker { return blocked }
            let queued = appState.queuedTasks
                .filter { $0.sessionID == controller.activeSessionID }
                .count
            guard queued > 0 else { return nil }
            return queued == 1
                ? "1 follow-up queued — it runs when this turn finishes"
                : "\(queued) follow-ups queued — they run when this turn finishes"
        }
        guard let blocker = store.sendBlocker else { return nil }
        // "Describe the task first" is simply the resting state of an empty
        // composer, so it gets no caption; a missing or still-loading model is
        // exactly what the user needs to hear.
        if blocker == "Describe the task first" { return nil }
        // The model pill on this same row already reads "Choose Model" when
        // nothing is selected, and the empty-state hero offers the same action.
        // Repeating it here as an orange warning made three competing versions
        // of one message on the home screen.
        if blocker == "Choose a model to run", !appState.isModelReady { return nil }
        return blocker
    }

    private var composerNoteIsFault: Bool {
        !controller.isRunning && store.sendBlocker != nil
    }

    /// Attachments ride above the card as 32 high chips.
    private var attachmentLane: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(store.attachments) { attachment in
                    HStack(spacing: 8) {
                        Image(systemName: attachment.isImage ? "photo" : "doc")
                            .font(.system(size: 12))
                            .foregroundStyle(Hy.text2)
                        Text(attachment.name)
                            .font(.system(size: 13))
                            .foregroundStyle(Hy.text)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if attachment.isImage {
                            Text(engineSeesImages ? "vision" : "described")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(engineSeesImages ? Hy.ok : Hy.text3)
                                .accessibilityLabel(engineSeesImages
                                    ? "This model sees the image directly"
                                    : "This model receives a text description of the image")
                        }
                        Button {
                            store.attachments.removeAll { $0.id == attachment.id }
                        } label: {
                            Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                        }
                        .buttonStyle(HyIconButtonStyle(size: 24, radius: 6))
                        .accessibilityLabel("Remove \(attachment.name)")
                    }
                    .padding(.leading, 12)
                    .padding(.trailing, 4)
                    .frame(height: 32)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Hy.keyFace))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Hy.keyRim, lineWidth: 1))
                }
            }
            .padding(.horizontal, 1)
        }
        .frame(height: 34)
    }

    /// Tools menu as a page mark: the same options the top bar used to hold.
    private var toolsIcon: some View {
        Menu {
            Button("Browser", systemImage: "globe") { NotificationCenter.default.postWorkspace(name: .openWorkspacePanel, object: WorkspacePanel.browser, windowID: workspaceWindowID) }
            Button("Specialist activity", systemImage: "list.bullet.rectangle") {
                NotificationCenter.default.postWorkspace(name: .openWorkspacePanel, object: WorkspacePanel.activity, windowID: workspaceWindowID)
            }
            Divider()
            Toggle("Mac control", isOn: $settings.computerControlEnabled)
            Toggle("Plan before working", isOn: $settings.planMode)
        } label: { keyGlyph("slider.horizontal.3") }
        .menuStyle(.button).buttonStyle(FieldKeyStyle()).menuIndicator(.hidden).fixedSize()
        .help("Task options").accessibilityLabel("Task options")
    }

    private var projectIcon: some View {
        Menu {
            Button("Open project…", systemImage: "folder") { NotificationCenter.default.postWorkspace(name: .openWorkspace, object: nil, windowID: workspaceWindowID) }
            if controller.workspaceURL != nil {
                Button("Review changes", systemImage: "doc.text.magnifyingglass") {
                    NotificationCenter.default.postWorkspace(name: .openWorkspacePanel, object: WorkspacePanel.changes, windowID: workspaceWindowID)
                }
                Button("Project context", systemImage: "square.stack.3d.up") {
                    NotificationCenter.default.postWorkspace(name: .openWorkspacePanel, object: WorkspacePanel.context, windowID: workspaceWindowID)
                }
            }
        } label: {
            keyGlyph(controller.workspaceURL == nil ? "folder.badge.plus" : "folder")
        }
        .menuStyle(.button).buttonStyle(FieldKeyStyle()).menuIndicator(.hidden).fixedSize()
        .help(controller.workspaceURL?.path ?? "Add project context")
        .accessibilityLabel("Project: \(controller.workspaceURL?.lastPathComponent ?? "None")")
    }

    /// The page's primary action: send while idle, stop while running. It
    /// belongs beside the draft, not on the frame.
    /// The one primary action, in the system's own prominent button style —
    /// AppKit draws its fill, focus ring, and disabled state.
    private var sendKey: some View {
        let running = controller.isRunning
        let off = !running && !store.canSend
        return Button {
            if running { controller.stop() } else { _ = store.submit() }
        } label: {
            ZStack {
                if running {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .frame(width: 10, height: 10)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                } else {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 14, weight: .bold))
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }
            .frame(width: 40, height: 30)
        }
        // The one orange key on the deck; stop is the inverted plate.
        .buttonStyle(FieldKeyStyle(tone: running ? .plate : (off ? .key : .signal)))
        .animation(Hy.Motion.spring, value: running)
        // No `.defaultAction`: Return belongs to the editor, which honours the
        // user's send-key preference and never dispatches on marked text.
        .disabled(off)
        .help(running ? "Stop (Esc)" : "Send")
        .accessibilityLabel(running ? "Stop" : "Send")
    }

    private func attachFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        store.addAttachments(panel.urls)
    }

    /// Commit the draft after a short quiet period. The editor remains fully
    /// responsive while a paste or fast typing burst arrives; validation and
    /// persistence catch up once the value settles.

}

/// Send press: 1.06 on hover, 0.92 down, a small overshoot back.
struct HySendPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HySendPressBody(configuration: configuration)
    }
}

private struct HySendPressBody: View {
    let configuration: ButtonStyleConfiguration
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        configuration.label
            .scaleEffect(reduceMotion ? 1 : (configuration.isPressed ? 0.92 : (hovering && isEnabled ? 1.06 : 1)))
            .animation(Hy.Motion.spring, value: configuration.isPressed)
            .animation(Hy.Motion.spring, value: hovering)
            .onHover { hovering = $0 }
    }
}

/// Icon-only below the compact width, icon and title above it.
struct CompactLabelStyle: LabelStyle {
    var iconOnly: Bool
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.font(.system(size: 12, weight: .medium))
            if !iconOnly { configuration.title }
        }
    }
}

/// A 24 % segment sliding across a 2 pt track: the running signal.
struct HyIndeterminateLine: View {
    var color: Color
    var period: Double
    @State private var phase: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            Capsule()
                .fill(color)
                .frame(width: proxy.size.width * 0.24)
                .offset(x: reduceMotion ? proxy.size.width * 0.38 : (phase * 1.24 - 0.24) * proxy.size.width)
        }
        .clipShape(Capsule())
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.timingCurve(0.45, 0, 0.55, 1, duration: period).repeatForever(autoreverses: false)) {
                phase = 1
            }
        }
        .accessibilityHidden(true)
    }
}
