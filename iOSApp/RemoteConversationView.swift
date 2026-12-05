import SwiftUI
import UIKit
import UniformTypeIdentifiers
import PhotosUI

struct ConversationView: View {
    @Bindable var store: RemoteStore
    let sessionID: UUID
    @Environment(\.remoteAppearance) private var appearance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var draft: String { store[draftFor: sessionID] }
    @State private var showModelPicker = false
    @State private var pickerSource = "local"
    @State private var showSharing = false
    @State private var showPhotoPicker = false
    @State private var showImageFiles = false
    @State private var photoSelection: [PhotosPickerItem] = []
    @State private var isImportingImages = false
    @State private var imageImportError: String?
    private var images: [RemoteImageAttachment] {
        guard let computerID = store.activeComputerID else { return [] }
        return store.drafts.images(computerID: computerID, sessionID: sessionID)
    }
    @State private var selectedModelID = ""
    @State private var dismissedErrorMessage: String?

    /// Chat titles arrive as generated Markdown. The navigation bar displays
    /// plain text, so emphasis and code delimiters must be removed before
    /// SwiftUI truncates the title.
    private var displayTitle: String {
        let raw = store.sessions.first(where: { $0.id == sessionID })?.title ?? "Conversation"
        var title = raw
        let emphasisPatterns = [
            #"\*\*([^*\n]+)\*\*"#,
            #"\*([^*\n]+)\*"#,
            #"__([^_\n]+)__"#,
            #"_([^_\n]+)_"#,
            #"`([^`\n]+)`"#,
        ]
        for pattern in emphasisPatterns {
            title = title.replacingOccurrences(
                of: pattern, with: "$1", options: .regularExpression)
        }
        title = title
            .replacingOccurrences(of: "*", with: "")
            .replacingOccurrences(of: "`", with: "")
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return title.isEmpty ? "Conversation" : title
    }

