import Foundation
import os
import XCTest
import SwiftUI
import UIKit
@testable import BeetCodeRemoteIOS

final class RemoteProtocolRegressionTests: XCTestCase {
    @MainActor func testNewChatReusesSelectionThenLoadedModelThenAvailableSource() {
        let local = RemoteStartModelOption(id: "local|huihui", name: "Huihui", source: "local",
            detail: "Downloaded", reasoningEfforts: nil, defaultReasoningEffort: nil)
        let api = RemoteStartModelOption(id: "api|gpt", name: "API model", source: "api",
            detail: "OpenAI", reasoningEfforts: nil, defaultReasoningEffort: nil)
        let catalog = [local, api]
        XCTAssertEqual(StartSessionSheet.preferredModel(in: catalog, source: "api",
            selectedID: api.id, loadedID: local.id, allowSourceFallback: true)?.id, api.id)
        XCTAssertEqual(StartSessionSheet.preferredModel(in: catalog, source: "api",
            selectedID: "removed", loadedID: local.id, allowSourceFallback: true)?.id, local.id)
        XCTAssertEqual(StartSessionSheet.preferredModel(in: [api], source: "local",
            selectedID: "", loadedID: nil, allowSourceFallback: true)?.id, api.id)
        XCTAssertNil(StartSessionSheet.preferredModel(in: [api], source: "local",
            selectedID: "", loadedID: nil, allowSourceFallback: false),
            "An explicit source choice must remain on that source")
        XCTAssertNil(StartSessionSheet.preferredModel(in: [], source: "local",
            selectedID: "removed", loadedID: local.id, allowSourceFallback: true))
    }

