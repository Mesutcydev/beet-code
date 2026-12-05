import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ChatView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var controller: AgentSessionController
    @ObservedObject private var settings = SettingsStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The composer store is owned by the window: the input well and the
    /// bottom key bar are different frame regions but share one draft.
    private let composerStore: ComposerStore
    init(controller: AgentSessionController, store: ComposerStore) {
        self.controller = controller
        self.composerStore = store
    }

    @State private var sessionTitle = "New chat"
    /// Width of the detail pane, recomputed when the sidebar or inspector
    /// opens, closes, or resizes — the content column follows it.
    @State private var paneWidth: CGFloat = 800

    private var isEmptyConversation: Bool {
        controller.transcript.isEmpty
            && controller.streamingText.isEmpty
            && !controller.isRunning
            && !hasPendingGate
    }

    @State private var paneHeight: CGFloat = 700
    @State private var dockHeight: CGFloat = 160

    private var compact: Bool { paneWidth < Hy.Break.compact }
    private var short: Bool { paneHeight < Hy.Break.short - Hy.Grid.band }
    private var gutter: CGFloat { compact ? 16 : 24 }

    /// Spotlight's start screen glides into Theater's docked composer: the
    /// composer sits 96 below the middle while the chat is empty and settles
    /// 12 above the bottom once it isn't.
    var body: some View {
        ZStack(alignment: .bottom) {
            if isEmptyConversation {
                home
                    .transition(.asymmetric(insertion: .hyDepth,
                                            removal: .opacity.combined(with: .offset(y: -24)).combined(with: .scale(scale: 0.96))))
            } else {
                transcript
                    .id(controller.activeSessionID)
                    .transition(.hyDepth)
            }
            composerDock
        }
        .overlay(alignment: .top) {
            if controller.workspaceTrustNeeded { workspaceTrustBanner.padding(.horizontal, gutter) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            paneWidth = size.width
            paneHeight = size.height
        }
        // Keep an opaque themed backing at this boundary. During a streamed
        // answer SwiftUI can briefly re-measure the ScrollView while the
        // transcript grows; a transparent root exposes the native window's
        // white backing for a frame and reads as a full-screen flash.
        .background(Hy.bg)
        .animation(reduceMotion ? nil : Hy.Motion.glide, value: isEmptyConversation)
        .animation(reduceMotion ? nil : Hy.Motion.out(Hy.Motion.t4), value: controller.activeSessionID)
        .task {
            composerStore.attach(controller: controller, appState: appState)
        }
        .task(id: controller.activeSessionID) {
            let id = controller.activeSessionID
            let title = await Task.detached(priority: .utility) {
                guard let id, let record = SessionStore.shared.load(id: id) else {
                    return "New chat"
                }
                return SessionTitle.display(for: record)
            }.value
            guard !Task.isCancelled else { return }
            sessionTitle = title
        }
        .onReceive(NotificationCenter.default.publisher(for: .sessionTitleChanged)) { note in
            guard let id = note.object as? UUID,
                  id == controller.activeSessionID,
                  let title = note.userInfo?["title"] as? String else { return }
            sessionTitle = title
        }
        .onPasteCommand(of: [.png, .tiff, .jpeg, .fileURL]) { providers in
            handlePaste(providers)
        }
    }

    /// The model the user ran last, when it is installed and nothing is loaded.
    /// Offered as one key on the launch screen; it is never loaded on its own.
    private var resumeModel: CatalogModel? {
        guard !homeStatusIsLive,
              let id = appState.preferences.current.lastModelID,
              let model = ModelCatalog.model(id: id),
              appState.modelStore.isInstalled(catalogModel: model) else { return nil }
        return model
    }

    /// The hero rests 112 above the middle; short windows drop its subtitle.
    private var home: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 16)
            HyHomeHero(compact: compact, short: short,
                       needsModel: !homeStatusIsLive,
                       status: homeStatus,
                       workspace: controller.workspaceURL?.lastPathComponent,
                       resume: resumeModel,
                       onResume: { model in Task { await appState.activate(model: model) } })
            Spacer().frame(height: max(0, paneHeight / 2 + (short ? 96 : 112)))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) {
            if !short {
                DelegatedWorkSection(originatingSessionID: controller.activeSessionID)
                    .frame(maxWidth: Hy.Grid.column)
                    .padding(.horizontal, gutter)
                    .padding(.bottom, 16)
            }
        }
    }

    private var homeBottom: CGFloat {
        max(12, paneHeight / 2 - (short ? 112 : 96))
    }

    /// Gate, queue, composer and hint in one 640 column. On the start screen
    /// the suggestions hang 8 below it.
    private var composerDock: some View {
        VStack(spacing: 8) {
            if hasPendingGate && !isEmptyConversation {
                ScrollView {
                    pendingGate
                }
                .scrollIndicators(.automatic)
                .frame(maxHeight: min(420, paneHeight * 0.45))
                .fixedSize(horizontal: false, vertical: true)
                .transition(.hyRise)
            }
            ChatInputWell(store: composerStore)
        }
        .frame(maxWidth: Hy.Grid.column)
        .overlay(alignment: .top) {
            if isEmptyConversation && settings.showHomeSuggestions && !short {
                SuggestionRow(store: composerStore, availableWidth: min(Hy.Grid.column, paneWidth - gutter * 2))
                    .offset(y: dockHeight + 8)
                    .transition(.opacity.combined(with: .offset(y: 12)))
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { dockHeight = $0 }
        .padding(.horizontal, gutter)
        .frame(maxWidth: .infinity)
        .padding(.bottom, isEmptyConversation ? homeBottom : 12)
        .background(alignment: .bottom) {
            if !isEmptyConversation {
                // The transcript fades out over 24 pt above the dock and is
                // covered behind it, so text never shows around the cards.
                LinearGradient(stops: [.init(color: Hy.bg.opacity(0), location: 0),
                                       .init(color: Hy.bg, location: 24 / max(48, dockHeight + 36))],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: dockHeight + 36)
                    .padding(.horizontal, -gutter)
                    .allowsHitTesting(false)
            }
        }
        .animation(reduceMotion ? nil : Hy.Motion.settle, value: hasPendingGate)
    }

    private var workspaceTrustBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.shield")
                .accessibilityHidden(true)
                .foregroundStyle(Theme.warning)
            Text("This project contains MCP servers or hooks. Trust it before they can run.")
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Trust workspace") {
                controller.trustCurrentWorkspace()
            }
            .buttonStyle(LFCapsuleButtonStyle(tone: .primary))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Theme.wash(Theme.warning))
    }

    private var phaseLabel: String {
        switch controller.currentPhase {
        case .idle: "Ready"
        case .planning: "Planning"
        case .awaitingPlanApproval: "Review plan"
        case .working: "Working"
        case .awaitingApproval: "Needs approval"
        case .awaitingQuestion: "Needs answer"
        case .verifying: "Verifying"
        case .finished: "Finished"
        }
    }

    private var phaseTint: Color {
        switch controller.currentPhase {
        case .awaitingApproval, .awaitingPlanApproval, .awaitingQuestion: Theme.warning
        case .working, .planning, .verifying: Theme.info
        case .finished: Theme.success
        case .idle: Theme.textTertiary
        }
    }

    // MARK: Transcript

    /// Follow mode is separate from scroll geometry. Streaming changes the
    /// content height, and that must not be mistaken for the user scrolling
    /// away from the latest answer.
    @State private var followsLatest = true
    @State private var userIsInteracting = false
    @State private var scrollRequestGeneration = 0
    @State private var scrollWorkScheduled = false
    @State private var scrollNeedsFollowUp = false
    @State private var scrollAnimationRequested = false
    @State private var cachedRows: [TranscriptRowModel] = []

    private struct ScrollMetrics: Equatable {
        let offsetY: CGFloat
        let bottomDistance: CGFloat
    }

    private static let followThreshold: CGFloat = 64

    /// Cursor/ChatGPT-style transcript: a centered content column (never
    /// edge-to-edge prose), grouped tool steps, avatar-led assistant output.
    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 32) {
                    if controller.transcript.isEmpty && controller.streamingText.isEmpty && !hasPendingGate {
                        TranscriptRuleLabel(text: "Waiting for the first message")
                    }
                    ForEach(Array(cachedRows.enumerated()), id: \.element.id) { index, row in
                        HyAgedRow(age: cachedRows.count - 1 - index) {
                            rowView(row)
                        }
                        .id(row.id)
                        .transition(.hyRise)
                    }
                    if !controller.livePlan.isEmpty {
                        LivePlanCard(tasks: controller.livePlan)
                    }
                    if controller.isRunning, !controller.liveReasoningText.isEmpty {
                        LiveReasoningCard(
                            text: controller.liveReasoningText,
                            phase: controller.currentPhase)
                    }
                    if !controller.streamingText.isEmpty {
                        StreamingCard(text: controller.streamingText)
                    } else if controller.isReasoningVisible && controller.isRunning {
                        ReasoningIndicator()
                    }
                    DelegatedWorkSection(originatingSessionID: controller.activeSessionID)
                    if let finish = controller.finishReason {
                        FinishBanner(
                            reason: finish,
                            summary: CompletionSnapshot.make(
                                transcript: controller.transcript),
                            onNewChat: controller.newSession,
                            onDismiss: controller.dismissFinish)
                    }
                    // The scroll target carries the dock's height, so "latest"
                    // lands the last row just above the composer, not under it.
                    Color.clear.frame(height: dockHeight + 24).id("bottom")
                }
                // Centered content column: readable on ultra-wide windows,
                // but wide enough that ordinary windows aren't left with
                // dead space on both sides of the conversation.
                .frame(maxWidth: Hy.Grid.column, alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, gutter)
                .padding(.top, 24)
            }
            .background(Hy.bg)
            // Text fades out over the top 24 pt instead of hitting the bar.
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 24)
                    Rectangle()
                }
            }
            .defaultScrollAnchor(.bottom)
            .defaultScrollAnchor(.top, for: .alignment)
            .onScrollGeometryChange(for: ScrollMetrics.self) { geometry in
                ScrollMetrics(
                    offsetY: geometry.contentOffset.y,
                    bottomDistance: max(0, geometry.contentSize.height - geometry.visibleRect.maxY))
            } action: { previous, current in
                // Geometry changes caused by a streamed token are ignored.
                // Only an active drag is allowed to turn follow mode off.
                guard userIsInteracting else { return }
                if current.bottomDistance <= Self.followThreshold {
                    if !followsLatest { followsLatest = true }
                } else if current.offsetY < previous.offsetY - 1 {
                    followsLatest = false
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
            .overlay(alignment: .bottom) {
                if !followsLatest {
                    Button {
                        followsLatest = true
                        requestScroll(proxy, animated: !reduceMotion)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.down")
                                .font(.system(size: 11, weight: .semibold))
                            Text(controller.isRunning ? "Follow live" : "Jump to latest")
                                .font(.system(size: 12, weight: .medium))
                        }
                        .foregroundStyle(Hy.text)
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .hyRaised(radius: 15, shadow: true)
                    }
                    .buttonStyle(HyTactilePressStyle())
                    .padding(.bottom, dockHeight + 20)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.95)).combined(with: .offset(y: 6)))
                    .accessibilityLabel("Jump to latest message")
                }
            }
            .animation(reduceMotion ? nil : Hy.Motion.out(Hy.Motion.t2), value: followsLatest)
            .onAppear {
                cachedRows = Self.makeDisplayRows(controller.transcript)
                requestScroll(proxy)
            }
            .onChange(of: controller.transcript) { _, transcript in
                let rows = Self.makeDisplayRows(transcript)
                if rows.count > cachedRows.count, !reduceMotion {
                    withAnimation(Hy.Motion.out(Hy.Motion.t5)) { cachedRows = rows }
                } else {
                    cachedRows = rows
                }
                guard followsLatest else { return }
                requestScroll(proxy, animated: true)
            }
            .onChange(of: controller.streamingText) { _, _ in
                guard followsLatest else { return }
                requestScroll(proxy)
            }
            // The dock grows when an approval or attachment docks above the
            // composer; keep the latest row clear of it.
            .onChange(of: dockHeight) { _, _ in
                guard followsLatest else { return }
                requestScroll(proxy, animated: true)
            }
            .onChange(of: controller.liveReasoningText) { _, _ in
                guard followsLatest else { return }
                requestScroll(proxy)
            }
            .onChange(of: controller.isRunning) { _, running in
                guard followsLatest else { return }
                if running { requestScroll(proxy, animated: true) }
            }
            .onChange(of: controller.finishReason) { _, reason in
                guard reason != nil else { return }
                followsLatest = true
                userIsInteracting = false
                requestScroll(proxy, animated: true)
            }
            .onChange(of: controller.activeSessionID) { _, _ in
                // A reused ChatView can retain scroll state from the prior
                // conversation. New sessions always open at their latest row.
                scrollRequestGeneration &+= 1
                scrollWorkScheduled = false
                scrollNeedsFollowUp = false
                scrollAnimationRequested = false
                followsLatest = true
                userIsInteracting = false
                cachedRows = Self.makeDisplayRows(controller.transcript)
                requestScroll(proxy)
            }
            .overlay(alignment: .bottomTrailing) {
                if !followsLatest && (controller.isRunning || hasPendingGate) {
                    Button {
                        followsLatest = true
                        userIsInteracting = false
                        requestScroll(proxy, animated: !reduceMotion, delay: 0)
                    } label: {
                        Label("Latest", systemImage: "arrow.down")
                            .font(.system(size: 13, weight: .medium))
                    }
                    .buttonStyle(HyPillButtonStyle())
                    .shadow(color: Hy.shadow, radius: 12, y: 6)
                    .padding(.trailing, gutter)
                    .padding(.bottom, dockHeight + 24)
                    .transition(.hyRise)
                }
            }
            .onDisappear {
                scrollRequestGeneration &+= 1
                scrollWorkScheduled = false
                scrollNeedsFollowUp = false
                scrollAnimationRequested = false
            }
        }
    }

    /// Coalesces fast token updates and gives LazyVStack time to measure the
    /// growing Markdown row before anchoring. A second pass catches delayed
    /// layout, so the user never has to press Latest to resume a live stream.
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

    /// What the welcome screen's indicator actually reports. "Ready" is only
    /// true when a model is loaded — the app being open is not readiness.
    private var homeStatus: String {
        if case .failed = appState.enginePhase {
            return "Last model failed to load"
        }
        if case .loading(let name) = appState.enginePhase {
            return "Loading \(name)…"
        }
        if controller.isRunning { return "Working" }
        return appState.isModelReady ? "Ready" : "No model selected"
    }

    private var homeStatusTint: Color {
        if case .failed = appState.enginePhase { return Theme.danger }
        return Color(nsColor: .secondaryLabelColor)
    }

    /// Green only when the assistant can actually answer.
    private var homeStatusIsLive: Bool {
        appState.isModelReady || controller.isRunning
    }

    private var hasPendingGate: Bool {
        controller.pendingApproval != nil
            || controller.pendingQuestion != nil
            || controller.pendingPlan != nil
    }

    /// Approval, plan, and question cards stay above the composer so a long
    /// transcript cannot hide the gate the user has to act on.
    private var pendingGate: some View {
        // This is intentionally not a nested ScrollView. Nested scrolling made
        // approval cards compete with the transcript for wheel/trackpad events,
        // causing the chat to jump up and down while the agent streamed. Long
        // previews can still scroll naturally with the transcript, while the
        // action row remains visible in the fixed gate above the composer.
        VStack(alignment: .leading, spacing: 12) {
            if let approval = controller.pendingApproval {
                ApprovalCard(request: approval) { approved, always in
                    controller.approve(approved, always: always)
                }
            }
            if let question = controller.pendingQuestion {
                QuestionCard(
                    question: question,
                    choices: controller.pendingQuestionChoices,
                    draftKey: "question.\(controller.activeSessionID?.uuidString ?? "new").\(question)"
                ) { answer in
                    controller.answerQuestion(answer)
                }
            }
            if let plan = controller.pendingPlan {
                PlanCard(plan: plan, draftKey: "plan.\(controller.activeSessionID?.uuidString ?? "new").\(plan)") { feedback in
                    if let feedback {
                        controller.revisePlan(feedback)
                    } else {
                        controller.approvePlan()
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Approval responses can arrive at the same time as the live session
        // snapshot. Keep the gate's geometry stable while that state settles;
        // a disappearing action row should never make the composer jump.
        .transaction { transaction in
            transaction.animation = nil
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Pending approval")
    }

    /// ⌘V: paste images (screenshots) or file URLs.
    private func handlePaste(_ providers: [NSItemProvider]) {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    if let url {
                        DispatchQueue.main.async {
                            composerStore.addAttachments([url])
                        }
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    if let data, let image = NSImage(data: data) {
                        let dir = FileManager.default.temporaryDirectory
                            .appendingPathComponent("beetcode-paste", isDirectory: true)
                        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                        let url = dir.appendingPathComponent("paste-\(Int(Date().timeIntervalSince1970)).png")
                        if let data = image.tiffRepresentation,
                           let bitmap = NSBitmapImageRep(data: data),
                           let png = bitmap.representation(using: .png, properties: [:]) {
                            try? png.write(to: url)
                            DispatchQueue.main.async {
                                composerStore.addAttachments([url])
                            }
                        }
                    }
                }
            }
        }
    }

}

/// Field Unit start screen: the logo tile, one question, and an LCD readout
/// that reports what the unit can actually do right now.
private struct HyHomeHero: View {
    let compact: Bool
    let short: Bool
    let needsModel: Bool
    let status: String
    let workspace: String?
    var resume: CatalogModel? = nil
    var onResume: (CatalogModel) -> Void = { _ in }
    var body: some View {
        VStack(spacing: 12) {
            if !short {
                FieldLogoTile(size: 52)
                FieldPrint(text: "Vamp Assistant", color: Hy.text2)
            }
            Text("What should we build?")
                .font(.system(size: compact ? Hy.TypeScale.title : Hy.TypeScale.hero, weight: .semibold))
                .tracking(compact ? -0.3 : -0.64)
                .foregroundStyle(Hy.text)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("welcome-wordmark")
            if !short { display }
            if needsModel && !loading {
                HStack(spacing: 8) {
                    if let resume {
                        Button { onResume(resume) } label: {
                            Label("Load \(resume.displayName)", systemImage: "arrow.clockwise")
                                .font(.system(size: 13, weight: .semibold))
                                .padding(.horizontal, 14)
                                .frame(height: 32)
                        }
                        .buttonStyle(FieldKeyStyle(tone: .signal))
                        .help("Load the model you used last")
                    }
                    Button {
                        NotificationCenter.default.post(name: .openModelManager, object: nil)
                    } label: {
                        Label("Choose a model", systemImage: "cpu")
                            .font(.system(size: 13, weight: .semibold))
                            .padding(.horizontal, 14)
                            .frame(height: 32)
                    }
                    .buttonStyle(FieldKeyStyle(tone: resume == nil ? .signal : .key))
                    .help("Pick the model that runs your next message")
                }
                .padding(.top, 4)
            }
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: 560)
    }

    private var loading: Bool { status.hasPrefix("Loading") }
    private var failed: Bool { status.contains("failed") }

    /// The LCD: status LED and word on the left, the project on the right.
    private var display: some View {
        HStack(spacing: 10) {
            if loading {
                FieldScanner(segments: 5, height: 6, lit: Hy.accent, off: Hy.displayOff).frame(width: 44)
            } else {
                FieldLED(color: failed ? Hy.bad : Hy.led, lit: failed || !needsModel)
            }
            FieldPrint(text: status, color: failed ? Hy.bad : Hy.displayInk)
                .truncationMode(.tail)
            Spacer(minLength: 12)
            FieldPrint(text: workspace ?? "No project", color: Hy.displayDim)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 14)
        .frame(height: 36)
        .frame(maxWidth: 420)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Hy.display))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Hy.keyRim, lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(status). Project: \(workspace ?? "none")")
    }
}