    var body: some View {
        ZStack {
            RemoteInstrument.canvas.ignoresSafeArea()
            if let detail = store.selectedSession, detail.id == sessionID {
                VStack(spacing: 0) {
                    ConversationStatus(
                        detail: detail,
                        models: store.startModels,
                        selectedModelID: $selectedModelID,
                        showsModel: false,
                        isReachable: store.isConnected,
                        isSending: store.sendingSessionIDs.contains(sessionID),
                        onStop: { Task { await store.stop() } },
                        onRefreshModels: { await store.loadStartModels() })
                    if !store.isConnected {
                        RemoteReconnectBanner(store: store)
                            .padding(.horizontal, 14)
                            .padding(.top, 8)
                    }
                    if let notice = store.backgroundNotice, !notice.isEmpty {
                        HStack(spacing: 10) {
                            FieldLED(color: RemoteInstrument.signal)
                            Text(notice)
                                .font(.caption)
                                .foregroundStyle(RemoteInstrument.ink)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 4)
                            Button {
                                withAnimation(reduceMotion ? nil : RemoteInstrument.snappy) {
                                    store.backgroundNotice = nil
                                }
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(RemoteInstrument.secondaryInk)
                                    .frame(width: 28, height: 28)
                                    .hitTarget(8)
                            }
                            .buttonStyle(VampScalePressStyle(scale: 0.92))
                            .accessibilityLabel("Dismiss notice")
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(RemoteInstrument.module)
                        .overlay(alignment: .bottom) { VampHairline() }
                    }
                    MessageTranscript(
                        detail: detail,
                        dismissedErrorMessage: dismissedErrorMessage,
                        onDismissError: { dismissedErrorMessage = detail.error?.message },
                        onRevertCheckpoint: detail.isRunning
                            ? nil
                            : { Task { await store.undoCheckpoint() } })
                    if let pending = detail.pending {
                        PendingInteractionView(
                            pending: pending,
                            isResolving: store.isResolvingPending(pending, sessionID: detail.id)) { value in
                                Task { await store.resolvePending(value) }
                            }
                            .id(pending.requestID ?? pending.kind)
                            .transaction { transaction in transaction.animation = nil }
                    }
                }
            } else {
                ConversationOpeningState(
                    message: store.selectedSessionError ?? store.errorMessage,
                    retry: {
                        await store.select(sessionID: sessionID)
                        await store.loadStartModels()
                    })
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .remoteNavigationChrome()
        .keyboardDismissToolbar()
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 1) {
                    Text(displayTitle)
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let detail = store.selectedSession, detail.id == sessionID {
                        FieldPrint(text: "\(detail.isCode ? (detail.workspace.isEmpty ? "Code" : detail.workspace) : "Chat") · \(currentModelName(detail))")
                    }
                }
                .padding(.horizontal, 4)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
            }
            ToolbarItem(placement: .topBarTrailing) {
                let locked = store.isUpdatingAccess || !store.isConnected
                ConversationAccessMenu(isFullAccess: store.isFullAccessSelected, isLocked: locked) { full in
                    Task { await store.setAccessMode(autoMode: !full, fullAccess: full) }
                }
            }
            .vampUtilityAction()
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let detail = store.selectedSession, detail.id == sessionID {
                VStack(spacing: 8) {
                    if let queued = detail.queued, !queued.isEmpty {
                        QueuedFollowUpsView(items: queued,
                            canSend: store.isConnected && !detail.isRunning &&
                                !store.sendingSessionIDs.contains(sessionID),
                            canRemove: store.isConnected,
                            isUpdating: store.isUpdatingQueue,
                            sendingTaskID: store.sendingQueuedTaskID,
                            onSend: { taskID in
                                Task { await store.sendQueuedTask(taskID, sessionID: sessionID) }
                            },
                            onCancel: { taskID in
                                Task { await store.cancelQueuedTask(taskID, sessionID: sessionID) }
                            })
                    }
                    if let warning = store.drafts.errorMessage {
                        Text(warning)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(RemoteInstrument.orange)
                            .padding(.horizontal, 16)
                            .accessibilityLabel(warning)
                    }
                    if !images.isEmpty || isImportingImages { imageTray }
                    RemoteComposer(
                        draft: $store[draftFor: sessionID],
                        isRunning: detail.isRunning,
                        isReachable: store.isConnected,
                        isSending: store.sendingSessionIDs.contains(sessionID) || store.isUpdatingQueue || isImportingImages,
                        hasError: detail.error != nil,
                        onSend: { send() },
                        onQueue: { send(action: "queue") },
                        onSteer: { send(action: "steer") },
                        onStop: { Task { await store.stop() } },
                        modelName: currentModelName(detail),
                        onSelectModel: {
                            pickerSource = store.startModels.first { $0.id == selectedModelID }?.source ?? "local"
                            showModelPicker = true
                        },
                        onShare: { showSharing = true },
                        modeName: detail.isCode ? "Code" : "Chat",
                        hasImages: !images.isEmpty,
                        onAddPhotos: { if canAddImages { showPhotoPicker = true } },
                        onAddImageFiles: { if canAddImages { showImageFiles = true } },
                        phase: detail.phase)
                }
            }
        }
        .task(id: sessionID) {
            selectedModelID = ""
            dismissedErrorMessage = nil
            await store.select(sessionID: sessionID)
            await store.loadStartModels()
#if DEBUG
            if ProcessInfo.processInfo.environment["BEETCODE_REMOTE_TEST_URL"] != nil,
               let encoded = ProcessInfo.processInfo.environment["BEETCODE_REMOTE_TEST_IMAGE"],
               let data = Data(base64Encoded: encoded), let computerID = store.activeComputerID,
               images.isEmpty, let prepared = try? RemoteImageAttachment.prepare(data) {
                store.drafts.setImages([prepared], computerID: computerID, sessionID: sessionID)
            }
#endif
            if selectedModelID.isEmpty {
                selectedModelID = store.startModels.matching(sessionModelID: store.selectedSession?.modelID ?? "")?.id ?? ""
            }
        }
        .onDisappear {
            store.deselectSession(id: sessionID)
        }
        .onChange(of: selectedModelID) { old, new in
            guard !old.isEmpty, old != new else { return }
            dismissedErrorMessage = store.selectedSession?.error?.message ?? dismissedErrorMessage
        }
        .sheet(isPresented: $showModelPicker) {
            RemoteModelPickerSheet(models: store.startModels,
                modeName: store.selectedSession?.isCode == true ? "Code" : "Chat",
                source: $pickerSource,
                selectedModelID: $selectedModelID, onRefresh: { await store.loadStartModels() },
                loadedLocalModel: store.loadedLocalModel,
                isUnloadingModel: store.isUnloadingModel,
                isConnected: store.isConnected,
                onUnload: { await store.unloadLocalModel() })
                .presentationDetents([.large])
        }
        .sheet(isPresented: $showSharing) { RemoteShareSheet(store: store) }
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoSelection,
                      maxSelectionCount: max(1, RemoteImageAttachment.maximumCount - images.count), matching: .images)
        .onChange(of: photoSelection) { _, items in
            guard !items.isEmpty else { return }
            importPhotos(items)
        }
        .fileImporter(isPresented: $showImageFiles, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): importFiles(urls)
            case .failure(let error): imageImportError = error.localizedDescription
            }
        }
        .alert("Couldn’t attach image", isPresented: Binding(get: { imageImportError != nil }, set: { if !$0 { imageImportError = nil } })) {
            Button("OK", role: .cancel) { imageImportError = nil }
        } message: { Text(imageImportError ?? "") }
    }

    private func currentModelName(_ detail: RemoteSessionDetail) -> String {
        store.startModels.first(where: { $0.id == selectedModelID })?.name ?? detail.modelID
    }

    private var canAddImages: Bool {
        if isImportingImages { return false }
        guard images.count < RemoteImageAttachment.maximumCount else {
            imageImportError = "Attach up to four images per message."
            return false
        }
        return true
    }

    private var imageTray: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                ForEach(images) { attachment in
                    ZStack(alignment: .topTrailing) {
                        if let image = UIImage(data: attachment.data) {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 64, height: 48)
                                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                                .padding(5)
                                .background(RemoteInstrument.plate, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .accessibilityLabel("Attached image")
                        }
                        Button {
                            guard let computerID = store.activeComputerID else { return }
                            withAnimation(reduceMotion ? nil : RemoteInstrument.snappy) {
                                store.drafts.setImages(images.filter { $0.id != attachment.id }, computerID: computerID, sessionID: sessionID)
                            }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(RemoteInstrument.signalInk)
                                .frame(width: 22, height: 22)
                                .background(RemoteInstrument.signal, in: Circle())
                                .hitTarget(11)
                        }
                        .offset(x: 5, y: -5)
                        .accessibilityLabel("Remove image")
                        .disabled(store.sendingSessionIDs.contains(sessionID))
                    }
                    .padding(.top, 5)
                    .padding(.trailing, 5)
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
                }
                if isImportingImages {
                    VampGlyphMatrixLoader(dotSize: 3, spacing: 2.5)
                        .frame(width: 74, height: 58)
                        .background(RemoteInstrument.module, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .accessibilityLabel("Preparing images")
                }
            }
            .padding(.horizontal, 14)
        }
        .scrollIndicators(.hidden)
    }

    private func importPhotos(_ items: [PhotosPickerItem]) {
        guard !isImportingImages, let computerID = store.activeComputerID else { return }
        isImportingImages = true
        Task {
            defer { isImportingImages = false; photoSelection = [] }
            do {
                var prepared: [RemoteImageAttachment] = []
                for item in items {
                    guard let data = try await item.loadTransferable(type: Data.self) else { throw RemoteImageAttachment.ImportError.invalid }
                    prepared.append(try await Task.detached { try RemoteImageAttachment.prepare(data) }.value)
                }
                try appendImages(prepared, computerID: computerID)
            } catch { imageImportError = error.localizedDescription }
        }
    }

    private func importFiles(_ urls: [URL]) {
        guard !isImportingImages, let computerID = store.activeComputerID else { return }
        guard urls.count + images.count <= RemoteImageAttachment.maximumCount else {
            imageImportError = "Attach up to four images per message."
            return
        }
        isImportingImages = true
        Task {
            defer { isImportingImages = false }
            do {
                let prepared = try await Task.detached {
                    try urls.map { url in
                        let access = url.startAccessingSecurityScopedResource()
                        defer { if access { url.stopAccessingSecurityScopedResource() } }
                        guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) <= 50 * 1024 * 1024
                        else { throw RemoteImageAttachment.ImportError.tooLarge }
                        return try RemoteImageAttachment.prepare(Data(contentsOf: url))
                    }
                }.value
                try appendImages(prepared, computerID: computerID)
            } catch { imageImportError = error.localizedDescription }
        }
    }

    private func appendImages(_ added: [RemoteImageAttachment], computerID: UUID) throws {
        let current = store.drafts.images(computerID: computerID, sessionID: sessionID)
        guard current.count + added.count <= RemoteImageAttachment.maximumCount else {
            throw RemoteImageAttachment.ImportError.tooLarge
        }
        store.drafts.setImages(current + added, computerID: computerID, sessionID: sessionID)
    }

    private func send(action: String? = nil) {
        let message = draft
        let sentImages = images
        let computerID = store.activeComputerID
        let modelID = selectedModelID.isEmpty ? nil : selectedModelID
        Task {
            if await store.send(message, modelID: modelID, action: action, sessionID: sessionID, images: sentImages) {
                if let computerID {
                    let sentIDs = Set(sentImages.map(\.id))
                    store.drafts.setImages(store.drafts.images(computerID: computerID, sessionID: sessionID)
                        .filter { !sentIDs.contains($0.id) }, computerID: computerID, sessionID: sessionID)
                }
                if store[draftFor: sessionID] == message { store[draftFor: sessionID] = "" }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            }
        }
    }
}

