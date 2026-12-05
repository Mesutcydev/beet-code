import Foundation
import AppKit
import SwiftUI
import XCTest
@testable import BeetCode

@MainActor
final class AppearanceConvergenceTests: XCTestCase {
    func testAppearanceRoundTripsThroughIsolatedPreferences() {
        let domain = "com.beetcode.tests.appearance.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let settings = SettingsStore(defaults: defaults, persistentDomainName: domain,
                                     apiTokenService: domain)
        for requested in AppAppearance.allCases {
            settings.appearance = requested
            let restored = SettingsStore(defaults: defaults, persistentDomainName: domain,
                                         apiTokenService: domain)
            XCTAssertEqual(restored.appearance, requested)
        }
    }

    func testSystemOverrideDoesNotFallBackToSavedLightOrDark() {
        for saved in AppAppearance.allCases {
            let requested = AppAppearance.resolved(saved: saved, override: .system)
            XCTAssertEqual(requested, .system)
            XCTAssertNil(requested.colorScheme)
        }
    }

    func testSavedAppearanceRemainsTheProductionRequest() {
        for saved in AppAppearance.allCases {
            XCTAssertEqual(AppAppearance.resolved(saved: saved, override: nil), saved)
        }
    }

    func testAppKitFollowsTheSameRequest() {
        let previous = Theme.currentAppearance
        defer { Theme.applyAppearance(previous) }
        for requested in AppAppearance.allCases {
            Theme.applyAppearance(requested)
            XCTAssertEqual(Theme.currentAppearance, requested)
            switch requested {
            case .light:
                XCTAssertEqual(NSApplication.shared.appearance?.bestMatch(from: [.aqua, .darkAqua]), .aqua)
            case .dark, .oled:
                XCTAssertEqual(NSApplication.shared.appearance?.bestMatch(from: [.aqua, .darkAqua]), .darkAqua)
            case .system:
                XCTAssertNil(NSApplication.shared.appearance)
            }
        }
    }

    func testOLEDChangeInvalidatesObservedSurfaces() async {
        let previous = Theme.currentAppearance
        defer { Theme.applyAppearance(previous) }
        Theme.applyAppearance(.dark)
        let changed = expectation(description: "Reading surface refreshes")
        withObservationTracking {
            _ = Theme.readingSurface
        } onChange: {
            changed.fulfill()
        }
        Theme.applyAppearance(.oled)
        await fulfillment(of: [changed], timeout: 1)
    }

    func testOLEDSurfacesAreBlackAndDarkRemainsDistinct() {
        let previous = Theme.currentAppearance
        defer { Theme.applyAppearance(previous) }
        Theme.applyAppearance(.oled)
        XCTAssertEqual(AppAppearance.oled.colorScheme, .dark)
        func resolved(_ surface: Color) -> NSColor {
            var color = NSColor.black
            NSAppearance(named: .darkAqua)!.performAsCurrentDrawingAppearance {
                color = NSColor(surface).usingColorSpace(.sRGB)!
            }
            return color
        }
        for surface in [Theme.workspaceCanvas, Theme.readingSurface, Theme.headerSurface, Theme.navigationSurface] {
            let color = resolved(surface)
            XCTAssertEqual(color.redComponent, 0, accuracy: 0.001)
            XCTAssertEqual(color.greenComponent, 0, accuracy: 0.001)
            XCTAssertEqual(color.blueComponent, 0, accuracy: 0.001)
        }
        Theme.applyAppearance(.dark)
        XCTAssertGreaterThan(resolved(Theme.readingSurface).redComponent, 0.05)
    }

    func testNeutralCanvasResolvesForBothSystemAppearances() {
        func components(_ name: NSAppearance.Name) -> NSColor {
            var color = NSColor.black
            NSAppearance(named: name)!.performAsCurrentDrawingAppearance {
                color = NSColor(Theme.workspaceCanvas).usingColorSpace(.sRGB)!
            }
            return color
        }
        // OLED black is an explicit opt-in that an earlier test can leave on;
        // pin it off so the dark ground below is the default one.
        let wasOLED = Hy.oled
        defer { Hy.oled = wasOLED }
        Hy.oled = false
        let light = components(.aqua)
        let dark = components(.darkAqua)
        XCTAssertGreaterThan(light.redComponent, 0.8)
        XCTAssertLessThan(dark.redComponent, 0.2)
        // Field Unit ground: #E8E7E3 light, #111111 dark.
        XCTAssertEqual(light.redComponent, 232.0 / 255, accuracy: 0.005)
        XCTAssertEqual(light.greenComponent, 231.0 / 255, accuracy: 0.005)
        XCTAssertEqual(light.blueComponent, 227.0 / 255, accuracy: 0.005)
        XCTAssertEqual(dark.redComponent, 17.0 / 255, accuracy: 0.005)
        XCTAssertEqual(dark.greenComponent, 17.0 / 255, accuracy: 0.005)
        XCTAssertEqual(dark.blueComponent, 17.0 / 255, accuracy: 0.005)
    }
}

