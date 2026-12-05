import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct MessageTranscript: View {
    let detail: RemoteSessionDetail
    var dismissedErrorMessage: String? = nil
    var onDismissError: (() -> Void)? = nil
    /// Nil while the agent is running — the Mac refuses an undo mid-run, so the
    /// button should not be offered rather than offered and rejected.
    var onRevertCheckpoint: (() -> Void)? = nil
    @Environment(\.remoteAppearance) private var appearance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var followsLatest = true
    @State private var userIsInteracting = false
    @State private var scrollRequestGeneration = 0
    @State private var scrollWorkScheduled = false
    @State private var scrollNeedsFollowUp = false
    @State private var scrollAnimationRequested = false

    private struct ScrollMetrics: Equatable {
        let offsetY: CGFloat
        let bottomDistance: CGFloat
    }

    private static let followThreshold: CGFloat = 64

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 18) {
                    let blocks = TranscriptBlock.make(detail.messages)
                    ForEach(blocks) { block in
                        switch block {
                        case .message(let message):
                            MessageBubble(
                                message: message,
                                onRevert: message.checkpointID == nil ? nil : onRevertCheckpoint)
                        case .tools(let steps):
                            ToolStepGrid(steps: steps, isLive: detail.isRunning && block.id == blocks.last?.id)
                        }
                    }
                    if detail.isRunning {
                        StreamingBubble(text: detail.streamingText, phase: detail.phase)
                    }
                    if let error = detail.error, error.message != dismissedErrorMessage {
                        RemoteChatErrorCard(error: error, onDismiss: onDismissError)
                    }
                    Color.clear.frame(height: 6).id("bottom")
                }
                .frame(maxWidth: RemoteInstrument.contentWidth)
                .padding(.horizontal, 16)
                .padding(.top, 18)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(RemoteInstrument.canvas)
            .defaultScrollAnchor(.bottom)
            .defaultScrollAnchor(.top, for: .alignment)
            .onScrollGeometryChange(for: ScrollMetrics.self) { geometry in
                ScrollMetrics(
                    offsetY: geometry.contentOffset.y,
                    bottomDistance: max(0, geometry.contentSize.height - geometry.visibleRect.maxY))
            } action: { previous, atBottom in
                guard userIsInteracting else { return }
                if atBottom.bottomDistance <= Self.followThreshold {
                    if !followsLatest { followsLatest = true }
                } else if atBottom.offsetY < previous.offsetY - 1 {
                    if followsLatest { followsLatest = false }
                }
            }
            .onScrollPhaseChange { _, phase, context in
                let geometry = context.geometry
                let bottomDistance = max(0, geometry.contentSize.height - geometry.visibleRect.maxY)
                switch phase {
                case .tracking, .interacting:
                    userIsInteracting = true
                    if bottomDistance <= Self.followThreshold, !followsLatest {
                        followsLatest = true
                    }
                case .idle:
                    userIsInteracting = false
                    if bottomDistance <= Self.followThreshold, !followsLatest {
                        followsLatest = true
                    }
                case .decelerating, .animating:
                    break
                @unknown default:
                    break
                }
            }
            .onAppear { requestScroll(proxy) }
            .onChange(of: detail.streamingText) { _, _ in
                guard followsLatest else { return }
                requestScroll(proxy)
            }
            .onChange(of: detail.messages.count) { _, _ in
                guard followsLatest else { return }
                requestScroll(proxy, animated: true)
            }
            .onChange(of: detail.isRunning) { _, _ in
                guard followsLatest else { return }
                requestScroll(proxy, animated: true)
            }
            .onChange(of: detail.id) { _, _ in
                scrollRequestGeneration &+= 1
                scrollWorkScheduled = false
                scrollNeedsFollowUp = false
                scrollAnimationRequested = false
                followsLatest = true
                userIsInteracting = false
                requestScroll(proxy)
            }
            .overlay(alignment: .bottom) {
                if !followsLatest {
                    jumpToLatest(proxy)
                        .transition(.opacity.combined(with: .scale(scale: 0.92)).combined(with: .move(edge: .bottom)))
                }
            }
            .animation(reduceMotion ? nil : RemoteInstrument.motion, value: followsLatest)
            .onDisappear {
                scrollRequestGeneration &+= 1
                scrollWorkScheduled = false
                scrollNeedsFollowUp = false
                scrollAnimationRequested = false
            }
        }
    }

    private func requestScroll(
        _ proxy: ScrollViewProxy,
        animated: Bool = false,
        delay: TimeInterval = 0.04
    ) {
        guard followsLatest, !userIsInteracting else { return }
        scrollNeedsFollowUp = true
        scrollAnimationRequested = scrollAnimationRequested || animated
        guard !scrollWorkScheduled else { return }
        scrollWorkScheduled = true
        let generation = scrollRequestGeneration
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            while generation == scrollRequestGeneration, followsLatest, !userIsInteracting {
                scrollNeedsFollowUp = false
                let shouldAnimate = scrollAnimationRequested
                scrollAnimationRequested = false
                if shouldAnimate {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                        proxy.scrollTo("bottom", anchor: .bottom)
                    }
                } else {
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
                try? await Task.sleep(for: .milliseconds(55))
                guard generation == scrollRequestGeneration,
                      followsLatest,
                      !userIsInteracting else { break }
                proxy.scrollTo("bottom", anchor: .bottom)
                if !scrollNeedsFollowUp { break }
                try? await Task.sleep(for: .milliseconds(35))
            }
            if generation == scrollRequestGeneration {
                scrollWorkScheduled = false
                scrollAnimationRequested = false
            }
        }
    }

    private func jumpToLatest(_ proxy: ScrollViewProxy) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            followsLatest = true
            userIsInteracting = false
            requestScroll(proxy, animated: !reduceMotion, delay: 0)
        } label: {
            HStack(spacing: 7) {
                if detail.isRunning { FieldLED(color: RemoteInstrument.signal) }
                Text(detail.isRunning ? "LIVE" : "LATEST")
                    .font(.system(.caption2, design: .monospaced).weight(.medium))
                    .tracking(0.8)
                Image(systemName: "arrow.down")
                    .font(.caption2.weight(.bold))
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 40)
        }
        .buttonStyle(RemoteKeyButtonStyle(radius: 10))
        .padding(.bottom, 10)
        .accessibilityLabel("Jump to latest message")
    }
}

