import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Field Unit composer: a screwed chassis holding a sunk text well, a key bay
/// (attach, model, tools, send) and an LED bank that says what the Mac is doing.
struct RemoteComposer: View {
    @Binding var draft: String
    let isRunning: Bool
    var isReachable: Bool = true
    var isSending: Bool = false
    var hasError: Bool = false
    let onSend: () -> Void
    var onQueue: (() -> Void)? = nil
    var onSteer: (() -> Void)? = nil
    let onStop: () -> Void
    var modelName: String? = nil
    var onSelectModel: (() -> Void)? = nil
    var onShare: (() -> Void)? = nil
    var modeName: String? = nil
    var hasImages = false
    var onAddPhotos: (() -> Void)? = nil
    var onAddImageFiles: (() -> Void)? = nil
    var phase: String? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showTools = false
    @State private var showCommandsFallback = false
    @State private var keyboardVisible = false
    @FocusState private var focused: Bool

    private var hasDraft: Bool { hasImages || !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var unavailable: Bool { !isReachable || isSending || (!isRunning && !hasDraft) }
    private var isStopMode: Bool { isRunning && !hasDraft && isReachable && !isSending }
    private var primaryLabel: String { isRunning ? (hasDraft ? "Queue follow-up" : "Stop the agent") : "Send" }
    private var placeholder: String {
        if !isReachable { return "Draft while reconnecting" }
        return isRunning ? "Add a follow-up" : "Message Vamp"
    }
    private var wordCount: Int { draft.split(whereSeparator: { $0.isWhitespace }).count }

    var body: some View {
        VStack(spacing: 8) {
            RemoteComposerEditor(draft: $draft, placeholder: placeholder, focused: $focused)
                .remoteRecess(focused: focused, radius: 10)
                .overlay {
                    if hasError {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(RemoteInstrument.danger, lineWidth: 1.5)
                            .allowsHitTesting(false)
                    }
                }

            RemoteComposerDeck(
                modelName: modelName,
                modeName: modeName,
                modelEnabled: onSelectModel != nil && !isRunning && isReachable,
                shareEnabled: onShare != nil && isReachable,
                primaryLabel: primaryLabel,
                isRunning: isRunning,
                phase: phase,
                hasDraft: hasDraft,
                isStopMode: isStopMode,
                unavailable: unavailable,
                isSending: isSending,
                showsSteer: isRunning && hasDraft && !hasImages,
                steerEnabled: isReachable && !isSending,
                onModel: { onSelectModel?() },
                onShare: { onShare?() },
                onTools: { showTools = true },
                onPrimary: primaryAction,
                onSteer: { (onSteer ?? onSend)() },
                onAddPhotos: onAddPhotos,
                onAddImageFiles: onAddImageFiles)

            ledBank
        }
        .padding(10)
        .background {
            let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
            shape.fill(RemoteInstrument.keyBottomShadow)
                .offset(y: 1)
                .overlay {
                    shape.fill(RemoteInstrument.chassis)
                        .overlay { shape.strokeBorder(RemoteInstrument.chassisEdge, lineWidth: 1) }
                }
                .overlay { FieldScrews(inset: 5) }
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, keyboardVisible ? 6 : 8)
        .frame(maxWidth: RemoteInstrument.composerWidth)
        .frame(maxWidth: .infinity)
        .background {
            RemoteInstrument.canvas
                .ignoresSafeArea(.container, edges: keyboardVisible ? [] : .bottom)
                .allowsHitTesting(false)
        }
        .animation(reduceMotion ? nil : RemoteInstrument.motion, value: isRunning)
        .animation(reduceMotion ? nil : RemoteInstrument.snappy, value: hasDraft)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardVisible = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardVisible = false }
        .sheet(isPresented: $showTools) {
            RemoteComposerToolsSheet { command in
                showTools = false
                choose(command)
            }
        }
        .alert("Commands", isPresented: $showCommandsFallback) {
            ForEach(RemoteComposerCommand.commands) { command in
                Button(command.title) { choose(command) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Choose a prompt to insert into your message.") }
        .onChange(of: draft) { _, value in
            if value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "/commands" {
                draft = ""
                showCommandsFallback = true
            }
        }
    }

    /// Small printed status lights under the keys. Colour is never the only signal.
    private var ledBank: some View {
        let status: (String, Color) = {
            if hasError { return ("Error", RemoteInstrument.danger) }
            if !isReachable { return ("Offline", RemoteInstrument.ledOff) }
            if isSending { return ("Sending", RemoteInstrument.signal) }
            if isRunning { return ("Running", RemoteInstrument.signal) }
            return ("Ready", RemoteInstrument.led)
        }()
        return HStack(spacing: 10) {
            bankLight(status.0, color: status.1, lit: isReachable || hasError)
            bankLight("Mac", color: RemoteInstrument.led, lit: isReachable)
            if hasImages { bankLight("Image", color: RemoteInstrument.signal, lit: true) }
            Spacer(minLength: 6)
            Text(wordCount > 0 ? "\(wordCount) \(wordCount == 1 ? "WORD" : "WORDS")" : (modeName ?? "").uppercased())
                .contentTransition(.numericText())
        }
        .font(.system(size: 9, weight: .medium, design: .monospaced))
        .tracking(0.7)
        .foregroundStyle(RemoteInstrument.secondaryInk)
        .padding(.horizontal, 4)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .accessibilityElement(children: .combine)
    }

    private func bankLight(_ title: String, color: Color, lit: Bool) -> some View {
        HStack(spacing: 4) {
            FieldLED(color: color, lit: lit, size: 5)
            Text(title.uppercased())
        }
    }

    private func choose(_ command: RemoteComposerCommand) {
        draft = command.prompt
        Task { @MainActor in
            await Task.yield()
            focused = true
        }
    }

    private func primaryAction() {
        guard !unavailable else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if isRunning, hasDraft { (onQueue ?? onSend)() }
        else if isRunning { onStop() }
        else { onSend() }
    }
}

private struct RemoteComposerEditor: View {
    @Binding var draft: String
    let placeholder: String
    var focused: FocusState<Bool>.Binding
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var maximumLines: Int {
        if dynamicTypeSize.isAccessibilitySize { return verticalSizeClass == .compact ? 1 : 3 }
        return verticalSizeClass == .compact ? 3 : 6
    }

    var body: some View {
        TextField("", text: $draft, axis: .vertical)
            .accessibilityLabel("Message")
            .accessibilityIdentifier("remote.composer.editor")
            .font(.body)
            .lineLimit(1...maximumLines)
            .fixedSize(horizontal: false, vertical: true)
            .focused(focused)
            .foregroundStyle(RemoteInstrument.ink)
            .tint(RemoteInstrument.signal)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
            .overlay(alignment: .leading) {
                if draft.isEmpty {
                    Text(placeholder)
                        .font(.body)
                        .foregroundStyle(RemoteInstrument.secondaryInk)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .padding(.horizontal, 14)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { focused.wrappedValue = true }
    }
}

/// Round key with a lip, for the attach and send/stop keys.
private struct FieldRoundKeyStyle: ButtonStyle {
    var face: Color = RemoteInstrument.keyFace
    var lip: Color = RemoteInstrument.keyBottomShadow
    var rim: Color? = RemoteInstrument.keySeam
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let down = configuration.isPressed && isEnabled && !reduceMotion
        configuration.label
            .offset(y: down ? 1.5 : 0)
            .background {
                Circle().fill(lip).offset(y: 2)
                    .overlay {
                        Circle().fill(face)
                            .overlay { if let rim { Circle().strokeBorder(rim, lineWidth: 1) } }
                            .offset(y: down ? 1.5 : 0)
                    }
            }
            .opacity(isEnabled ? 1 : 0.35)
            .animation(reduceMotion ? nil : RemoteInstrument.snappy, value: configuration.isPressed)
    }
}

private struct RemoteComposerDeck: View {
    let modelName: String?
    let modeName: String?
    let modelEnabled: Bool
    let shareEnabled: Bool
    let primaryLabel: String
    let isRunning: Bool
    let phase: String?
    let hasDraft: Bool
    let isStopMode: Bool
    let unavailable: Bool
    let isSending: Bool
    let showsSteer: Bool
    let steerEnabled: Bool
    let onModel: () -> Void
    let onShare: () -> Void
    let onTools: () -> Void
    let onPrimary: () -> Void
    let onSteer: () -> Void
    var onAddPhotos: (() -> Void)? = nil
    var onAddImageFiles: (() -> Void)? = nil

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var stacksControls: Bool { dynamicTypeSize.isAccessibilitySize && verticalSizeClass != .compact }

    private var modelTitle: String {
        guard let modelName, !modelName.isEmpty else { return "Choose model" }
        if let open = modelName.lastIndex(of: "("), open > modelName.startIndex, modelName.hasSuffix(")") {
            return String(modelName[..<open]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return modelName
    }

    var body: some View {
        let layout = stacksControls
            ? AnyLayout(VStackLayout(spacing: 8))
            : AnyLayout(HStackLayout(spacing: 6))

        layout {
            HStack(spacing: 6) {
                share
                if isRunning { runReadout } else { modelKey }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 6) {
                if showsSteer { steerKey } else { toolsKey }
                primaryButton
            }
        }
    }

    private var modelKey: some View {
        Button(action: onModel) {
            HStack(spacing: 8) {
                Circle().fill(RemoteInstrument.ink).frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 0) {
                    Text("MODEL")
                        .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                        .tracking(1)
                        .foregroundStyle(RemoteInstrument.secondaryInk)
                    Text(modelTitle)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 2)
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .bold))
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(RemoteKeyButtonStyle(radius: 10))
        .disabled(!modelEnabled)
        .accessibilityLabel("Model, \(modelName ?? "not selected")")
        .accessibilityValue(modeName ?? "")
        .accessibilityIdentifier("remote.composer.model")
    }

    /// While a run is going the model can't change, so its key becomes a readout.
    private var runReadout: some View {
        HStack(spacing: 8) {
            Text((phase ?? "Running").uppercased())
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .tracking(0.8)
                .foregroundStyle(RemoteInstrument.secondaryInk)
                .lineLimit(1)
                .layoutPriority(1)
            FieldScanner(segments: 7, height: 8, off: RemoteInstrument.track)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, minHeight: 44)
        .modifier(RemoteKeySurface(radius: 10))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Running, \(phase ?? "working")")
    }

    private var toolsKey: some View {
        Button(action: onTools) {
            HStack(spacing: 5) {
                Grid(horizontalSpacing: 4, verticalSpacing: 4) {
                    GridRow { dot; dot }
                    GridRow { dot; dot }
                }
                Circle().fill(RemoteInstrument.signal).frame(width: 5, height: 5)
            }
            .frame(width: 56, height: 44)
        }
        .buttonStyle(RemoteKeyButtonStyle(radius: 10))
        .accessibilityLabel("Tools and context")
    }

    private var dot: some View { Circle().fill(RemoteInstrument.ink).frame(width: 5, height: 5) }

    private var steerKey: some View {
        Button(action: onSteer) {
            VStack(spacing: 1) {
                Image(systemName: "arrow.turn.down.right").font(.system(size: 12, weight: .bold))
                Text("STEER")
                    .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                    .tracking(0.8)
            }
            .frame(width: 56, height: 44)
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(RemoteInstrument.signal, lineWidth: 1.5)
            }
        }
        .buttonStyle(RemoteKeyButtonStyle(radius: 10))
        .disabled(!steerEnabled)
        .transition(.opacity)
        .accessibilityLabel("Steer")
        .accessibilityHint("Redirects the current task instead of waiting")
    }

    private var primaryButton: some View {
        Button(action: onPrimary) {
            Group {
                if isSending {
                    ProgressView().controlSize(.small).tint(RemoteInstrument.plateInk)
                } else if isStopMode {
                    RoundedRectangle(cornerRadius: 2).fill(RemoteInstrument.signalInk).frame(width: 14, height: 14)
                } else {
                    Image(systemName: isRunning ? "text.badge.plus" : "arrow.up")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(RemoteInstrument.plateInk)
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .frame(width: 48, height: 48)
        }
        .buttonStyle(FieldRoundKeyStyle(
            face: isStopMode ? RemoteInstrument.signal : RemoteInstrument.plate,
            lip: isStopMode ? RemoteInstrument.signalLip : RemoteInstrument.plateLip,
            rim: nil))
        .disabled(unavailable)
        .keyboardShortcut(.return, modifiers: .command)
        .accessibilityLabel(isSending ? "Sending" : primaryLabel)
        .accessibilityIdentifier("remote.composer.primary")
    }

    @ViewBuilder
    private var share: some View {
        if onAddPhotos != nil || onAddImageFiles != nil {
            Menu {
                if let onAddPhotos { Button("Photo Library", systemImage: "photo", action: onAddPhotos) }
                if let onAddImageFiles { Button("Image from Files", systemImage: "folder", action: onAddImageFiles) }
                Divider()
                Button("Share with Mac", systemImage: "square.and.arrow.up", action: onShare)
            } label: { shareLabel }
            .buttonStyle(FieldRoundKeyStyle())
            .disabled(!shareEnabled)
            .accessibilityLabel("Add image or share with Mac")
            .accessibilityIdentifier("remote.composer.share")
        } else {
            Button(action: onShare) { shareLabel }
                .buttonStyle(FieldRoundKeyStyle())
                .disabled(!shareEnabled)
                .accessibilityLabel("Share clipboard or files with Mac")
                .accessibilityIdentifier("remote.composer.share")
        }
    }

    private var shareLabel: some View {
        Image(systemName: "plus")
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(RemoteInstrument.ink)
            .frame(width: 44, height: 44)
    }
}

struct RemoteComposerCommand: Identifiable {
    let id: String
    let title: String
    let detail: String
    let symbol: String
    let prompt: String

    static let commands: [RemoteComposerCommand] = [
        .init(id: "diff", title: "Git diff", detail: "Review uncommitted changes", symbol: "arrow.left.arrow.right",
              prompt: "Inspect the current git diff. Summarize the changes, flag concrete bugs or regressions, and suggest the smallest useful test plan. Do not edit files unless I ask."),
        .init(id: "context", title: "@context", detail: "Use the current workspace and chat", symbol: "paperclip",
              prompt: "@context Use the current workspace, active session, recent messages, and available tool state as context for this request: "),
        .init(id: "browser-open", title: "Open page", detail: "Navigate with browser control", symbol: "safari",
              prompt: "Use browser control to open this URL: "),
        .init(id: "browser-read", title: "Read page", detail: "Inspect the current browser page", symbol: "doc.text.magnifyingglass",
              prompt: "Use browser control to inspect the current page. Summarize its visible content and important interactive elements."),
        .init(id: "browser-shot", title: "Browser screenshot", detail: "Capture and analyze the page", symbol: "camera.viewfinder",
              prompt: "Use browser control to take a screenshot of the current page and analyze what is visible."),
        .init(id: "status", title: "System status", detail: "Check Mac and Tailscale", symbol: "waveform.path.ecg",
              prompt: "Check the Mac and Tailscale status using the dedicated read-only status tools. Report the result without navigating system UI."),
    ]
}

/// Long authorization text remains readable without pushing decisions off screen.
struct RemoteApprovalSummary: View {
    let text: String
    @State private var contentHeight: CGFloat = 1

    var body: some View {
        ScrollView {
            Text(text)
                .font(.subheadline)
                .foregroundStyle(RemoteInstrument.secondaryInk)
                .lineSpacing(3)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .frame(height: min(max(contentHeight, 1), 140))
        .scrollBounceBehavior(.basedOnSize)
    }
}

/// Approval, plan and question module docked above the composer.
struct PendingInteractionView: View {
    let pending: RemotePendingInteraction
    var isResolving = false
    let onResolve: (String) -> Void
    @State private var answer = ""
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                FieldLED(color: RemoteInstrument.signal, size: 7)
                FieldPrint(text: kindLabel, color: RemoteInstrument.ink)
                Spacer(minLength: 8)
                if let toolName = pending.toolName, !toolName.isEmpty {
                    FieldPrint(text: toolName.replacingOccurrences(of: "_", with: " "))
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(title)\(pending.toolName.map { ", \($0)" } ?? "")")
            .accessibilityAddTraits(.isHeader)

            RemoteApprovalSummary(text: pending.summary ?? pending.content ?? "Vamp Assistant needs your input.")

            if let preview = pending.preview {
                RemoteApprovalPreviewView(preview: preview)
            }

            if isResolving {
                HStack(spacing: 10) {
                    FieldPrint(text: "Continuing…", color: RemoteInstrument.ink)
                    FieldScanner(segments: 7, height: 6, off: RemoteInstrument.track)
                }
                .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Continuing")
            } else if pending.kind == "question" {
                if let options = pending.options, !options.isEmpty {
                    VStack(spacing: 6) {
                        ForEach(options, id: \.self) { option in
                            Button { onResolve(option) } label: {
                                Text(option)
                                    .font(.subheadline.weight(.medium))
                                    .padding(.horizontal, 14)
                                    .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                            }
                            .buttonStyle(RemoteKeyButtonStyle(radius: 10))
                        }
                    }
                }
                HStack(spacing: 6) {
                    TextField("Your answer", text: $answer, prompt: Text("Your answer").foregroundStyle(RemoteInstrument.secondaryInk))
                        .padding(.horizontal, 12)
                        .frame(minHeight: 46)
                        .remoteRecess(radius: 10)
                    Button { onResolve(answer) } label: {
                        Text("SEND")
                            .font(.system(.caption, design: .monospaced).weight(.medium))
                            .tracking(1)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 46)
                    }
                    .buttonStyle(RemoteKeyButtonStyle(isSelected: true, radius: 10))
                    .disabled(answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("Send answer")
                }
            } else {
                let layout = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(spacing: 8))
                    : AnyLayout(HStackLayout(spacing: 8))
                layout { actionButtons }
            }
        }
        .padding(12)
        .remoteFaceplate(radius: 12)
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .animation(nil, value: isResolving)
    }

    @ViewBuilder private var actionButtons: some View {
        Button {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            onResolve("approve")
        } label: {
            Text(pending.kind == "plan" ? "APPROVE PLAN" : "ALLOW ONCE")
                .font(.system(.caption, design: .monospaced).weight(.medium))
                .tracking(1)
                .frame(maxWidth: .infinity, minHeight: 46)
        }
        .buttonStyle(RemoteKeyButtonStyle(prominent: true, radius: 10))
        .accessibilityLabel(pending.kind == "plan" ? "Approve plan" : "Allow once")
        if pending.kind == "approval" {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onResolve("decline")
            } label: {
                Text("DENY")
                    .font(.system(.caption, design: .monospaced).weight(.medium))
                    .tracking(1)
                    .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : 108, minHeight: 46)
            }
            .buttonStyle(RemoteKeyButtonStyle(isSelected: true, radius: 10))
            .accessibilityLabel("Decline")
        }
    }

    private var kindLabel: String {
        switch pending.kind {
        case "question": "Question"
        case "plan": "Plan"
        default: "Approval"
        }
    }

    private var title: String {
        switch pending.kind {
        case "question": "Question"
        case "plan": "Plan ready"
        default: "Approval needed"
        }
    }
}

#if DEBUG
#if os(iOS)
import SwiftUI

struct RemoteComposerFixture: View {
    @State private var draft = ""
    @State private var state = "Ready"
    @State private var lastAction = "None"
    @State private var model = "Claude Sonnet · Personal workspace"
    @State private var selectedPreview = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HStack {
                        Picker("Preview state", selection: $state) {
                            ForEach(["Ready", "Running", "Offline", "Sending"], id: \.self) { Text($0) }
                        }
                        .accessibilityIdentifier("fixture.state")
                        Spacer()
                        Text(lastAction)
                            .font(.caption.monospaced())
                            .foregroundStyle(RemoteInstrument.secondaryInk)
                            .accessibilityIdentifier("fixture.lastAction")
                    }
                    RemoteTranscriptTurn(speaker: "You", text: "Make the workspace feel calmer and more precise.")
                    RemoteTranscriptTurn(speaker: "Vamp", text: "Start with the essentials.\n\n**A little more room to think.**\nThe conversation stays open, with crisp typography, tactile depth, and controls that respond instantly.\n\n```swift\nlet feel = Animation.spring(response: 0.24, dampingFraction: 0.86)\n```")
                    HStack(spacing: 8) {
                        Button {} label: {
                            Text("Press and hold").padding(.horizontal, 12).frame(minHeight: 44)
                        }.buttonStyle(RemoteKeyButtonStyle())
                        Button { selectedPreview.toggle() } label: {
                            Text("Selected").padding(.horizontal, 12).frame(minHeight: 44)
                        }.buttonStyle(RemoteKeyButtonStyle(isSelected: selectedPreview))
                            .accessibilityAddTraits(selectedPreview ? .isSelected : [])
                    }
                    .frame(minHeight: 44)
                    .font(.subheadline)
                    if state == "Running" {
                        RemoteTranscriptTurn(speaker: "Vamp", text: "Reviewing the layout and motion choreography…", phase: "Working")
                    }
                }
                .padding(16)
            }
            .background(RemoteInstrument.reading)
            .navigationTitle("A quieter workspace")
            .navigationBarTitleDisplayMode(.inline)
            .remoteNavigationChrome()
            .keyboardDismissToolbar()
            .safeAreaInset(edge: .bottom, spacing: 0) {
                RemoteComposer(draft: $draft, isRunning: state == "Running",
                    isReachable: state != "Offline", isSending: state == "Sending",
                    onSend: { lastAction = "Send"; draft = "" },
                    onQueue: { lastAction = "Queue"; draft = "" },
                    onSteer: { lastAction = "Steer"; draft = "" },
                    onStop: { lastAction = "Stop"; state = "Ready" },
                    modelName: model, onSelectModel: { model = "GPT-5 Codex" },
                    onShare: { lastAction = "Share" }, modeName: "Code")
            }
        }
        .onAppear {
            let env = ProcessInfo.processInfo.environment
            switch env["VAMP_REMOTE_FIXTURE"] {
            case "running": state = "Running"
            case "offline": state = "Offline"
            case "sending": state = "Sending"
            case "multiline": draft = "One\nTwo\nThree\nFour\nFive\nSix\nSeven\nEight"
            default: break
            }
        }
    }
}
#endif