// MARK: - Rows

/// One rendered transcript row. The agent's private work stream (reasoning,
/// tool calls, and tool results) is one calm activity surface; user and final
/// assistant messages remain the primary reading hierarchy.
private enum TranscriptRowModel: Identifiable, Equatable {
    case user(AgentSessionController.TranscriptItem)
    case assistant(AgentSessionController.TranscriptItem)
    case activity([AgentSessionController.TranscriptItem])
    case meta(AgentSessionController.TranscriptItem)

    var id: String {
        switch self {
        case .user(let item), .assistant(let item), .meta(let item):
            return item.id.uuidString
        case .activity(let items):
            return "activity-" + (items.first?.id.uuidString ?? "empty")
        }
    }
}

private extension ChatView {
    /// Groups the flat transcript into display rows.
    static func makeDisplayRows(
        _ transcript: [AgentSessionController.TranscriptItem]
    ) -> [TranscriptRowModel] {
        var rows: [TranscriptRowModel] = []
        var buffer: [AgentSessionController.TranscriptItem] = []
        func flush() {
            if !buffer.isEmpty {
                rows.append(.activity(buffer))
                buffer = []
            }
        }
        for item in transcript {
            switch item.kind {
            case .user:
                flush(); rows.append(.user(item))
            case .assistant:
                flush(); rows.append(.assistant(item))
            case .toolCall, .toolResult, .reasoning:
                buffer.append(item)
            case .checkpoint, .notice:
                flush(); rows.append(.meta(item))
            }
        }
        flush()
        return rows
    }

    @ViewBuilder
    func rowView(_ row: TranscriptRowModel) -> some View {
        switch row {
        case .user(let item):
            UserBubble(item: item)
        case .assistant(let item):
            AssistantMessage(item: item)
        case .activity(let items):
            AgentActivityCard(items: items)
        case .meta(let item):
            MetaRow(item: item)
        }
    }
}

/// The last eight rows stay at full strength, the next four at 60 %, older
/// ones at 40 %. Hovering a row brings it back.
private struct HyAgedRow<Content: View>: View {
    let age: Int
    @ViewBuilder var content: Content
    @State private var hovering = false

    var body: some View {
        content
            .opacity(hovering ? 1 : (age < 8 ? 1 : age < 12 ? 0.6 : 0.4))
            .animation(Hy.Motion.out(Hy.Motion.t4), value: hovering)
            .onHover { hovering = $0 }
    }
}