// MARK: - Stream display filter ("thinking thinking…" fix)

final class StreamDisplayFilterTests: XCTestCase {

    func testCompleteThinkBlockHidden() {
        // Complete block with both opening and closing delimiters (some Qwen
        // finetunes use the Chinese '思考' marker instead of <think> tags).
        let raw = "I must consider the file layout. 思考 I am thinking 思考 The fix is here."
        let (visible, reasoning) = StreamDisplayFilter.display(raw: raw)
        XCTAssertEqual(visible, "The fix is here.")
        XCTAssertFalse(reasoning)
    }

    func testLoneThinkMarkerKeepsPrecedingTextAndShowsReasoning() {
        // A single marker is ambiguous (the word means "thinking" in ordinary
        // prose): only the tail is hidden, preceding text survives, and the
        // reasoning indicator is on while the block is unclosed.
        let raw = "Working on it. 思考 still pondering the parser"
        let (visible, reasoning) = StreamDisplayFilter.display(raw: raw)
        XCTAssertEqual(visible, "Working on it.")
        XCTAssertTrue(reasoning)
    }

    func testThinkMarkerPairAfterVisibleTextStripsThroughClose() {
        // A second pair later in the message is stripped the same way.
        let raw = "思考 hmm 思考 Answer. 思考 more reasoning 思考 Done."
        let (visible, reasoning) = StreamDisplayFilter.display(raw: raw)
        XCTAssertEqual(visible, "Done.")
        XCTAssertFalse(reasoning)
    }

    func testOpenThinkBlockShowsReasoningState() {
        let raw = "<think>still pondering…"
        let (visible, reasoning) = StreamDisplayFilter.display(raw: raw)
        XCTAssertEqual(visible, "")
        XCTAssertTrue(reasoning)
    }

    func testOpenFunctionXMLNeverLeaksIntoLiveAnswer() {
        let raw = "I'll inspect it. <function name=\"list_directory\"><param name=\"path\">/tmp"
        let (visible, reasoning) = StreamDisplayFilter.display(raw: raw)
        XCTAssertEqual(visible, "I'll inspect it.")
        XCTAssertTrue(reasoning)
    }

    func testLiveReasoningTextExtractsOpenAndClosedBlocks() {
        let raw = "<think>first pass</think>Answer <think>still working"
        XCTAssertEqual(StreamDisplayFilter.reasoningText(raw: raw), "first pass\n\nstill working")
    }

    func testLiveReasoningTextExtractsChineseMarkers() {
        let raw = "思考先检查构建 思考答案"
        XCTAssertEqual(StreamDisplayFilter.reasoningText(raw: raw), "先检查构建")
    }

    func testRepetitionFillerIsReasoning() {
        let raw = "thinking thinking thinking thinking thinking"
        let (visible, reasoning) = StreamDisplayFilter.display(raw: raw)
        XCTAssertTrue(reasoning)
        XCTAssertFalse(visible.contains("thinking"))
    }

    func testRepetitionFollowedByRealTextKeepsText() {
        // When filler is followed by real text, the filler is no longer at the tail,
        // so it should NOT be detected as filler (the real text takes precedence).
        let raw = "thinking thinking thinking thinking\nHere is the answer."
        let (visible, reasoning) = StreamDisplayFilter.display(raw: raw)
        XCTAssertFalse(reasoning)
        // The filler at the beginning is preserved since it's not at the tail
        XCTAssertTrue(visible.contains("thinking"))
        XCTAssertTrue(visible.contains("Here is the answer"))
    }

    func testNormalTextUntouched() {
        let raw = "Refactor the parser into two functions."
        let (visible, reasoning) = StreamDisplayFilter.display(raw: raw)
        XCTAssertEqual(visible, raw)
        XCTAssertFalse(reasoning)
    }

    func testFillerDetectionBoundaries() {
        // 3 repeats is NOT filler (needs 4+).
        XCTAssertFalse(StreamDisplayFilter.hasRepetitionFillerTail("thinking thinking thinking"))
        // Different words at the tail break the run.
        XCTAssertFalse(StreamDisplayFilter.hasRepetitionFillerTail("thinking thinking thinking now"))
        // Case + punctuation normalization.
        XCTAssertTrue(StreamDisplayFilter.hasRepetitionFillerTail("Hmm, hmm HMM. hmm hmm"))
        // Short words (< 2 chars) never count as filler.
        XCTAssertFalse(StreamDisplayFilter.hasRepetitionFillerTail("a a a a a a"))
    }
}

// MARK: - Approval overrides ("Always approve" fix)

final class ApprovalOverridesGateTests: XCTestCase {

