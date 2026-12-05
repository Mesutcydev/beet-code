import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct SessionNavigationView: View {
    let store: RemoteStore
    @State private var path: [UUID] = []
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    var body: some View {
        Group {
            if horizontalSizeClass == .regular {
                NavigationSplitView {
                    SessionListView(store: store, onOpen: { path = [$0] }, selectedSessionID: path.last)
                        .navigationSplitViewColumnWidth(min: 280, ideal: 330, max: 390)
                } detail: {
                    NavigationStack {
                        if let sessionID = path.last {
                            ConversationView(store: store, sessionID: sessionID)
                        } else {
                            VStack(spacing: 14) {
                                RemoteBeaconMark(size: 44, ambientHalo: true)
                                Text("Choose a conversation")
                                    .font(.headline)
                                    .foregroundStyle(RemoteInstrument.ink)
                                Text("Your chats stay synced in the conversation library.")
                                    .font(.subheadline)
                                    .foregroundStyle(RemoteInstrument.secondaryInk)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(RemoteInstrument.reading)
                        }
                    }
                }
            } else {
                NavigationStack(path: $path) {
                    SessionListView(store: store, onOpen: { path.append($0) })
                        .navigationDestination(for: UUID.self) { ConversationView(store: store, sessionID: $0) }
                }
            }
        }
        .alert(store.errorTitle, isPresented: errorBinding) { Button("OK") { store.errorMessage = nil } }
            message: { Text(store.errorMessage ?? "Unknown error") }
        .task(id: RemoteNotificationCenter.shared.pendingNavigation) {
            guard let target = RemoteNotificationCenter.shared.pendingNavigation else { return }
            guard await store.openNotification(target) else {
                if RemoteNotificationCenter.shared.pendingNavigation == target {
                    RemoteNotificationCenter.shared.pendingNavigation = nil
                }
                return
            }
            if path.last != target.sessionID { path = [target.sessionID] }
            if RemoteNotificationCenter.shared.pendingNavigation == target {
                RemoteNotificationCenter.shared.pendingNavigation = nil
            }
        }
    }
    private var errorBinding: Binding<Bool> { Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } }) }
}

struct SessionListView: View {
    let store: RemoteStore
    let onOpen: (UUID) -> Void
    var selectedSessionID: UUID? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var search = ""
    @State private var filter = SessionFilter.all
    @State private var showStartSession = false
    @State private var showSharing = false
    @State private var showComputers = false
    @State private var showControl = false
    @State private var showBotRuns = false
    @State private var showDiagnostics = false
    @State private var showSettings = false
    @State private var startBotID = ""
    @State private var deferredSessionID: UUID?

    private var visible: [RemoteSessionSummary] {
        store.sessions.filter { session in
            (filter == .all || session.isCode == (filter == .code))
                && (search.isEmpty
                    || session.title.localizedCaseInsensitiveContains(search)
                    || session.workspace.localizedCaseInsensitiveContains(search))
        }
    }

    private var liveSessions: [RemoteSessionSummary] { store.sessions.filter(\.isRunning) }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                FieldHomeHeader(
                    isLive: store.isConnected && !liveSessions.isEmpty,
                    onShare: { showSharing = true },
                    onSettings: { showSettings = true })

                FieldMacDisplay(
                    name: store.activeComputerName,
                    subtitle: store.connectionSubtitle,
                    isConnected: store.isConnected,
                    isWorking: store.isConnecting,
                    live: liveSessions.first,
                    liveCount: liveSessions.count,
                    onTap: {
                        if store.isConnected { showComputers = true }
                        else { Task { await store.connectSaved() } }
                    })
                    .padding(.top, 16)