struct MessageBubble: View {
    let message: RemoteMessage
    var onRevert: (() -> Void)? = nil
    @Environment(\.remoteAppearance) private var appearance
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if message.role == "user" {
            RemoteTranscriptTurn(speaker: "You", text: message.content)
        } else if message.role == "toolCall" || message.role == "toolResult" {
            ToolStepGrid(steps: [message.role == "toolCall"
                ? ToolStep(call: message, result: nil) : ToolStep(call: nil, result: message)])
        } else if message.role == "reasoning" {
            ReasoningMessageCard(message: message)
        } else if message.role == "checkpoint" {
            CheckpointMessageRow(message: message, onRevert: onRevert)
        } else if message.role == "error" {
            HStack(alignment: .top, spacing: 10) {
                FieldLED(color: RemoteInstrument.danger)
                    .padding(.top, 5)
                Text(message.content)
                    .font(.footnote)
                    .foregroundStyle(RemoteInstrument.ink.opacity(0.9))
                    .textSelection(.enabled)
                Spacer(minLength: 4)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .remoteFaceplate(radius: 10)
        } else if message.role == "notice" {
            HStack(spacing: 8) {
                FieldLED(color: RemoteInstrument.signal)
                Text(message.content)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(RemoteInstrument.secondaryInk)
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 4)
        } else {
            RemoteTranscriptTurn(speaker: "Vamp", text: message.content)
        }
    }
}

/// "You" is a black plate on the right; Vamp writes straight onto the body,
/// under its logo tile, so long answers read like a page.
struct RemoteTranscriptTurn: View {
    let speaker: String
    let text: String
    var phase: String? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var cursorOn = false