    func testProviderDirectoryDecodesConnectionAndSetupState() throws {
        let data = Data(#"{"providers":[{"id":"openAI","name":"OpenAI","kind":"builtIn","configured":true,"baseURL":"https://api.openai.com/v1","needsMacSetup":false},{"id":"custom","name":"Custom","kind":"builtIn","configured":false,"baseURL":null,"needsMacSetup":true}]}"#.utf8)
        let providers = try JSONDecoder().decode(RemoteProviderEnvelope.self, from: data).providers

        XCTAssertEqual(providers.map(\.id), ["openAI", "custom"])
        XCTAssertTrue(providers[0].configured)
        XCTAssertTrue(providers[0].isReady)
        XCTAssertTrue(providers[1].needsMacSetup)
        XCTAssertFalse(providers[1].isReady)
        XCTAssertNil(providers[1].baseURL)
    }

    func testUnauthorizedResponseRequiresPairingAndPreservesServerMessage() {
        let body = Data(#"{"error":"The saved access token expired."}"#.utf8)
        let error = RemoteAPIClient.responseError(statusCode: 401, data: body)

        XCTAssertTrue(error.requiresPairing)
        XCTAssertEqual(error.errorDescription, "The saved access token expired.")
    }

    func testNonAuthenticationResponseDoesNotRequestPairing() {
        let error = RemoteAPIClient.responseError(statusCode: 423, fallback: "The Mac is locked.")

        XCTAssertFalse(error.requiresPairing)
        XCTAssertEqual(error.errorDescription, "The Mac is locked.")
    }

    func testRevisionOrderingRejectsOnlyAnOlderVersionedSnapshot() {
        XCTAssertFalse(RemoteStore.shouldAcceptSessionRevision(current: 42, incoming: 41))
        XCTAssertTrue(RemoteStore.shouldAcceptSessionRevision(current: 42, incoming: 42))
        XCTAssertTrue(RemoteStore.shouldAcceptSessionRevision(current: 42, incoming: 43))
        XCTAssertTrue(RemoteStore.shouldAcceptSessionRevision(current: 42, incoming: nil))
        XCTAssertTrue(RemoteStore.shouldAcceptSessionRevision(current: nil, incoming: 1))
    }

    func testServerMessageIdentitySurvivesSnapshotContentChanges() throws {
        let first = try decodeMessage(id: "session:message:17", content: "Working", timestamp: 10)
        let updated = try decodeMessage(id: "session:message:17", content: "Finished", timestamp: 11)

        XCTAssertEqual(first.id, updated.id)
        XCTAssertEqual(updated.id, "session:message:17")
    }

    func testLegacySavedComputerDecodesWithoutNewMetadata() throws {
        let id = UUID()
        let data = Data(#"{"id":"\#(id.uuidString)","name":"Studio Mac","baseURL":"http:\/\/192.168.1.10:9575"}"#.utf8)
        let computer = try JSONDecoder().decode(PairedBeetCodeComputer.self, from: data)

        XCTAssertEqual(computer.id, id)
        XCTAssertNil(computer.tokenExpiresAt)
        XCTAssertNil(computer.networkKind)
    }

    func testStatusDecodesTokenExpiryAndTransportKind() throws {
        let data = Data(#"{"pairedClients":1,"networkKind":"localNetwork","tokenExpiresAt":1798761600,"isRunning":false,"phase":"idle","queuedTasks":0}"#.utf8)
        let status = try JSONDecoder().decode(RemoteStatus.self, from: data)

        XCTAssertEqual(status.networkKind, "localNetwork")
        XCTAssertEqual(status.tokenExpiresAt, 1_798_761_600)
    }

    func testMacControlStatusDecodesRemoteUnlockCapability() throws {
        let data = Data(#"{"enabled":true,"screenRecording":true,"accessibility":true,"ready":false,"locked":true,"remoteUnlockEnabled":true,"remoteUnlockAvailable":true,"remoteUnlockMessage":"Enter the Mac login password.","displays":[]}"#.utf8)
        let status = try JSONDecoder().decode(RemoteMacControlStatus.self, from: data)

        XCTAssertTrue(status.locked == true)
        XCTAssertTrue(status.remoteUnlockEnabled == true)
        XCTAssertTrue(status.remoteUnlockAvailable == true)
        XCTAssertEqual(status.remoteUnlockMessage, "Enter the Mac login password.")
        XCTAssertTrue(status.shouldOfferRemoteUnlock)
    }

    func testLegacyMacControlStatusLeavesRemoteUnlockUnavailable() throws {
        let data = Data(#"{"enabled":true,"screenRecording":true,"accessibility":true,"ready":false,"locked":true}"#.utf8)
        let status = try JSONDecoder().decode(RemoteMacControlStatus.self, from: data)

        XCTAssertNil(status.remoteUnlockEnabled)
        XCTAssertNil(status.remoteUnlockAvailable)
        XCTAssertNil(status.remoteUnlockMessage)
        XCTAssertFalse(status.shouldOfferRemoteUnlock)
    }

    func testLockedStatusDoesNotOfferPasswordFieldOnUnencryptedPath() throws {
        let data = Data(#"{"enabled":true,"screenRecording":true,"accessibility":true,"ready":false,"locked":true,"remoteUnlockEnabled":true,"remoteUnlockAvailable":false,"remoteUnlockMessage":"Remote Unlock requires the encrypted Tailscale connection."}"#.utf8)
        let status = try JSONDecoder().decode(RemoteMacControlStatus.self, from: data)

        XCTAssertFalse(status.shouldOfferRemoteUnlock)
    }

    func testKeyboardTransitionCannotReplaceStableStreamViewport() {
        let size = CGSize(width: 393, height: 852)

        XCTAssertTrue(RemoteViewportStability.shouldAccept(
            size,
            keyboardOverlayVisible: false,
            keyboardInset: 0))
        XCTAssertFalse(RemoteViewportStability.shouldAccept(
            size,
            keyboardOverlayVisible: true,
            keyboardInset: 0), "the overlay flag must close the notification-ordering race")
        XCTAssertFalse(RemoteViewportStability.shouldAccept(
            size,
            keyboardOverlayVisible: false,
            keyboardInset: 320))
    }

    func testHoverDeltaUsesVampDirectRelativePath() {
        let delta = RemoteDisplayMapping.hoverDelta(dx: 10, dy: -6)

        XCTAssertEqual(delta.dx, 12.33238075793812, accuracy: 0.000001)
        XCTAssertEqual(delta.dy, -7.399428454762871, accuracy: 0.000001)
    }

    @MainActor
    func testSlowHoverRequestCoalescesLatestMotion() async {
        let firstRequestStarted = expectation(description: "first input request started")
        let allRequestsFinished = expectation(description: "coalesced input delivered")
        let gate = InputRequestGate()
        var received: [RemoteInputCommand] = []

        let sender = RemoteInputSender(sendCommands: { commands in
            if commands.first == .relative(dx: 1, dy: 0), gate.claimFirstRequest() {
                firstRequestStarted.fulfill()
                await gate.wait()
            }
            received.append(contentsOf: commands)
            if received.last == .relative(dx: 5, dy: 0) {
                allRequestsFinished.fulfill()
            }
        })

        sender.enqueue(.relative(dx: 1, dy: 0))
        await fulfillment(of: [firstRequestStarted], timeout: 2)
        sender.enqueue(.relative(dx: 2, dy: 0))
        sender.flush()
        sender.enqueue(.relative(dx: 3, dy: 0))
        sender.flush()
        await gate.release()
        await fulfillment(of: [allRequestsFinished], timeout: 2)

        XCTAssertEqual(received, [.relative(dx: 1, dy: 0), .relative(dx: 5, dy: 0)])
        XCTAssertEqual(sender.sentCount, 2)
        XCTAssertEqual(sender.pendingCount, 0)
        XCTAssertNil(sender.lastError)
        sender.stop()
    }

    private func decodeMessage(id: String, content: String, timestamp: Double) throws -> RemoteMessage {
        let object: [String: Any] = [
            "id": id,
            "role": "assistant",
            "content": content,
            "timestamp": timestamp,
        ]
        let data = try JSONSerialization.data(withJSONObject: object)
        return try JSONDecoder().decode(RemoteMessage.self, from: data)
    }
}

/// Lets one asynchronous test request stay in flight while newer samples arrive.
private final class InputRequestGate: @unchecked Sendable {
    private let state = OSAllocatedUnfairLock(
        initialState: (isFirstRequestClaimed: false, continuation: nil as CheckedContinuation<Void, Never>?)
    )

    func claimFirstRequest() -> Bool {
        state.withLock { values in
            guard !values.isFirstRequestClaimed else { return false }
            values.isFirstRequestClaimed = true
            return true
        }
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            state.withLock { values in
                values.continuation = continuation
            }
        }
    }

    func release() async {
        let continuation = state.withLock { values -> CheckedContinuation<Void, Never>? in
            let continuation = values.continuation
            values.continuation = nil
            return continuation
        }
        continuation?.resume()
    }
}

/// Renders production surfaces with isolated in-memory data, never saved credentials.
/// Images are XCTest attachments; this is not a second application or a preview route.
final class RemoteInstrumentRenderingTests: XCTestCase {
    @MainActor func testConfigurationPanels() async throws {
        RemoteStubProtocol.handler.withLock { $0 = { request in
            let payload: String
            switch request.url!.path {
            case "/api/status": payload = #"{"pairedClients":1,"networkKind":"tailscale","isRunning":false,"phase":"idle","queuedTasks":0}"#
            case "/api/sessions": payload = #"{"sessions":[]}"#
            case "/api/models": payload = #"{"models":[{"id":"qwen","name":"Qwen3.5 9B MLX 4bit","source":"local","detail":"On your Mac"}]}"#
            case "/api/workspaces": payload = #"{"workspaces":[]}"#
            case "/api/bot-computers": payload = #"{"computers":[]}"#
            case "/api/bot-runs": payload = #"{"runs":[]}"#
            default: return (404, Data(#"{"error":"Unknown endpoint"}"#.utf8))
            }
            return (200, Data(payload.utf8))
        } }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RemoteStubProtocol.self]
        let session = URLSession(configuration: configuration)
        let store = RemoteStore(connectionStorage: MemoryConnectionStorage([
            PairedBeetCodeComputer(name: "Studio Mac", baseURL: URL(string: "http://192.168.1.1:9575")!)
        ]), apiSession: session, observesNotifications: false, drafts: RemoteDraftStore(directory: nil))
        defer { store.forgetSavedMac(); session.invalidateAndCancel() }
        try await store.refresh()
        XCTAssertTrue(store.isConnected)
        await store.loadStartModels()
        XCTAssertEqual(store.startModels.count, 1)
        let phone = CGSize(width: 402, height: 874)
        let ipad = CGSize(width: 834, height: 1194)
        let empty = StartSessionSheet(store: store, initialBotID: "", onStarted: { _ in })
        let populated = StartSessionSheet(store: store, initialBotID: "",
            initialPrompt: "Plan a focused release review. Check the changes, explain the risks, and list the next steps.", onStarted: { _ in })
        let settings = RemoteSettingsSheet(store: store, onSwitchComputer: {}, onDiagnostics: {})
        try await capture(empty, name: "panel-new-session", size: phone)
        try await capture(populated, name: "panel-task-ready", size: phone)
        try await capture(populated, name: "panel-task-accessibility", size: phone, accessibility: true)
        try await capture(populated, name: "panel-task-ipad", size: ipad)
        try await capture(populated, name: "panel-task-landscape", size: CGSize(width: 874, height: 402), compactHeight: true)
        try await capture(settings, name: "panel-settings-connected", size: phone)
        try await capture(settings, name: "panel-settings-accessibility", size: phone, accessibility: true)
        try await capture(settings, name: "panel-settings-ipad", size: ipad)
        store.forgetSavedMac()
        XCTAssertFalse(store.isConnected)
        try await capture(settings, name: "panel-settings-disconnected", size: phone)
    }

    @MainActor func testComposerIntrinsicSizing() {
        for width in [320.0, 402.0, 740.0] {
            func height(_ text: String, compact: Bool = false) -> CGFloat {
                let view = RemoteComposer(draft: .constant(text), isRunning: false, onSend: {}, onStop: {})
                    .environment(\.dynamicTypeSize, .large)
                    .environment(\.verticalSizeClass, compact ? .compact : .regular)
                let host = UIHostingController(rootView: view)
                return host.sizeThatFits(in: CGSize(width: width, height: 1000)).height
            }
            let empty = height("")
            // Keep the sculpted two-row composer compact and bounded at rest.
            XCTAssertLessThanOrEqual(empty, 130, "Composer must remain bounded at width \(width)")
            XCTAssertGreaterThanOrEqual(empty, 96)
            XCTAssertEqual(height("A short draft"), empty, accuracy: 2)
            let six = height("One\nTwo\nThree\nFour\nFive\nSix")
            XCTAssertGreaterThan(six, empty + 60)
            XCTAssertEqual(height("One\nTwo\nThree\nFour\nFive\nSix\nSeven\nEight"), six, accuracy: 2)
            XCTAssertLessThan(height("One\nTwo\nThree\nFour", compact: true), six)
        }
    }

    @MainActor func testAdvancedAccessBankFitsNarrowLayouts() {
        for (width, typeSize, minimumHeight) in [
            (288.0, DynamicTypeSize.large, 50.0),
            (288.0, DynamicTypeSize.accessibility3, 117.0),
        ] {
            let bank = RemoteAdvancedAccessBank(
                autoMode: .constant(true),
                fullAccess: .constant(false)
            )
            .environment(\.dynamicTypeSize, typeSize)
            let host = UIHostingController(rootView: bank)
            let fitted = host.sizeThatFits(in: CGSize(width: width, height: 400))
            XCTAssertLessThanOrEqual(fitted.width, width + 0.5)
            XCTAssertGreaterThanOrEqual(fitted.height, minimumHeight)
        }
    }

    @MainActor func testCompactDesignStates() async throws {
        try await capture(RemoteKeyStatePreview(), name: "keycap-states", size: CGSize(width: 402, height: 600))
        try await capture(RemoteKeyStatePreview(), name: "keycap-contrast-states", size: CGSize(width: 402, height: 600), increasedContrast: true)
        try await capture(RemoteComposerFixture(), name: "composer-design", size: CGSize(width: 402, height: 874))
        try await capture(RemoteComposerFixture(), name: "composer-small", size: CGSize(width: 320, height: 700), narrow: true)
        try await capture(RemoteComposerFixture(), name: "composer-split", size: CGSize(width: 375, height: 900), narrow: true)
        try await capture(RemoteComposerFixture(), name: "composer-accessibility", size: CGSize(width: 402, height: 874), accessibility: true)
    }

    @MainActor func testConnectionLostAtShortHeight() async throws {
        try await capture(RemoteControlUnavailableState(title: "Mac unavailable",
            message: "The connection was interrupted. Your existing session stays on your Mac. Reconnect when your Mac is available.",
            status: "CONNECTION LOST", symbol: "wifi.slash", isWorking: false, topInset: 0, bottomInset: 0,
            primaryTitle: "Reconnect", primaryAction: {}, dismiss: {}),
            name: "27-connection-lost-landscape-accessibility", size: CGSize(width: 874, height: 402),
            accessibility: true, compactHeight: true)
    }

    @MainActor func testProductionSurfaceMatrix() async throws {
        let store = RemoteStore(connectionStorage: MemoryConnectionStorage([]), observesNotifications: false,
                                drafts: RemoteDraftStore(directory: nil))
        let detail = try JSONDecoder().decode(RemoteSessionDetail.self, from: Data(#"{"id":"11111111-1111-1111-1111-111111111111","title":"A quieter workspace","workspace":"Chat","modelID":"GPT-5 Codex","isRunning":false,"phase":"idle","streamingText":"","messages":[{"id":"1","role":"user","content":"Help me plan a calmer workspace.","timestamp":1},{"id":"2","role":"assistant","content":"Start with the things you use every day.\n\n**1. Clear the desk**\nKeep your display, keyboard, and one notebook within reach.\n\n**2. Give everything a place**\nUse a small tray for cables and a shelf for everything else.","timestamp":2}]}"#.utf8))
        store.selectedSession = detail
        store.sessions = [RemoteSessionSummary(id: detail.id, title: detail.title, workspace: "Personal", workspacePath: nil,
            mode: "chat", messageCount: 8, updatedAt: Date().timeIntervalSince1970 - 120, isRunning: false, phase: "idle", queueState: nil)]
        store.startModels = [RemoteStartModelOption(id: "codex", name: "GPT-5 Codex", source: "local",
            detail: "On your Mac", reasoningEfforts: nil, defaultReasoningEffort: nil)]
        let chat = NavigationStack { ConversationView(store: store, sessionID: detail.id) }
        let settings = RemoteSettingsSheet(store: store, onSwitchComputer: {}, onDiagnostics: {})
        let models = RemoteModelPickerSheet(models: store.startModels, source: .constant("local"), selectedModelID: .constant("codex"))
        let tablet = UIDevice.current.userInterfaceIdiom == .pad
        let size = tablet ? CGSize(width: 834, height: 1194) : CGSize(width: 402, height: 874)
        try await capture(chat, name: "01-chat", size: size)
        try await capture(chat, name: "02-chat-keyboard", size: size, focusEditor: true)
        store[draftFor: detail.id] = "Review the iOS layout.\nCheck portrait and landscape.\nPreserve every existing action.\nSummarize the changes.\nCheck long prompts as well.\nKeep Send reachable."
        try await capture(chat, name: "03-chat-multiline", size: size)
        store[draftFor: detail.id] = ""
        try await capture(chat, name: "04-chat-accessibility", size: size, accessibility: true)
        try await capture(SessionNavigationView(store: store), name: "05-sessions", size: size)
        try await capture(StartSessionSheet(store: store, initialBotID: "", onStarted: { _ in }), name: "06-new-session", size: size)
        try await capture(RemoteBotsView(store: store, onOpen: { _ in }), name: "07-bots", size: size)
        try await capture(NavigationStack {
            RemoteBotDetailView(store: store, profile: RemoteBotProfile.profile(id: "builder"), selectedModelID: .constant("codex"), onOpen: { _ in })
        }, name: "08-bot-detail-chat", size: size)
        try await capture(NavigationStack {
            RemoteBotDetailView(store: store, profile: RemoteBotProfile.profile(id: "builder"), selectedModelID: .constant("codex"), initialMode: "run", onOpen: { _ in })
        }, name: "09-bot-detail-run", size: size)
        try await capture(models, name: "10-models", size: size)
        try await capture(RemoteComposerToolsSheet(onChoose: { _ in }), name: "11-tools", size: size)
        let pending = try JSONDecoder().decode(RemotePendingInteraction.self, from: Data(#"{"kind":"approval","toolName":"edit_file","summary":"Update the screen title","preview":{"kind":"diff","path":"Views/Chat.swift","content":"- Text(\"Chat\")\n+ Text(\"Conversation\")","added":1,"removed":1}}"#.utf8))
        try await capture(VStack { Spacer(); PendingInteractionView(pending: pending, onResolve: { _ in }) }
            .background(RemoteInstrument.canvas), name: "12-approval", size: size)
        try await capture(PairingView(store: store), name: "13-pairing", size: size)
        try await capture(RemoteControlUnavailableState(title: "Mac unavailable", message: "Tap to retry the connection to your Mac.",
            status: "CONNECTION LOST", symbol: "wifi.slash", isWorking: false, topInset: 0, bottomInset: 0,
            primaryTitle: "Reconnect", primaryAction: {}, dismiss: {}), name: "14-connection-lost", size: size)
        try await capture(RemoteShareSheet(store: store), name: "15-sharing", size: size)
        try await capture(settings, name: "16-settings", size: size)
        try await capture(settings, name: "17-settings-accessibility", size: size, accessibility: true)
        try await capture(ScrollView {
            RemoteNoticeLabel(title: "The selected Mac is temporarily unavailable",
                detail: "Your draft is saved. Reconnect to the same Mac to continue this conversation and review any pending approvals.",
                actionTitle: "Retry connection")
                .padding(16)
        }.background(RemoteInstrument.canvas), name: "25-long-warning-accessibility", size: size, accessibility: true)
        try await capture(VStack {
            RemoteApprovalSummary(text: String(repeating: "Review this requested change before allowing it. Your Mac will only apply the operation after your explicit approval. ", count: 12))
            Button("Allow once") {}.buttonStyle(RemotePrimaryButtonStyle())
            Button("Decline", role: .destructive) {}
        }.padding(16).background(RemoteInstrument.canvas), name: "26-long-approval-accessibility", size: size, accessibility: true)
        try await capture(chat, name: "20-chat-landscape", size: CGSize(width: size.height, height: size.width), compactHeight: !tablet)
        if tablet {
            try await capture(SessionNavigationView(store: store), name: "18-sessions-split", size: CGSize(width: 1194, height: 834))
            try await capture(RemoteBotsView(store: store, onOpen: { _ in }), name: "21-bots-split", size: CGSize(width: 1194, height: 834))
            try await capture(chat, name: "24-reduced-width", size: CGSize(width: 430, height: 1194), narrow: true)
        }
    }

    @MainActor private func capture<V: View>(_ view: V, name: String, size: CGSize,
        accessibility: Bool = false, focusEditor: Bool = false, compactHeight: Bool = false, narrow: Bool = false,
        increasedContrast: Bool = false) async throws {
        let savedAppearance = UserDefaults.standard.object(forKey: "remoteAppearanceSetting")
        defer { UserDefaults.standard.set(savedAppearance, forKey: "remoteAppearanceSetting") }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previousKeyWindow = scene.windows.first(where: \.isKeyWindow)
        defer { previousKeyWindow?.makeKeyAndVisible() }
        for scheme in [ColorScheme.light, .dark] {
            UserDefaults.standard.set(scheme == .dark ? "dark" : "light", forKey: "remoteAppearanceSetting")
            let window = UIWindow(windowScene: scene)
            window.frame = focusEditor ? scene.coordinateSpace.bounds : CGRect(origin: .zero, size: size)
            let controller = UIHostingController(rootView: view
                .foregroundStyle(RemoteInstrument.ink).tint(RemoteInstrument.orange)
                .environment(\.remoteAppearance, scheme == .dark ? .dark : .light)
                .environment(\.colorScheme, scheme)
                .environment(\.dynamicTypeSize, accessibility ? .accessibility2 : .large)
                .environment(\.horizontalSizeClass, !narrow && size.width >= 700 ? .regular : .compact)
                .environment(\.verticalSizeClass, compactHeight ? .compact : .regular))
            controller.traitOverrides.accessibilityContrast = increasedContrast ? .high : .normal
            controller.overrideUserInterfaceStyle = scheme == .dark ? .dark : .light
            window.rootViewController = controller
            window.makeKeyAndVisible()
            controller.view.frame = window.bounds
            try await Task.sleep(for: .milliseconds(400))
            if focusEditor {
                func editor(in view: UIView) -> UIView? {
                    if view is UITextField || view is UITextView { return view }
                    return view.subviews.lazy.compactMap { editor(in: $0) }.first
                }
                // Rendering can take longer than one fixed delay while other
                // build gates are running. Wait for the actual editor, keeping
                // failure bounded instead of sampling an unmounted view.
                let deadline = Date().addingTimeInterval(5)
                while editor(in: controller.view) == nil && Date() < deadline {
                    controller.view.setNeedsLayout(); controller.view.layoutIfNeeded()
                    try await Task.sleep(for: .milliseconds(100))
                }
                XCTAssertTrue(try XCTUnwrap(editor(in: controller.view)).becomeFirstResponder())
                try await Task.sleep(for: .milliseconds(500))
            }
            controller.view.setNeedsLayout()
            controller.view.layoutIfNeeded()
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                // The fixture window is not the app's foreground scene. Waiting
                // for screen updates can block indefinitely on newer runtimes.
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = "\(UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone")-\(name)-\(scheme == .dark ? "dark" : "light")-fixture"
            attachment.lifetime = .keepAlways
            add(attachment)
            controller.view.endEditing(true)
            window.isHidden = true
            window.rootViewController = nil
        }
    }

    func testAcceptedResponseDecodesBothAcceptedAndOKHostPayloads() throws {
        let acceptedOnly = try JSONDecoder().decode(
            RemoteAcceptedResponse.self,
            from: Data(#"{"accepted":true}"#.utf8))
        XCTAssertTrue(acceptedOnly.isAccepted)

        let deletedLegacy = try JSONDecoder().decode(
            RemoteAcceptedResponse.self,
            from: Data(#"{"ok":true,"deleted":true}"#.utf8))
        XCTAssertTrue(deletedLegacy.isAccepted)
        XCTAssertEqual(deletedLegacy.deleted, true)

        let revokedLegacy = try JSONDecoder().decode(
            RemoteAcceptedResponse.self,
            from: Data(#"{"ok":true,"revoked":true}"#.utf8))
        XCTAssertTrue(revokedLegacy.isAccepted)
        XCTAssertEqual(revokedLegacy.revoked, true)
    }

    @MainActor func testDiagnosticsSetPhaseDeduplicatesRepeatedPlayingFrames() {
        let diag = RemoteControlDiagnostics.shared
        diag.resetSession()
        let before = diag.crumbs.count
        for _ in 0..<60 {
            diag.setPhase("playing")
        }
        XCTAssertEqual(diag.crumbs.count, before + 1)
    }

    func testAVCCContainsIDRDetectsIDRAndRejectsNonIDR() {
        // Length=2 (0x00000002), NAL type 5 (IDR = 0x65)
        let idr = Data([0x00, 0x00, 0x00, 0x02, 0x65, 0x88])
        XCTAssertTrue(RemoteH264Decoder.avccContainsIDR(idr))
        // Length=2, NAL type 1 (non-IDR slice = 0x41)
        let pFrame = Data([0x00, 0x00, 0x00, 0x02, 0x41, 0x9A])
        XCTAssertFalse(RemoteH264Decoder.avccContainsIDR(pFrame))
        // Truncated malformed payload must fail closed without trapping
        XCTAssertFalse(RemoteH264Decoder.avccContainsIDR(Data([0x00, 0x00, 0x00, 0x10, 0x65])))
    }

    func testTLSPinningDelegateComputesBase64URLSHA256Fingerprint() {
        // SHA-256("vamp-tls-pin") known base64url (43 chars, no padding)
        let fp = RemoteTLSPinningDelegate.fingerprint(for: Data("vamp-tls-pin".utf8))
        XCTAssertEqual(fp.count, 43)
        XCTAssertFalse(fp.contains("+"))
        XCTAssertFalse(fp.contains("/"))
        XCTAssertFalse(fp.contains("="))
        XCTAssertEqual(fp, RemoteTLSPinningDelegate.fingerprint(for: Data("vamp-tls-pin".utf8)))
        XCTAssertNotEqual(fp, RemoteTLSPinningDelegate.fingerprint(for: Data("other-cert".utf8)))
    }

    func testPairedComputerCodableBackwardsCompatibilityAndTLSPinState() throws {
        // Legacy persisted JSON without tlsFingerprint or hostID must decode cleanly.
        let legacyJSON = Data(#"""
        {
          "id": "11111111-1111-1111-1111-111111111111",
          "name": "Legacy Mac",
          "baseURL": "http://192.168.1.10:9575"
        }
        """#.utf8)
        let legacy = try JSONDecoder().decode(PairedBeetCodeComputer.self, from: legacyJSON)
        XCTAssertEqual(legacy.name, "Legacy Mac")
        XCTAssertNil(legacy.tlsFingerprint)
        XCTAssertNil(legacy.hostID)
        XCTAssertFalse(legacy.isTLSPinned)

        // New pinned TLS 1.3 profile round-trips with isTLSPinned == true.
        let pinned = PairedBeetCodeComputer(
            name: "Studio Mac",
            baseURL: URL(string: "https://192.168.1.42:9576")!,
            networkKind: "localNetwork",
            tlsFingerprint: "abc_123-XYZ",
            hostID: "host-uuid-42")
        XCTAssertTrue(pinned.isTLSPinned)
        let encoded = try JSONEncoder().encode(pinned)
        let decoded = try JSONDecoder().decode(PairedBeetCodeComputer.self, from: encoded)
        XCTAssertEqual(decoded, pinned)
        XCTAssertTrue(decoded.isTLSPinned)
    }

    @MainActor func testDiscoveredVampMacPairingAddressRoundTripsThroughStoreParse() throws {
        let discovered = DiscoveredVampMac(
            id: "host-42",
            name: "Mesut's Mac",
            host: "192.168.1.42",
            port: 9576,
            isTLS: true,
            tlsFingerprint: "fp_test-123",
            hostID: "host-42")
        XCTAssertEqual(
            discovered.pairingAddress,
            "https://192.168.1.42:9576/?fp=fp_test-123&hid=host-42")

        let parsed = try RemoteStore.parse(
            address: discovered.pairingAddress,
            explicitCode: "654321")
        XCTAssertEqual(parsed.url.absoluteString, "https://192.168.1.42:9576")
        XCTAssertEqual(parsed.code, "654321")
        XCTAssertEqual(parsed.tlsFingerprint, "fp_test-123")
        XCTAssertEqual(parsed.hostID, "host-42")

        // QR URL carrying pair code + pin + hostID also parses cleanly without explicit code.
        let qrParsed = try RemoteStore.parse(
            address: "https://100.90.4.3:9576/?pair=123456&fp=qr_pin-99&hid=mac-99",
            explicitCode: "")
        XCTAssertEqual(qrParsed.url.absoluteString, "https://100.90.4.3:9576")
        XCTAssertEqual(qrParsed.code, "123456")
        XCTAssertEqual(qrParsed.tlsFingerprint, "qr_pin-99")
        XCTAssertEqual(qrParsed.hostID, "mac-99")
    }
}

final class TranscriptBlockTests: XCTestCase {
    func testToolMessagesGroupIntoStepsAndPairResultsInOrder() throws {
        let json = #"""
        [{"id":"1","role":"user","content":"go","timestamp":1},
         {"id":"2","role":"toolCall","content":"{\"path\":\"a.swift\"}","toolName":"read_file","timestamp":2},
         {"id":"3","role":"toolCall","content":"{\"path\":\"b.swift\"}","toolName":"read_file","timestamp":3},
         {"id":"4","role":"toolResult","content":"A","toolName":"read_file","timestamp":4},
         {"id":"5","role":"toolResult","content":"boom","toolName":"read_file","failed":true,"timestamp":5},
         {"id":"6","role":"assistant","content":"done","timestamp":6},
         {"id":"7","role":"toolResult","content":"orphan","timestamp":7}]
        """#
        let messages = try JSONDecoder().decode([RemoteMessage].self, from: Data(json.utf8))
        let blocks = TranscriptBlock.make(messages)
        XCTAssertEqual(blocks.map(\.id), ["1", "tools-2", "6", "tools-7"])
        guard case .tools(let steps) = blocks[1] else { return XCTFail("expected a tool block") }
        XCTAssertEqual(steps.count, 2)
        XCTAssertEqual(steps[0].result?.content, "A", "results pair with the first open call")
        XCTAssertEqual(steps[0].summary, "A")
        XCTAssertTrue(steps[1].failed)
        guard case .tools(let orphan) = blocks[3] else { return XCTFail("expected a tool block") }
        XCTAssertNil(orphan[0].call)
    }
}