                if let live = liveSessions.first, store.isConnected {
                    HStack(spacing: 8) {
                        Button { onOpen(live.id) } label: {
                            Label { Text("RESUME") } icon: {
                                Image(systemName: "play.fill").foregroundStyle(RemoteInstrument.signal)
                            }
                            .frame(maxWidth: .infinity, minHeight: 48)
                        }
                        .buttonStyle(RemoteKeyButtonStyle(isSelected: true))
                        .accessibilityLabel("Resume \(live.title)")
                        Button {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            Task { await store.stop(live.id) }
                        } label: {
                            Label { Text("STOP") } icon: {
                                RoundedRectangle(cornerRadius: 1).frame(width: 9, height: 9)
                            }
                            .frame(maxWidth: .infinity, minHeight: 48)
                        }
                        .buttonStyle(RemoteKeyButtonStyle())
                        .frame(maxWidth: 130)
                        .accessibilityLabel("Stop \(live.title)")
                    }
                    .font(.system(.caption, design: .monospaced).weight(.medium))
                    .tracking(1)
                    .padding(.top, 10)
                } else if !store.isConnected && !store.isConnecting {
                    Button { Task { await store.connectSaved() } } label: {
                        Label("RECONNECT", systemImage: "arrow.clockwise")
                            .font(.system(.caption, design: .monospaced).weight(.medium))
                            .tracking(1)
                            .frame(maxWidth: .infinity, minHeight: 48)
                    }
                    .buttonStyle(RemoteKeyButtonStyle(prominent: true))
                    .padding(.top, 10)
                }

                if let notice = store.backgroundNotice, !notice.isEmpty {
                    HStack(spacing: 10) {
                        FieldLED(color: RemoteInstrument.signal)
                        Text(notice)
                            .font(.caption)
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
                                .frame(width: 44, height: 44)
                        }
                        .buttonStyle(VampScalePressStyle(scale: 0.9))
                        .accessibilityLabel("Dismiss notice")
                    }
                    .padding(.leading, 14)
                    .remoteFaceplate(radius: 10)
                    .padding(.top, 10)
                }

                FieldBotPads(
                    runs: store.botRuns,
                    isConnected: store.isConnected,
                    onStart: { id in
                        startBotID = id
                        showStartSession = true
                    },
                    onControl: { showControl = true },
                    onRuns: { showBotRuns = true })
                    .padding(.top, 22)

                HStack(alignment: .center) {
                    FieldPrint(text: "Sessions · \(visible.count)")
                        .contentTransition(.numericText())
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    FieldFilterSwitch(selection: $filter)
                }
                .padding(.top, 24)

                if visible.isEmpty {
                    RemoteEmptySessions(
                        isSearching: !search.isEmpty || filter != .all,
                        isConnected: store.isConnected,
                        onStart: { startBotID = ""; showStartSession = true },
                        onClearSearch: { search = ""; filter = .all })
                        .padding(.top, 10)
                } else {
                    SessionGroup(sessions: visible, store: store, onOpen: onOpen, selectedSessionID: selectedSessionID)
                        .padding(.top, 4)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 20)
            .frame(maxWidth: RemoteInstrument.contentWidth)
            .frame(maxWidth: .infinity)
        }
        .background(RemoteInstrument.canvas.ignoresSafeArea())
        .scrollDismissesKeyboard(.interactively)
        .refreshable { try? await store.refresh() }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(spacing: 10) {
                SearchField(text: $search, placeholder: "Search sessions", height: 54)
                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    startBotID = ""
                    showStartSession = true
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: "plus").font(.system(size: 18, weight: .bold))
                        Text("NEW").font(.system(size: 10, weight: .semibold, design: .monospaced)).tracking(1)
                    }
                    .frame(width: 64, height: 54)
                }
                .buttonStyle(RemoteKeyButtonStyle(prominent: true, radius: 12))
                .disabled(!store.isConnected)
                .accessibilityLabel("Start a new session")
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 8)
            .frame(maxWidth: RemoteInstrument.contentWidth)
            .frame(maxWidth: .infinity)
            .background {
                RemoteInstrument.canvas
                    .ignoresSafeArea(edges: .bottom)
                    .overlay(alignment: .top) { VampHairline() }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .fullScreenCover(isPresented: $showStartSession, onDismiss: openDeferredSession) {
            StartSessionSheet(store: store, initialBotID: startBotID) { sessionID in
                deferredSessionID = sessionID
                showStartSession = false
            }
        }
        .sheet(isPresented: $showSharing) { RemoteShareSheet(store: store) }
        .sheet(isPresented: $showSettings) {
            RemoteSettingsSheet(
                store: store,
                onSwitchComputer: { showComputers = true },
                onDiagnostics: { showDiagnostics = true })
        }
        .sheet(isPresented: $showBotRuns, onDismiss: openDeferredSession) {
            RemoteBotsView(store: store) { sessionID in
                deferredSessionID = sessionID
                showBotRuns = false
            }
        }
        .sheet(isPresented: $showComputers) { ComputerSwitcherSheet(store: store) }
        .sheet(isPresented: $showDiagnostics) {
            NavigationStack {
                RemoteDiagnosticsSettingsView()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { showDiagnostics = false }
                        }
                    }
            }
        }
        .fullScreenCover(isPresented: $showControl) { RemoteControlView(store: store) }
    }

    private func openDeferredSession() {
        guard let sessionID = deferredSessionID else { return }
        deferredSessionID = nil
        Task { @MainActor in
            await Task.yield()
            onOpen(sessionID)
        }
    }
}