    private func call(_ name: String, command: String? = nil) -> ParsedToolCall {
        var args: [String: LFJSONValue] = [:]
        if let command { args["command"] = .string(command) }
        return ParsedToolCall(name: name, arguments: .object(args), index: 0)
    }

    func testLiveEditOverrideAutoApprovesWritesMidRun() {
        let overrides = ApprovalOverrides()
        let gate = PermissionGate(workspace: Workspace(root: URL(fileURLWithPath: "/tmp/w")))
        // Before the override: edits ask.
        XCTAssertEqual(gate.decision(for: call("edit_file"), risk: .write), .needsApproval)
        // After tapping "Always approve": same gate value now auto-approves.
        overrides.allowEdits()
        let liveGate = PermissionGate(workspace: gate.workspace, overrides: overrides)
        XCTAssertEqual(liveGate.decision(for: call("edit_file"), risk: .write), .auto)
    }

    func testLiveCommandOverrideStillRespectsCommandPolicy() {
        let overrides = ApprovalOverrides()
        overrides.allowCommands()
        let gate = PermissionGate(workspace: Workspace(root: URL(fileURLWithPath: "/tmp/w")), overrides: overrides)
        // A policy-safe command auto-approves.
        XCTAssertEqual(gate.decision(for: call("run_command", command: "ls"), risk: .execute), .auto)
        // A dangerous command STILL asks — the override never bypasses the
        // allowlist policy (no blanket shell bypass).
        XCTAssertEqual(gate.decision(for: call("run_command", command: "rm -rf /"), risk: .execute), .needsApproval)
    }

    func testOverridesDoNotAffectReadsOrUnknownRisk() {
        let overrides = ApprovalOverrides()
        overrides.allowEdits()
        overrides.allowCommands()
        let gate = PermissionGate(workspace: Workspace(root: URL(fileURLWithPath: "/tmp/w")), overrides: overrides)
        XCTAssertEqual(gate.decision(for: call("read_file"), risk: .read), .auto)
        XCTAssertEqual(gate.decision(for: call("mystery"), risk: .none), .needsApproval)
    }

    func testComputerOverrideIsSessionScopedToComputerActions() {
        let overrides = ApprovalOverrides()
        let gate = PermissionGate(
            workspace: Workspace(root: URL(fileURLWithPath: "/tmp/w")),
            overrides: overrides)
        XCTAssertEqual(
            gate.decision(for: call("computer_click"), risk: .execute), .needsApproval)
        overrides.allowComputer()
        XCTAssertEqual(gate.decision(for: call("computer_click"), risk: .execute), .auto)
        XCTAssertEqual(gate.decision(for: call("mcp_write"), risk: .execute), .needsApproval)
    }
}

@MainActor
final class DesktopPolishRenderingTests: XCTestCase {
    func testNativeChatAndControlPreviews() throws {
        let state = AppState()
        for scheme in [ColorScheme.light, .dark] {
            let store = ComposerStore()
            let content = VStack(alignment: .leading, spacing: 24) {
                UserBubble(item: .init(id: UUID(), kind: .user("Make the workspace calmer and easier to read.")))
                AssistantMessage(item: .init(id: UUID(), kind: .assistant("Start with the essentials.\n\nThe conversation uses one reading column, clear speaker labels, and quiet controls. **Your work stays in focus.**")))
                Spacer(minLength: 20)
                ChatInputWell(store: store)
            }
            .padding(32)
            .frame(width: 900, height: 580)
            .background(Theme.readingSurface)
            .environmentObject(state)
            .environmentObject(state.sessions)
            .environment(\.colorScheme, scheme)
            let host = NSHostingView(rootView: content)
            host.frame = NSRect(x: 0, y: 0, width: 900, height: 580)
            host.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            XCTAssertGreaterThan(png.count, 10_000)
            let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
            attachment.name = "mac-native-chat-\(scheme == .dark ? "dark" : "light")"
            attachment.lifetime = .keepAlways
            add(attachment)
            window.contentView = nil
        }
    }
}

@MainActor
final class WindowRecoveryMenuTests: XCTestCase {
    func testNewWindowIsFoundInsideNestedFileMenu() {
        let root = NSMenu()
        let file = NSMenuItem(title: "File", action: nil, keyEquivalent: "")
        let fileMenu = NSMenu()
        let new = NSMenuItem(title: "New", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        let window = NSMenuItem(title: "New Window", action: #selector(NSDocumentController.newDocument(_:)), keyEquivalent: "n")
        submenu.addItem(window)
        new.submenu = submenu
        fileMenu.addItem(new)
        file.submenu = fileMenu
        root.addItem(file)
        XCTAssertTrue(BeetCodeAppDelegate.newWindowItem(in: root) === window)
        XCTAssertNil(BeetCodeAppDelegate.newWindowItem(in: NSMenu()))
    }
}