/// Precision hardware access badge in the chat navigation bar.
private struct ConversationAccessMenu: View {
    let isFullAccess: Bool
    let isLocked: Bool
    let onChange: (Bool) -> Void

    var body: some View {
        Menu {
            Button(action: { onChange(false) }) {
                Label("Auto", systemImage: isFullAccess ? "shield" : "checkmark.shield")
            }
            Button(action: { onChange(true) }) {
                Label("Full access", systemImage: isFullAccess ? "checkmark.shield" : "shield")
            }
        } label: {
            HStack(spacing: 6) {
                FieldLED(color: isFullAccess ? RemoteInstrument.signal : RemoteInstrument.led)
                Text(isFullAccess ? "FULL" : "AUTO")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .tracking(0.8)
            }
            .foregroundStyle(RemoteInstrument.ink)
            .padding(.horizontal, 10)
            .frame(height: 36)
            .modifier(RemoteKeySurface(radius: 9))
            .frame(minHeight: 44)
        }
        .disabled(isLocked)
        .accessibilityLabel("Access mode")
        .accessibilityValue(isFullAccess ? "Full access" : "Auto")
        .accessibilityHint("Choose whether changes require approval")
    }
}

struct ConversationOpeningState: View {
    let message: String?
    let retry: () async -> Void
    @State private var isRetrying = false