private enum SessionFilter: String, CaseIterable {
    case all, chat, code
}

extension RemoteSessionSummary {
    var isCode: Bool { mode == "code" || !(workspacePath ?? "").isEmpty }
}

extension RemoteSessionDetail {
    var isCode: Bool { mode == "code" || !(workspacePath ?? "").isEmpty }
}

/// Logo tile, name, and the two utility keys.
private struct FieldHomeHeader: View {
    let isLive: Bool
    let onShare: () -> Void
    let onSettings: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            RemoteLogoTile(size: 40, isActive: isLive)
            VStack(alignment: .leading, spacing: 2) {
                Text("Vamp Companion")
                    .font(.title3.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                FieldPrint(text: "For Vamp Assistant on Mac")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            FieldIconKey(symbol: "square.and.arrow.up", label: "Share clipboard or files", action: onShare)
            FieldIconKey(symbol: "slider.horizontal.3", label: "Settings", action: onSettings)
        }
    }
}

/// The black LCD: which Mac, how it is reached, and the run in progress.
private struct FieldMacDisplay: View {
    let name: String
    let subtitle: String
    let isConnected: Bool
    let isWorking: Bool
    let live: RemoteSessionSummary?
    let liveCount: Int
    let onTap: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var ledColor: Color {
        if isWorking { return RemoteInstrument.signal }
        return isConnected ? RemoteInstrument.led : RemoteInstrument.beacon
    }

    private var state: String {
        if isWorking { return "LINKING" }
        return isConnected ? (live == nil ? "STANDBY" : "ONLINE") : "OFFLINE"
    }

    var body: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onTap()
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    FieldLED(color: ledColor, size: 7)
                    Text(name.uppercased()).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(isConnected ? "SWITCH ›" : (isWorking ? state : "TAP TO RETRY"))
                        .foregroundStyle(RemoteInstrument.displayDim)
                }
                .font(.system(.caption, design: .monospaced))

                Line()
                    .stroke(style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    .foregroundStyle(Color(white: 0.18))
                    .frame(height: 1)
                    .padding(.vertical, 10)

                if let live, isConnected {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(liveCount > 1 ? "RUN 1/\(liveCount)" : "RUN 01")
                            .foregroundStyle(Color(red: 1, green: 0.42, blue: 0.2))
                        Text(live.isCode ? live.workspace.uppercased() : "CHAT")
                            .foregroundStyle(RemoteInstrument.displayDim)
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        Text(live.phase.uppercased()).lineLimit(1)
                    }
                    .font(.system(.caption2, design: .monospaced))
                    Text(live.title)
                        .font(.title3.weight(.medium))
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        .multilineTextAlignment(.leading)
                        .padding(.top, 4)
                    FieldScanner()
                        .padding(.top, 12)
                } else {
                    Text(state)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(isConnected ? RemoteInstrument.displayDim
                                         : Color(red: 1, green: 0.42, blue: 0.2))
                    Text(subtitle)
                        .font(.title3.weight(.medium))
                        .multilineTextAlignment(.leading)
                        .padding(.top, 4)
                    if isWorking { FieldScanner().padding(.top, 12) }
                }
            }
            .foregroundStyle(RemoteInstrument.displayInk)
            .padding(EdgeInsets(top: 12, leading: 14, bottom: 14, trailing: 14))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RemoteInstrument.display, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.black, lineWidth: 1)
            }
            .padding(3)
            .background(RemoteInstrument.track, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        }
        .buttonStyle(VampScalePressStyle(scale: 0.99))
        .disabled(isWorking)
        .accessibilityLabel(accessibilityText)
        .accessibilityHint(isConnected ? "Switch computer" : "Retry connection")
        .accessibilityAddTraits(live == nil ? .isButton : [.isButton, .updatesFrequently])
    }

    private var accessibilityText: String {
        var text = "\(name), \(state.lowercased()). \(subtitle)"
        if let live, isConnected { text += ". Running: \(live.title), \(live.phase)" }
        return text
    }

    private struct Line: Shape {
        func path(in rect: CGRect) -> Path {
            Path { $0.move(to: CGPoint(x: 0, y: rect.midY)); $0.addLine(to: CGPoint(x: rect.maxX, y: rect.midY)) }
        }
    }
}

