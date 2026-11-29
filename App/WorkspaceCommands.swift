import SwiftUI

/// Window-scoped actions keep shortcuts from reaching every open chat.
struct WorkspaceActions {
    var newChat: () -> Void
    var openProject: () -> Void
    var settings: () -> Void
    var models: () -> Void
    var devices: () -> Void
    var search: () -> Void
    var palette: () -> Void
    var openPanel: (WorkspacePanel) -> Void
    var resetLayout: () -> Void
    var send: () -> Void
    var stop: () -> Void
    var togglePlan: () -> Void
    var canSend: Bool
    var isRunning: Bool
    var hasProject: Bool
    var activePaneTitle: String
    var canSplitPane: Bool
    var paneGroups: [DockGroup]
    var splitPane: (DockPlacement) -> Void
    var joinGroup: (UUID) -> Void
}

private struct WorkspaceActionsKey: FocusedValueKey { typealias Value = WorkspaceActions }
extension FocusedValues {
    var workspaceActions: WorkspaceActions? {
        get { self[WorkspaceActionsKey.self] }
        set { self[WorkspaceActionsKey.self] = newValue }
    }
}

struct WorkspaceAppCommands: Commands {
    @FocusedValue(\.workspaceActions) private var actions
    @ObservedObject private var settings = SettingsStore.shared

    var body: some Commands {
        CommandGroup(after: .appInfo) { CheckForUpdatesButton() }
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { actions?.settings() }.keyboardShortcut(",", modifiers: .command)
                .disabled(actions == nil)
        }
        CommandGroup(after: .newItem) {
            Button("New Chat") { actions?.newChat() }.keyboardShortcut("n", modifiers: .command)
            Button("Open Project…") { actions?.openProject() }.keyboardShortcut("o", modifiers: [.command, .shift])
            Divider()
            Button("Send / Queue Follow-up") { actions?.send() }
                .keyboardShortcut(ShortcutBinding(rawValue: settings.sendShortcut).keyEquivalent,
                    modifiers: ShortcutBinding(rawValue: settings.sendShortcut).eventModifiers)
                .disabled(actions?.canSend != true)
            Button("Stop") { actions?.stop() }
                .keyboardShortcut(ShortcutBinding(rawValue: settings.stopShortcut).keyEquivalent,
                    modifiers: ShortcutBinding(rawValue: settings.stopShortcut).eventModifiers)
                .disabled(actions?.isRunning != true)
            Button("Toggle Plan Mode") { actions?.togglePlan() }
                .keyboardShortcut(ShortcutBinding(rawValue: settings.planShortcut).keyEquivalent,
                    modifiers: ShortcutBinding(rawValue: settings.planShortcut).eventModifiers)
        }
        CommandMenu("Workspace") {
            Button("Command Palette…") { actions?.palette() }.keyboardShortcut("k", modifiers: .command)
            Button("Search Chats") { actions?.search() }.keyboardShortcut("f", modifiers: .command)
            Divider()
            Button("Models & Connections…") { actions?.models() }.keyboardShortcut("m", modifiers: [.command, .shift])
            Button("Devices") { actions?.devices() }
            Divider()
            ForEach([WorkspacePanel.browser, .changes, .simulator, .context, .activity, .diagnostics, .session]) { panel in
                Button(panel.title) { actions?.openPanel(panel) }
                    .disabled(actions == nil || (panel.needsProject && actions?.hasProject != true))
            }
            Divider()
            Menu("Arrange \(actions?.activePaneTitle ?? "Pane")") {
                ForEach(DockPlacement.allCases.filter { $0 != .center }, id: \.rawValue) { placement in
                    Button(placement.title) { actions?.splitPane(placement) }.disabled(actions?.canSplitPane != true)
                }
                Menu("Move to group") {
                    ForEach(actions?.paneGroups ?? []) { group in
                        Button(group.selected.title) { actions?.joinGroup(group.id) }
                    }
                }
            }
            Button("Reset Layout") { actions?.resetLayout() }
        }
        CommandGroup(after: .help) {
            Button("System Readiness…") { NotificationCenter.default.post(name: .openSystemReadiness, object: nil) }
        }
    }
}