struct RemoteComposerDesignPreview: View {
    var body: some View { RemoteComposerFixture() }
}

#Preview("Alabaster composer") {
    RemoteComposerFixture().environment(\.remoteAppearance, .light).preferredColorScheme(.light)
}
#Preview("Obsidian composer") {
    RemoteComposerFixture().environment(\.remoteAppearance, .dark).preferredColorScheme(.dark)
}

#endif

struct RemoteComposerToolsSheet: View {
    let onChoose: (RemoteComposerCommand) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            RemoteInstrumentForm {
                toolSection("Workspace", commands: Array(RemoteComposerCommand.commands.prefix(2)))
                toolSection("Browser", commands: Array(RemoteComposerCommand.commands.dropFirst(2).prefix(3)))
                toolSection("System", commands: Array(RemoteComposerCommand.commands.suffix(1)))
                Section {
                    Text("Choosing a command inserts a prompt into your draft. Review it before sending.")
                        .font(.footnote)
                        .foregroundStyle(RemoteInstrument.secondaryInk)
                }
            }
            .navigationTitle("Tools & context")
            .navigationBarTitleDisplayMode(.inline)
            .remoteNavigationChrome()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }.vampUtilityAction() }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func toolSection(_ title: String, commands: [RemoteComposerCommand]) -> some View {
        Section(title) {
            ForEach(commands) { command in
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onChoose(command)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: command.symbol)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(BeetTheme.accentBright)
                            .frame(width: 34, height: 34)
                            .background(RemoteInstrument.recess, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(command.title).font(.subheadline.weight(.semibold))
                            Text(command.detail).font(.caption).foregroundStyle(RemoteInstrument.secondaryInk)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(RemoteInstrument.secondaryInk)
                    }
                    .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(VampScalePressStyle(scale: 0.98))
            }
        }
    }
}