/// Five specialists plus the Mac control pad, laid out like a sampler.
private struct FieldBotPads: View {
    let runs: [RemoteBotRun]
    let isConnected: Bool
    let onStart: (String) -> Void
    let onControl: () -> Void
    let onRuns: () -> Void

    private static let symbols = ["general": "bubble.left", "builder": "hammer", "reviewer": "eye",
                                  "navigator": "location.north", "researcher": "books.vertical"]
    private static let short = ["general": "ASSIST", "builder": "BUILD", "reviewer": "REVIEW",
                                "navigator": "NAVIGATE", "researcher": "RESEARCH"]

    private var activeCount: Int { runs.filter { !$0.isTerminal }.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                FieldPrint(text: "Bots").accessibilityAddTraits(.isHeader)
                Spacer()
                Button(action: onRuns) {
                    HStack(spacing: 5) {
                        if activeCount > 0 { FieldLED(color: RemoteInstrument.signal) }
                        FieldPrint(text: activeCount > 0 ? "\(activeCount) running ›" : "Runs ›",
                                   color: RemoteInstrument.ink)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(VampScalePressStyle(scale: 0.95))
                .accessibilityLabel(activeCount > 0 ? "\(activeCount) bot runs in progress" : "Bot runs")
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(Array(RemoteBotProfile.profiles.enumerated()), id: \.element.id) { index, profile in
                    FieldPad(
                        index: index + 1,
                        title: Self.short[profile.id] ?? profile.name.uppercased(),
                        symbol: Self.symbols[profile.id] ?? "sparkle",
                        isLive: runs.contains { !$0.isTerminal && $0.profileID == profile.id }
                    ) { onStart(profile.id) }
                    .disabled(!isConnected)
                    .accessibilityLabel("Start a chat with \(profile.name)")
                    .accessibilityHint(profile.subtitle)
                }
                FieldPad(index: RemoteBotProfile.profiles.count + 1, title: "MAC", symbol: "display",
                         isLive: false, inverted: true, action: onControl)
                    .accessibilityLabel("Control Mac")
                    .accessibilityHint("Screen, keyboard and mouse")
            }
        }
    }
}

private struct FieldPad: View {
    let index: Int
    let title: String
    let symbol: String
    let isLive: Bool
    var inverted = false
    let action: () -> Void

    var body: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            VStack(spacing: 7) {
                Image(systemName: symbol).font(.system(size: 22, weight: .light))
                Text(title)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .tracking(0.6)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity, minHeight: 78)
            .overlay(alignment: .topLeading) {
                Text("\(index)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(inverted ? RemoteInstrument.plateDim : RemoteInstrument.secondaryInk)
                    .padding(.leading, 8).padding(.top, 6)
            }
            .overlay(alignment: .topTrailing) {
                if isLive { FieldLED(color: RemoteInstrument.signal).padding(8) }
            }
        }
        .buttonStyle(RemoteKeyButtonStyle(isSelected: inverted, radius: 10))
        .accessibilityValue(isLive ? "Running" : "")
    }
}

private struct FieldFilterSwitch: View {
    @Binding var selection: SessionFilter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            ForEach(SessionFilter.allCases, id: \.self) { option in
                let selected = option == selection
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    withAnimation(reduceMotion ? nil : RemoteInstrument.snappy) { selection = option }
                } label: {
                    Text(option.rawValue.uppercased())
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .tracking(0.6)
                        .foregroundStyle(selected ? RemoteInstrument.plateInk : RemoteInstrument.secondaryInk)
                        .padding(.horizontal, 11)
                        .frame(height: 30)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(RemoteInstrument.plate)
                            }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(option.rawValue.capitalized)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(.horizontal, 2)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(RemoteInstrument.track)
                .frame(height: 34)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Filter sessions")
    }
}