    private var isUser: Bool { speaker == "You" }
    private var isStreaming: Bool { phase != nil }

    var body: some View {
        if isUser {
            userTurn
        } else {
            vampTurn
        }
    }

    private var userTurn: some View {
        HStack {
            Spacer(minLength: 48)
            VStack(alignment: .leading, spacing: 3) {
                Text("YOU")
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .tracking(1)
                    .foregroundStyle(RemoteInstrument.plateDim)
                    .accessibilityHidden(true)
                MarkdownText(text)
            }
            .foregroundStyle(RemoteInstrument.plateInk)
            .tint(RemoteInstrument.signal)
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 12)
            .background(RemoteInstrument.plate, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contextMenu {
                Button("Copy message", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = text
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("You: \(text)")
    }

    private var vampTurn: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                RemoteLogoTile(size: 20, isActive: isStreaming)
                FieldPrint(text: "Vamp")
                if let phase {
                    FieldLED(color: RemoteInstrument.signal)
                    FieldPrint(text: phase, color: RemoteInstrument.ink)
                }
                Spacer(minLength: 0)
            }

            if text.isEmpty, let phase {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        FieldPrint(text: "\(phase)…", color: RemoteInstrument.ink)
                        Spacer(minLength: 8)
                        FieldPrint(text: "On your Mac")
                    }
                    FieldScanner(segments: 12, height: 6, off: RemoteInstrument.track)
                }
                .padding(12)
                .background(RemoteInstrument.module, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else {
                MarkdownText(text)
                if isStreaming {
                    let blinks = !reduceMotion && scenePhase == .active
                    Rectangle()
                        .fill(RemoteInstrument.signal)
                        .frame(width: 8, height: 16)
                        .opacity(blinks && cursorOn ? 0.15 : 1)
                        .animation(blinks ? .easeInOut(duration: 0.55).repeatForever(autoreverses: true) : nil,
                                   value: cursorOn)
                        .onAppear { if blinks { cursorOn = true } }
                        .accessibilityHidden(true)
                }
            }
        }
        .foregroundStyle(RemoteInstrument.ink)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contextMenu {
            if !text.isEmpty {
                Button("Copy response", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = text
                }
            }
        }
    }
}

/// Reasoning folds into a grey module; plus opens it, minus closes it.
struct ReasoningMessageCard: View {
    let message: RemoteMessage
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(reduceMotion ? nil : RemoteInstrument.motion) { expanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    FieldLED(lit: false)
                    FieldPrint(text: "Reasoning", color: RemoteInstrument.ink)
                    Spacer(minLength: 8)
                    Image(systemName: expanded ? "minus" : "plus")
                        .font(.system(size: 12, weight: .semibold))
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(VampScalePressStyle(scale: 0.99))
            .accessibilityLabel(expanded ? "Hide reasoning" : "Show reasoning")

            if expanded {
                Text(LocalizedStringKey(message.content))
                    .font(.footnote)
                    .lineSpacing(3.5)
                    .foregroundStyle(RemoteInstrument.secondaryInk)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
                    .transition(.opacity)
            }
        }
        .background(RemoteInstrument.module, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// Precision timeline checkpoint row with tactile Revert trigger.
struct CheckpointMessageRow: View {
    let message: RemoteMessage
    var onRevert: (() -> Void)? = nil
    @Environment(\.remoteAppearance) private var appearance
    @State private var confirming = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.caption.weight(.semibold))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                FieldPrint(text: "Checkpoint")
                Text(message.content)
                    .font(.caption)
                    .foregroundStyle(RemoteInstrument.ink.opacity(0.88))
                    .lineLimit(2)
            }
            Spacer(minLength: 6)
            if onRevert != nil {
                Button { confirming = true } label: {
                    Text("REVERT")
                        .font(.system(.caption2, design: .monospaced).weight(.medium))
                        .tracking(0.8)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 36)
                }
                .buttonStyle(RemoteKeyButtonStyle(radius: 8))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .remoteFaceplate(radius: 10)
        .confirmationDialog("Restore this checkpoint?",
                            isPresented: $confirming,
                            titleVisibility: .visible) {
            Button("Restore", role: .destructive) { onRevert?() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your Mac's working tree is rolled back to this point. Changes made after it are lost.")
        }
    }
}