/// The chat and command switcher behind the title pill (⌘K): a search field,
/// recent chats, then commands. Arrows move, Return runs, Escape closes.
struct WorkspaceCommandPalette: View {
    let actions: WorkspaceActions
    let onClose: () -> Void
    @State private var query = ""
    @State private var selected = 0
    private var index = RecentChatIndex.shared
    @FocusState private var searchFocused: Bool

    private typealias RecentChat = RecentChatIndex.Item

    private struct Command: Identifiable {
        let id: String
        let symbol: String
        let shortcut: String
        let perform: () -> Void
    }

    private enum Row: Identifiable {
        case chat(RecentChat)
        case command(Command)
        var id: String {
            switch self {
            case .chat(let chat): "chat-" + chat.id.uuidString
            case .command(let command): "cmd-" + command.id
            }
        }
    }

    private var commands: [Command] {
        var items: [Command] = [
            .init(id: "New chat", symbol: "plus", shortcut: "⌘N", perform: actions.newChat),
            .init(id: "Search chats", symbol: "magnifyingglass", shortcut: "⌘F", perform: actions.search),
            .init(id: "Open project…", symbol: "folder", shortcut: "⇧⌘O", perform: actions.openProject),
            .init(id: "Models & connections", symbol: "cpu", shortcut: "⇧⌘M", perform: actions.models),
            .init(id: "Devices", symbol: "laptopcomputer.and.iphone", shortcut: "", perform: actions.devices),
            .init(id: "Settings", symbol: "gearshape", shortcut: "⌘,", perform: actions.settings),
        ]
        for panel in [WorkspacePanel.browser, .changes, .simulator, .context, .activity, .diagnostics, .session]
            where !panel.needsProject || actions.hasProject {
            items.append(.init(id: "Open \(panel.title)", symbol: panel.symbol, shortcut: "",
                               perform: { actions.openPanel(panel) }))
        }
        items.append(.init(id: "Reset layout", symbol: "rectangle.split.2x1", shortcut: "", perform: actions.resetLayout))
        if actions.isRunning { items.append(.init(id: "Stop work", symbol: "stop", shortcut: "Esc", perform: actions.stop)) }
        return items.filter { query.isEmpty || $0.id.localizedCaseInsensitiveContains(query) }
    }