struct SessionGroup: View {
    let sessions: [RemoteSessionSummary]
    var store: RemoteStore? = nil
    var onOpen: ((UUID) -> Void)? = nil
    var selectedSessionID: UUID? = nil
    @State private var pendingDelete: RemoteSessionSummary?
    @State private var renaming: RemoteSessionSummary?
    @State private var renameDraft = ""

    var body: some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(sessions.enumerated()), id: \.element.id) { offset, session in
                Group {
                    if let onOpen {
                        Button { onOpen(session.id) } label: { SessionRow(session: session, index: offset + 1) }
                    } else {
                        NavigationLink(value: session.id) { SessionRow(session: session, index: offset + 1) }
                    }
                }
                .buttonStyle(RemoteSessionButtonStyle(separatorLeading: 0))
                .background(selectedSessionID == session.id ? RemoteInstrument.recess : .clear)
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(RemoteInstrument.signal)
                        .frame(width: 3)
                        .padding(.vertical, 10)
                        .opacity(selectedSessionID == session.id ? 1 : 0)
                        .allowsHitTesting(false)
                }
                .accessibilityAddTraits(selectedSessionID == session.id ? .isSelected : [])
                .contextMenu {
                    if store != nil {
                        Button("Rename", systemImage: "pencil") {
                            renameDraft = session.title
                            renaming = session
                        }
                        Button("Delete", systemImage: "trash", role: .destructive) {
                            pendingDelete = session
                        }
                    }
                }
            }
        }
        .confirmationDialog(
            "Delete this chat?",
            isPresented: Binding(get: { pendingDelete != nil },
                                 set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible,
            presenting: pendingDelete) { session in
                Button("Delete", role: .destructive) {
                    Task {
                        if await store?.deleteSession(session.id) == true {
                            UINotificationFeedbackGenerator().notificationOccurred(.success)
                        }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { session in
                Text("“\(session.title)” is removed from your Mac. This cannot be undone.")
            }
        .alert("Rename chat", isPresented: Binding(get: { renaming != nil },
                                                   set: { if !$0 { renaming = nil } })) {
            TextField("Chat name", text: $renameDraft)
            Button("Rename") {
                guard let session = renaming else { return }
                let title = renameDraft
                Task { _ = await store?.renameSession(session.id, title: title) }
            }
            .disabled(renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Choose a short name that is easy to find in history.")
        }
    }
}

struct RemoteReasoningSelector: View {
    let modelName: String
    let efforts: [String]
    let defaultEffort: String?
    @Binding var selection: String?
    @Environment(\.remoteAppearance) private var appearance

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Reasoning", systemImage: "brain.head.profile")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text((selection ?? defaultEffort ?? "Auto").uppercased())
                    .font(.caption2.monospaced().weight(.bold))
                    .foregroundStyle(BeetTheme.accentBright)
            }
            Text("Choose how much thinking \(modelName) should use.")
                .font(.caption)
                .foregroundStyle(RemoteInstrument.secondaryInk)
            ScrollView(.horizontal) {
                HStack(spacing: 7) {
                    reasoningButton("Auto", value: nil)
                    ForEach(efforts, id: \.self) { effort in
                        reasoningButton(effort.capitalized, value: effort)
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
        .padding(14)
        .remoteFaceplate(radius: 16)
    }

    private func reasoningButton(_ title: String, value: String?) -> some View {
        let selected = selection == value
        return Button(title) {
            UISelectionFeedbackGenerator().selectionChanged()
            selection = value
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(selected ? RemoteInstrument.plateInk : RemoteInstrument.secondaryInk)
        .padding(.horizontal, 14)
        .frame(minHeight: 40)
        .background(
            selected ? RemoteInstrument.plate : RemoteInstrument.recess,
            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .buttonStyle(VampScalePressStyle(scale: 0.95))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct SearchField: View {
    @Binding var text: String
    var placeholder = "Search conversations"
    var height: CGFloat = 44
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(RemoteInstrument.ink)
                .accessibilityHidden(true)
            TextField(placeholder, text: $text, prompt: Text(placeholder).foregroundStyle(RemoteInstrument.secondaryInk))
                .textInputAutocapitalization(.never)
                .focused($isFocused)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Clear search")
                .buttonStyle(.plain)
                .foregroundStyle(RemoteInstrument.secondaryInk)
            }
        }
        .padding(.leading, 14)
        .frame(minHeight: height)
        .remoteRecess(focused: isFocused, radius: 12)
    }
}

struct SessionRow: View {
    let session: RemoteSessionSummary
    var index: Int? = nil
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            if let index {
                Text(index < 100 ? String(format: "%02d", index) : "\(index)")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(RemoteInstrument.secondaryInk)
                    .frame(minWidth: 20, alignment: .leading)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(session.title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(RemoteInstrument.ink)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .multilineTextAlignment(.leading)
                FieldPrint(text: "\(session.isCode ? session.workspace : "Chat") · \(session.messageCount) msg")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if session.isRunning {
                HStack(spacing: 5) {
                    FieldLED(color: RemoteInstrument.signal)
                    FieldPrint(text: session.phase, color: RemoteInstrument.ink)
                }
                .fixedSize()
            } else {
                FieldPrint(text: timeLabel).fixedSize()
            }
        }
        .padding(.vertical, 10)
        .frame(minHeight: 60, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(session.isRunning ? [.isButton, .updatesFrequently] : .isButton)
    }

    private var timeLabel: String {
        let date = Date(timeIntervalSince1970: session.updatedAt)
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
        if let days = calendar.dateComponents([.day], from: date, to: .now).day, days < 7 {
            return date.formatted(.dateTime.weekday(.abbreviated))
        }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }
}

struct RemoteSessionButtonStyle: ButtonStyle {
    var isLast: Bool = false
    var separatorLeading: CGFloat = 66
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? RemoteInstrument.recess.opacity(0.85) : Color.clear)
            .overlay(alignment: .bottom) {
                if !isLast {
                    VampHairline().padding(.leading, separatorLeading)
                }
            }
            .animation(reduceMotion ? nil : RemoteInstrument.snappy, value: configuration.isPressed)
    }
}

struct RemotePressButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? RemoteInstrument.recess.opacity(0.6) : .clear)
            .scaleEffect(configuration.isPressed && isEnabled && !reduceMotion ? 0.985 : 1.0)
            .opacity(isEnabled ? 1 : 0.46)
            .animation(reduceMotion ? nil : RemoteInstrument.snappy, value: configuration.isPressed)
    }
}

struct RemoteEmptySessions: View {
    let isSearching: Bool
    var isConnected = true
    var onStart: (() -> Void)? = nil
    var onClearSearch: (() -> Void)? = nil
    @Environment(\.remoteAppearance) private var appearance

    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(RemoteInstrument.recess)
                    .frame(width: 58, height: 58)
                    .overlay { Circle().strokeBorder(RemoteInstrument.seam.opacity(0.7), lineWidth: 0.75) }
                if isSearching {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(BeetTheme.accentBright)
                } else {
                    RemoteBeaconMark(size: 28, ambientHalo: true)
                }
            }
            .accessibilityHidden(true)

            VStack(spacing: 6) {
                Text(isSearching ? "No matching sessions" : "Ready when you are")
                    .font(.headline.weight(.semibold))
                Text(isSearching
                     ? "Try another title or project name."
                     : "Start a chat, pick a specialist bot, or continue a session from your Mac.")
                    .font(.subheadline)
                    .foregroundStyle(RemoteInstrument.secondaryInk)
                    .multilineTextAlignment(.center)
            }

            if isSearching, let onClearSearch {
                Button("Clear search", action: onClearSearch)
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(RemoteSecondaryButtonStyle())
                    .controlSize(.large)
            } else if !isSearching, let onStart {
                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    onStart()
                } label: {
                    Label("Start a chat", systemImage: "plus.bubble.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(minWidth: 190, minHeight: 48)
                }
                .buttonStyle(RemotePrimaryButtonStyle())
                .disabled(!isConnected)
                .accessibilityHint(isConnected ? "" : "Connect to your Mac first")
                .padding(.top, 4)
            }
        }
        .padding(.vertical, 32)
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity)
        .remoteFaceplate(radius: 20)
    }
}