struct RemoteChatErrorCard: View {
    let error: RemoteErrorPresentation
    var onDismiss: (() -> Void)? = nil
    @Environment(\.remoteAppearance) private var appearance

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                FieldLED(color: RemoteInstrument.danger)
                Text(error.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(RemoteInstrument.danger)
                Spacer(minLength: 8)
                if let onDismiss {
                    Button("Dismiss", action: onDismiss)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(RemoteInstrument.secondaryInk)
                }
            }
            Text(error.message)
                .font(.subheadline)
                .foregroundStyle(RemoteInstrument.ink)
                .lineSpacing(3)
                .textSelection(.enabled)
            Text("You can change the model or start a new chat. This failed chat will not be reopened automatically.")
                .font(.caption)
                .foregroundStyle(RemoteInstrument.secondaryInk)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .remoteFaceplate(radius: 12)
    }
}

struct MarkdownText: View {
    let content: String
    init(_ content: String) { self.content = content }

    private struct Block {
        var text: String
        var heading = 0
        var isCode = false
        var language: String? = nil
    }

    private var blocks: [Block] {
        var result: [Block] = []
        var lines: [String] = []
        var code = false
        var currentLanguage: String? = nil
        func flush() {
            if !lines.isEmpty {
                result.append(Block(text: lines.joined(separator: "\n"), isCode: code, language: code ? currentLanguage : nil))
                lines.removeAll(keepingCapacity: true)
            }
        }
        for line in content.components(separatedBy: "\n") {
            if line.hasPrefix("```") {
                flush()
                code.toggle()
                if code {
                    let hint = line.dropFirst(3).trimmingCharacters(in: .whitespacesAndNewlines)
                    currentLanguage = hint.isEmpty ? nil : hint
                } else {
                    currentLanguage = nil
                }
            } else if code {
                lines.append(line)
            } else if line.trimmingCharacters(in: .whitespaces).isEmpty {
                flush()
            } else {
                let level = line.prefix(while: { $0 == "#" }).count
                if (1...6).contains(level), line.dropFirst(level).first == " " {
                    flush()
                    result.append(Block(text: String(line.dropFirst(level + 1)), heading: level))
                } else {
                    lines.append(line)
                }
            }
        }
        flush()
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                if block.isCode {
                    RemoteCodeBlockCard(language: block.language, code: block.text)
                } else {
                    Text((try? AttributedString(markdown: block.text,
                        options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(block.text))
                        .font(block.heading == 0 ? .body : (block.heading <= 2 ? .headline : .subheadline.weight(.semibold)))
                        .lineSpacing(block.heading == 0 ? 5 : 2)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(block.heading == 0 ? [] : .isHeader)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Code reads off a black LCD slab in both themes.
private struct RemoteCodeBlockCard: View {
    let language: String?
    let code: String
    @State private var didCopy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                FieldPrint(text: language.flatMap { $0.isEmpty ? nil : $0 } ?? "code",
                           color: RemoteInstrument.displayDim)
                Spacer(minLength: 8)
                Button {
                    UIPasteboard.general.string = code
                    didCopy = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        didCopy = false
                    }
                } label: {
                    HStack(spacing: 5) {
                        if didCopy { FieldLED(size: 5) }
                        Text(didCopy ? "COPIED" : "COPY")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .tracking(0.8)
                    }
                    .foregroundStyle(RemoteInstrument.displayInk)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 28)
                    .background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .hitTarget(8)
                }
                .buttonStyle(VampScalePressStyle(scale: 0.94))
                .sensoryFeedback(.success, trigger: didCopy)
                .accessibilityLabel(didCopy ? "Code copied" : "Copy code block")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .overlay(alignment: .bottom) { Rectangle().fill(Color(white: 0.18)).frame(height: 1) }

            ScrollView(.horizontal, showsIndicators: true) {
                Text(verbatim: code)
                    .font(.system(.footnote, design: .monospaced))
                    .lineSpacing(4)
                    .foregroundStyle(RemoteInstrument.displayInk)
                    .textSelection(.enabled)
                    .padding(13)
            }
        }
        .background(RemoteInstrument.display, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// A tool call paired with its result, when the result has arrived.
struct ToolStep: Identifiable {
    let call: RemoteMessage?
    let result: RemoteMessage?

    var id: String { (call ?? result)?.id ?? "" }

    var name: String {
        let raw = (call ?? result)?.toolName ?? "Tool"
        return raw.replacingOccurrences(of: "dynamic:", with: "").replacingOccurrences(of: "_", with: " ")
    }

    var failed: Bool { result?.didFail == true }

    /// One line for the cell: the first argument for a call in flight, else the result's first line.
    var summary: String {
        let source = result.map { Self.readable($0.content) } ?? call.map { Self.argument($0.content) } ?? ""
        return source.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
    }

    var detail: String {
        [call.map { Self.readable($0.content) }, result.map { Self.readable($0.content) }]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// Results arrive as `[{"text": …}]` from current hosts and as plain text from older ones.
    static func readable(_ content: String) -> String {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "{}" { return "" }
        guard let data = trimmed.data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              !array.isEmpty else { return trimmed }
        let text = array.compactMap { $0["text"] as? String }.joined(separator: "\n")
        return text.isEmpty ? trimmed : text
    }

    private static func argument(_ content: String) -> String {
        guard let data = content.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return readable(content)
        }
        return object.values.lazy.compactMap { $0 as? String }.first ?? ""
    }
}

/// Transcript rows: a message, or a run of consecutive tool steps shown as one grid.
enum TranscriptBlock: Identifiable {
    case message(RemoteMessage)
    case tools([ToolStep])

    var id: String {
        switch self {
        case .message(let message): message.id
        case .tools(let steps): "tools-\(steps.first?.id ?? "")"
        }
    }

    static func make(_ messages: [RemoteMessage]) -> [TranscriptBlock] {
        var blocks: [TranscriptBlock] = []
        var steps: [ToolStep] = []
        for message in messages {
            switch message.role {
            case "toolCall":
                steps.append(ToolStep(call: message, result: nil))
            case "toolResult":
                // First open call with the same tool name; parallel calls resolve in order.
                if let index = steps.firstIndex(where: {
                    $0.result == nil && $0.call != nil
                        && (message.toolName == nil || $0.call?.toolName == message.toolName)
                }) {
                    steps[index] = ToolStep(call: steps[index].call, result: message)
                } else {
                    steps.append(ToolStep(call: nil, result: message))
                }
            default:
                if !steps.isEmpty { blocks.append(.tools(steps)); steps = [] }
                blocks.append(.message(message))
            }
        }
        if !steps.isEmpty { blocks.append(.tools(steps)) }
        return blocks
    }
}

/// Tool steps as numbered cells. Tap a cell to read its arguments and output underneath.
struct ToolStepGrid: View {
    let steps: [ToolStep]
    var isLive = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var selectedID: String?
    @State private var showsAll = false

    private static let collapsedCount = 6

    private var visibleRange: Range<Int> {
        showsAll || steps.count <= Self.collapsedCount
            ? steps.indices : (steps.count - Self.collapsedCount)..<steps.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if visibleRange.lowerBound > 0 {
                Button {
                    withAnimation(reduceMotion ? nil : RemoteInstrument.motion) { showsAll = true }
                } label: {
                    FieldPrint(text: "+ \(visibleRange.lowerBound) earlier steps", color: RemoteInstrument.ink)
                        .frame(maxWidth: .infinity, minHeight: 40)
                }
                .buttonStyle(RemoteKeyButtonStyle(radius: 8))
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6),
                                     count: dynamicTypeSize.isAccessibilitySize ? 1 : 2),
                      spacing: 6) {
                ForEach(visibleRange, id: \.self) { index in
                    cell(index)
                }
            }
            if let step = steps.first(where: { $0.id == selectedID }), !step.detail.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(step.detail)
                        .font(.caption.monospaced())
                        .lineSpacing(3)
                        .foregroundStyle(RemoteInstrument.secondaryInk)
                        .textSelection(.enabled)
                        .padding(12)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .remoteRecess(radius: 8)
                .transition(.opacity)
            }
        }
    }