    private var chats: [RecentChat] {
        let matches = index.items.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }
        return Array(matches.prefix(query.isEmpty ? 5 : 8))
    }

    private var rows: [Row] { chats.map(Row.chat) + commands.map(Row.command) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15))
                    .foregroundStyle(Hy.text3)
                TextField("", text: $query, prompt: Text("Search chats and commands").foregroundStyle(Hy.text3))
                    .accessibilityLabel("Search chats and commands")
                    .textFieldStyle(.plain)
                    .font(.system(size: 16))
                    .foregroundStyle(Hy.text)
                    .focused($searchFocused)
                    .onSubmit { runSelected() }
                    .accessibilityIdentifier("command-palette-search")
            }
            .padding(.horizontal, 16)
            .frame(height: 40)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Hy.oled ? Color.clear : Hy.sel))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Hy.oled ? Hy.line2 : .clear, lineWidth: 0.5))
            .padding(.bottom, 4)

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        if !chats.isEmpty {
                            Text(query.isEmpty ? "Recent chats" : "Chats").hyLabel().padding(.horizontal, 12).padding(.vertical, 4)
                            ForEach(Array(chats.enumerated()), id: \.element.id) { index, chat in
                                row(index: index, symbol: "bubble.left", title: chat.title,
                                    meta: SessionTitle.compactAge(chat.updatedAt), shortcut: index < 5 && query.isEmpty ? "⌘\(index + 1)" : "") {
                                    open(chat)
                                }
                            }
                        }
                        if !commands.isEmpty {
                            Text("Commands").hyLabel().padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 4)
                            ForEach(Array(commands.enumerated()), id: \.element.id) { offset, command in
                                row(index: chats.count + offset, symbol: command.symbol, title: command.id,
                                    meta: "", shortcut: command.shortcut) { run(command) }
                            }
                        }
                        if rows.isEmpty {
                            Text("Nothing matches “\(query)”.")
                                .font(.system(size: 13))
                                .foregroundStyle(Hy.text3)
                                .frame(maxWidth: .infinity, minHeight: 80)
                        }
                    }
                }
                .scrollIndicators(.never)
                .frame(maxHeight: 420)
                .onChange(of: selected) { _, index in
                    if rows.indices.contains(index) { proxy.scrollTo(rows[index].id) }
                }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Hy.raise))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Hy.line2, lineWidth: 0.5))
        .shadow(color: Color.black.opacity(Hy.oled ? 0 : 0.4), radius: 32, y: 16)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { searchFocused = true }
        .onChange(of: query) { _, _ in selected = 0 }
        .onKeyPress(.downArrow) { selected = min(max(0, rows.count - 1), selected + 1); return .handled }
        .onKeyPress(.upArrow) { selected = max(0, selected - 1); return .handled }
        .onKeyPress(.escape) { onClose(); return .handled }
        .onKeyPress(keys: ["1", "2", "3", "4", "5"], phases: .down) { press in
            guard press.modifiers == .command, query.isEmpty,
                  let digit = Int(press.characters), chats.indices.contains(digit - 1) else { return .ignored }
            open(chats[digit - 1])
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Switch chat")
        .accessibilityAddTraits(.isModal)
    }

    private func row(index: Int, symbol: String, title: String, meta: String, shortcut: String,
                     action: @escaping () -> Void) -> some View {
        let isSelected = index == selected
        return Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 13))
                    .foregroundStyle(Hy.text2)
                    .frame(width: 16)
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Hy.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !meta.isEmpty { Text(meta).font(.system(size: 11)).foregroundStyle(Hy.text3) }
                if !shortcut.isEmpty { HyKbd(text: shortcut) }
            }
            .padding(.horizontal, 12)
            .frame(height: 40)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? (Hy.oled ? Color.clear : Hy.accentWash) : .clear))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(isSelected && Hy.oled ? Hy.accent.opacity(0.7) : .clear, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { if $0 { selected = index } }
        .id(rows.indices.contains(index) ? rows[index].id : "\(index)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func runSelected() {
        guard rows.indices.contains(selected) else { return }
        switch rows[selected] {
        case .chat(let chat): open(chat)
        case .command(let command): run(command)
        }
    }

    private func open(_ chat: RecentChat) {
        onClose()
        NotificationCenter.default.post(name: .openSessionRecord, object: chat.id)
    }

    private func run(_ command: Command) { onClose(); command.perform() }
}

private struct WorkspaceWindowIDKey: EnvironmentKey {
    static let defaultValue: String? = nil
}
extension EnvironmentValues {
    var workspaceWindowID: String? {
        get { self[WorkspaceWindowIDKey.self] }
        set { self[WorkspaceWindowIDKey.self] = newValue }
    }
}
extension NotificationCenter {
    func postWorkspace(name: Notification.Name, object: Any?, windowID: String?) {
        post(name: name, object: object, userInfo: windowID.map { ["workspaceWindowID": $0] })
    }
}


/// The chats the deck has already decrypted, shared with the ⌘K switcher so
/// it never decrypts the history a second time.
@Observable @MainActor
final class RecentChatIndex {
    static let shared = RecentChatIndex()
    struct Item: Identifiable, Equatable {
        let id: UUID
        let title: String
        let updatedAt: Date
    }
    var items: [Item] = []

    func update(from records: [SessionRecord]) {
        items = records
            .sorted { $0.updatedAt > $1.updatedAt }
            .prefix(60)
            .map { Item(id: $0.id, title: SessionTitle.display(for: $0), updatedAt: $0.updatedAt) }
    }
}
