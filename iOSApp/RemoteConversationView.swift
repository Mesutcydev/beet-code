import SwiftUI
import UIKit
import UniformTypeIdentifiers
import PhotosUI

struct ConversationView: View {
    @Bindable var store: RemoteStore
    let sessionID: UUID
    @Environment(\.remoteAppearance) private var appearance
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
            RemoteBackdrop()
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
                    }
                    if let notice = store.backgroundNotice, !notice.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: "info.circle.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(RemoteInstrument.orange)
                            Text(notice)
                                .font(.caption)
                                .foregroundStyle(RemoteInstrument.ink)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 4)
                            Button {
                                store.backgroundNotice = nil
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(RemoteInstrument.secondaryInk)
                                    .frame(width: 28, height: 28)
                                    .hitTarget(8)
                            }
                            .buttonStyle(RemotePressButtonStyle())
                            .accessibilityLabel("Dismiss notice")
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(RemoteInstrument.panel)
                        .overlay(alignment: .bottom) {
                            Rectangle().fill(RemoteInstrument.seam.opacity(0.45)).frame(height: 0.5)
                        }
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
                            // Approval is a state transition, not a card
                            // insertion animation. Disabling the card while
                            // the POST and SSE acknowledgement settle keeps
                            // the transcript from jumping or flashing.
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
        }.navigationTitle("").navigationBarTitleDisplayMode(.inline)
            .remoteNavigationChrome()
            .keyboardDismissToolbar()
            .toolbarBackground(BeetTheme.background(appearance).opacity(0.92), for: .navigationBar).toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text(displayTitle)
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.horizontal, 4)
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
                            Text(warning).font(.caption).foregroundStyle(RemoteInstrument.orange)
                                .padding(.horizontal, 16).accessibilityLabel(warning)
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
                            modelName: store.startModels.first(where: { $0.id == selectedModelID })?.name ?? detail.modelID,
                            onSelectModel: {
                                pickerSource = store.startModels.first { $0.id == selectedModelID }?.source ?? "local"
                                showModelPicker = true
                            },
                            onShare: { showSharing = true },
                            modeName: detail.mode == "code" || !(detail.workspacePath ?? "").isEmpty ? "Code" : "Chat",
                            hasImages: !images.isEmpty,
                            onAddPhotos: { if canAddImages { showPhotoPicker = true } },
                            onAddImageFiles: { if canAddImages { showImageFiles = true } })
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
                    modeName: store.selectedSession?.mode == "code" || !(store.selectedSession?.workspacePath ?? "").isEmpty ? "Code" : "Chat",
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
                    HStack(spacing: 2) {
                        if let image = UIImage(data: attachment.data) {
                            Image(uiImage: image).resizable().scaledToFill().frame(width: 52, height: 52)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                                .accessibilityLabel("Attached image")
                        }
                        Button {
                            guard let computerID = store.activeComputerID else { return }
                            store.drafts.setImages(images.filter { $0.id != attachment.id }, computerID: computerID, sessionID: sessionID)
                        } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }
                        .accessibilityLabel("Remove image")
                        .disabled(store.sendingSessionIDs.contains(sessionID))
                    }
                    .padding(4)
                    .background(RemoteInstrument.seam.opacity(0.15), in: RoundedRectangle(cornerRadius: 9))
                }
                if isImportingImages { ProgressView().frame(width: 52, height: 52).accessibilityLabel("Preparing images") }
            }.padding(.horizontal, 12)
        }.scrollIndicators(.hidden)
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
            HStack(spacing: 4) {
                Image(systemName: isFullAccess ? "bolt.shield" : "shield")
                Text(isFullAccess ? "Full" : "Auto")
                    .font(.caption.weight(.semibold))
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .foregroundStyle(RemoteInstrument.ink)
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
        VStack(spacing: 12) {
            if message == nil {
                ProgressView()
                Text("Opening conversation…")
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
                    if isRetrying { ProgressView() }
                    else { Text("Retry") }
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
    @State private var showPicker = false
    @State private var pickerSource = "local"

    private var selectedName: String {
        models.first(where: { $0.id == selectedModelID })?.name ?? detail.modelID
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            detailedStatus
            compactStatus
        }
        .font(.caption)
        .foregroundStyle(BeetTheme.secondaryText(appearance))
        .padding(.horizontal, 16)
        .padding(.vertical, verticalSizeClass == .compact ? 3 : 6)
        .frame(maxWidth: .infinity, minHeight: verticalSizeClass == .compact ? 26 : 34, alignment: .leading)
        .background(BeetTheme.readingSurface(appearance))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(BeetTheme.line(appearance))
                .frame(height: 0.75)
        }
        .sheet(isPresented: $showPicker) {
            RemoteModelPickerSheet(
                models: models,
                source: $pickerSource,
                selectedModelID: $selectedModelID,
                onRefresh: onRefreshModels)
                .environment(\.remoteAppearance, appearance)
        }
    }

    private var detailedStatus: some View {
        HStack(spacing: 7) {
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
            if showsModel { HStack(spacing: 7) {
                Text(detail.mode == "code" || !(detail.workspacePath ?? "").isEmpty ? "Code" : "Chat")
                    .fontWeight(.semibold)
                if detail.mode == "code" || !(detail.workspacePath ?? "").isEmpty {
                    Text("·")
                    Text(detail.workspace).lineLimit(1)
                }
                Text("·")
                modelControl
            } }
        }
    }

    private var statusIdentity: some View {
        HStack(spacing: 7) {
            RemoteSignal(color: !isReachable ? RemoteInstrument.secondaryInk : (detail.error != nil ? RemoteInstrument.danger : (detail.isRunning || isSending ? RemoteInstrument.orange : RemoteInstrument.green)),
                         isActive: isReachable && (detail.isRunning || isSending))
            Text(!isReachable ? "Offline" : detail.error != nil ? "Error" : isSending ? "Sending" : detail.isRunning ? detail.phase.capitalized : "Ready")
                .fontWeight(.semibold)
            Text("·")
            Text(detail.mode == "code" || !(detail.workspacePath ?? "").isEmpty ? "Code" : "Chat")
                .fontWeight(.semibold)
        }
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
                Label("Stop", systemImage: "stop.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)

            }
            .buttonStyle(RemoteKeyButtonStyle(prominent: true))
            .disabled(!isReachable || isSending)
            .accessibilityLabel("Stop the agent")
        } else {
            Label("\(detail.messages.count)", systemImage: "text.bubble")
        }
    }
}