    var body: some View {
        VStack(spacing: 16) {
            if message == nil {
                VampGlyphMatrixLoader(dotSize: 4.2, spacing: 4)
                    .padding(16)
                    .background(RemoteInstrument.panel, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(RemoteInstrument.seam.opacity(0.6), lineWidth: 0.75)
                    }
                Text("Opening conversation…")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(RemoteInstrument.secondaryInk)
            } else {
                Image(systemName: "exclamationmark.triangle")
                    .font(.title2)
                    .foregroundStyle(RemoteInstrument.orange)
                Text("Couldn’t open this conversation")
                    .font(.headline)
                Text(message ?? "Try again.")
                    .font(.subheadline)
                    .foregroundStyle(RemoteInstrument.secondaryInk)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                Button {
                    isRetrying = true
                    Task { @MainActor in
                        defer { isRetrying = false }
                        await retry()
                    }
                } label: {
                    if isRetrying { ProgressView().tint(.white) }
                    else { Text("Retry").frame(minWidth: 120) }
                }
                .buttonStyle(RemotePrimaryButtonStyle())
                .disabled(isRetrying)
            }
        }
        .padding(24)
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Sleek Nothing × TE live telemetry strip beneath the conversation nav bar.
struct ConversationStatus: View {
    let detail: RemoteSessionDetail
    let models: [RemoteStartModelOption]
    @Binding var selectedModelID: String
    var showsModel = true
    var isReachable = true
    var isSending = false
    var onStop: (() -> Void)? = nil
    var onRefreshModels: (() async -> Void)? = nil
    @Environment(\.remoteAppearance) private var appearance
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showPicker = false
    @State private var pickerSource = "local"

    private var selectedName: String {
        models.first(where: { $0.id == selectedModelID })?.name ?? detail.modelID
    }

    private var isActive: Bool { isReachable && (detail.isRunning || isSending) }
    private var isCodeMode: Bool { detail.isCode }

    private var statusColor: Color {
        if !isReachable { return RemoteInstrument.ledOff }
        if detail.error != nil { return RemoteInstrument.danger }
        if detail.isRunning || isSending { return RemoteInstrument.signal }
        return RemoteInstrument.led
    }

    private var statusLabel: String {
        if !isReachable { return "OFFLINE" }
        if detail.error != nil { return "ERROR" }
        if isSending { return "SENDING" }
        if detail.isRunning { return detail.phase.uppercased() }
        return "READY"
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            detailedStatus
            compactStatus
        }
        .font(.caption)
        .foregroundStyle(RemoteInstrument.secondaryInk)
        .padding(.horizontal, 16)
        .padding(.vertical, verticalSizeClass == .compact ? 2 : 4)
        .frame(maxWidth: .infinity, minHeight: verticalSizeClass == .compact ? 28 : 34, alignment: .leading)
        .background(RemoteInstrument.canvas)
        .overlay(alignment: .top) { VampHairline() }
        .overlay(alignment: .bottom) { VampHairline() }
        .sheet(isPresented: $showPicker) {
            RemoteModelPickerSheet(
                models: models,
                source: $pickerSource,
                selectedModelID: $selectedModelID,
                onRefresh: onRefreshModels)
                .environment(\.remoteAppearance, appearance)
        }
        .animation(reduceMotion ? nil : RemoteInstrument.motion, value: detail.isRunning)
    }

    private var detailedStatus: some View {
        HStack(spacing: 8) {
            statusIdentity
            Spacer(minLength: 8)
            if showsModel { modelControl }
            statusAction
        }
    }

    private var compactStatus: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                statusIdentity
                Spacer(minLength: 8)
                statusAction
            }
            if showsModel {
                HStack(spacing: 7) {
                    Text(isCodeMode ? "CODE" : "CHAT")
                        .font(.caption2.monospaced().weight(.semibold))
                    if isCodeMode {
                        Text("·")
                        Text(detail.workspace).lineLimit(1)
                    }
                    Text("·")
                    modelControl
                }
            }
        }
    }

    private var statusIdentity: some View {
        HStack(spacing: 7) {
            FieldLED(color: statusColor, lit: isReachable)
            Text(statusLabel)
                .foregroundStyle(detail.error != nil ? RemoteInstrument.danger : RemoteInstrument.ink)
                .contentTransition(.numericText())
            Text("/").foregroundStyle(RemoteInstrument.tertiaryInk)
            Text(isCodeMode ? "CODE" : "CHAT")
            if isCodeMode && !detail.workspace.isEmpty {
                Text("/").foregroundStyle(RemoteInstrument.tertiaryInk)
                Text(detail.workspace.uppercased())
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .font(.system(.caption2, design: .monospaced).weight(.medium))
        .tracking(0.6)
        .foregroundStyle(RemoteInstrument.secondaryInk)
    }

    private var modelControl: some View {
        Group {
            if models.isEmpty {
                Text(detail.modelID).lineLimit(1)
            } else {
                Button {
                    pickerSource = models.first { $0.id == selectedModelID }?.source ?? "local"
                    showPicker = true
                } label: {
                    HStack(spacing: 3) {
                        Text(selectedName).lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(.caption2, design: .monospaced, weight: .medium))
                    }
                }
                .buttonStyle(.plain)
                .disabled(detail.isRunning)
                .accessibilityLabel("Model, \(selectedName)")
                .accessibilityHint("Opens the searchable model list")
            }
        }
    }

    @ViewBuilder
    private var statusAction: some View {
        if detail.isRunning {
            Button(action: { onStop?() }) {
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 1).frame(width: 8, height: 8)
                    Text("STOP")
                        .font(.system(.caption2, design: .monospaced).weight(.medium))
                        .tracking(0.8)
                }
                .padding(.horizontal, 10)
                .frame(minHeight: 26)
            }
            .buttonStyle(RemoteKeyButtonStyle(radius: 6))
            .hitTarget(9)
            .disabled(!isReachable || isSending)
            .accessibilityLabel("Stop the agent")
            .transition(.opacity)
        } else {
            FieldPrint(text: "\(detail.messages.count) msg")
                .contentTransition(.numericText())
        }
    }
}