    private func cell(_ index: Int) -> some View {
        let step = steps[index]
        let selected = selectedID == step.id
        let running = step.result == nil && isLive && index == steps.count - 1
        let led: Color = step.failed ? RemoteInstrument.danger
            : (step.result != nil ? RemoteInstrument.led : RemoteInstrument.signal)
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(reduceMotion ? nil : RemoteInstrument.snappy) {
                selectedID = selected ? nil : step.id
            }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(String(format: "%02d", index + 1))
                        .foregroundStyle(selected ? RemoteInstrument.plateDim : RemoteInstrument.secondaryInk)
                    Text(step.name.uppercased()).lineLimit(1)
                    Spacer(minLength: 4)
                    FieldLED(color: led, lit: step.result != nil || running)
                }
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .tracking(0.6)
                Text(step.summary.isEmpty ? (running ? "Running…" : "—") : step.summary)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(selected ? RemoteInstrument.plateDim : RemoteInstrument.secondaryInk)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        }
        .buttonStyle(RemoteKeyButtonStyle(isSelected: selected, radius: 8))
        .accessibilityLabel("Step \(index + 1), \(step.name)")
        .accessibilityValue(step.failed ? "Failed" : (step.result != nil ? "Done" : (running ? "Running" : "No result")))
        .accessibilityHint(selected ? "Hides details" : "Shows details")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct StreamingBubble: View {
    let text: String, phase: String
    var body: some View {
        RemoteTranscriptTurn(speaker: "Vamp", text: text, phase: phase)
    }
}

/// Follow-ups waiting in the cue, on black plates above the composer.
struct QueuedFollowUpsView: View {
    let items: [RemoteQueuedItem]
    var canSend = false
    var canRemove = true
    var isUpdating = false
    var sendingTaskID: UUID?
    let onSend: (UUID) -> Void
    let onCancel: (UUID) -> Void

    var body: some View {
        VStack(spacing: 6) {
            ForEach(Array(items.enumerated()), id: \.element.id) { offset, item in
                HStack(alignment: .center, spacing: 8) {
                    Text((item.label ?? "Cue \(offset + 1)").uppercased())
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .tracking(1)
                        .foregroundStyle(RemoteInstrument.signal)
                        .fixedSize()
                    Text(item.message)
                        .font(.subheadline)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        onSend(item.id)
                    } label: {
                        Group {
                            if sendingTaskID == item.id { ProgressView().controlSize(.small).tint(RemoteInstrument.plateInk) }
                            else {
                                Text("SEND NOW")
                                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                                    .tracking(0.8)
                            }
                        }
                        .padding(.horizontal, 8)
                        .frame(minWidth: 44, minHeight: 34)
                        .background(RemoteInstrument.plateInk.opacity(0.12),
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(VampScalePressStyle(scale: 0.95))
                    .disabled(!canSend || isUpdating)
                    .accessibilityLabel("Send queued follow-up now")
                    .accessibilityHint("Sends this saved message when the Mac is idle.")
                    .accessibilityIdentifier("remote.queue.send.\(item.id)")

                    Button {
                        onCancel(item.id)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.bold))
                            .frame(width: 36, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(VampScalePressStyle(scale: 0.9))
                    .disabled(!canRemove || isUpdating)
                    .accessibilityLabel("Remove queued follow-up")
                }
                .foregroundStyle(RemoteInstrument.plateInk)
                .padding(.leading, 12)
                .padding(.trailing, 2)
                .background(RemoteInstrument.plate, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: RemoteInstrument.composerWidth)
        .frame(maxWidth: .infinity)
    }
}
