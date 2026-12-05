import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct RemoteRootView: View {
    let store: RemoteStore
    @ViewBuilder var body: some View {
#if DEBUG
        if ProcessInfo.processInfo.environment["VAMP_REMOTE_TEST_SCREEN"] == "disconnected-control" {
            RemoteControlView(store: store)
        } else if ProcessInfo.processInfo.environment["VAMP_REMOTE_TEST_SCREEN"] == "composer" {
            RemoteComposerFixture()
        } else if ProcessInfo.processInfo.environment["VAMP_REMOTE_TEST_SCREEN"] == "model-picker" {
            RemoteModelPickerFixture()
        } else if ProcessInfo.processInfo.environment["VAMP_REMOTE_TEST_SCREEN"] == "instrument" {
            RemoteInstrumentFixture()
        } else if ProcessInfo.processInfo.environment["VAMP_REMOTE_TEST_SCREEN"] == "new-session" {
            StartSessionSheet(store: store, initialBotID: "",
                showAdvanced: ProcessInfo.processInfo.environment["VAMP_REMOTE_FIXTURE"] == "advanced") { _ in }
        } else if ProcessInfo.processInfo.environment["VAMP_REMOTE_TEST_SCREEN"] == "bots" {
            RemoteBotsView(store: store) { _ in }
        } else if store.hasSavedConnection { SessionNavigationView(store: store) }
        else { PairingView(store: store) }
#else
        if store.hasSavedConnection { SessionNavigationView(store: store) }
        else { PairingView(store: store) }
#endif
    }
}

private struct KeyboardDismissToolbarModifier: ViewModifier {
    @State private var keyboardVisible = false
    func body(content: Content) -> some View {
        content.toolbar {
            if keyboardVisible {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                                        to: nil, from: nil, for: nil)
                    } label: {
                        Image(systemName: "keyboard.chevron.compact.down")
                            .font(.subheadline.weight(.semibold))
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(RemoteKeyButtonStyle())
                    .accessibilityLabel("Hide keyboard")
                    .accessibilityIdentifier("remote.hideKeyboard")
                }.vampUtilityAction()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardVisible = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardVisible = false }
    }
}

extension View {
    func keyboardDismissToolbar() -> some View {
        modifier(KeyboardDismissToolbarModifier())
    }

    /// Grows the hit rect to the 44pt HIG minimum without shifting layout.
    func hitTarget(_ inset: CGFloat = 5) -> some View {
        padding(inset).contentShape(Rectangle()).padding(-inset)
    }

    /// Field Unit module: flat face, printed rim, one-point lip underneath.
    func remoteFaceplate(radius: CGFloat = RemoteInstrument.panelRadius) -> some View {
        background {
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            shape
                .fill(RemoteInstrument.keyBottomShadow)
                .offset(y: 1)
                .overlay {
                    shape.fill(RemoteInstrument.panel)
                        .overlay { shape.strokeBorder(RemoteInstrument.keySeam, lineWidth: 1) }
                }
        }
    }

    /// Sunk input well. Focus lights the rim in the signal orange.
    func remoteRecess(focused: Bool = false, radius: CGFloat = 10) -> some View {
        background {
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            shape
                .fill(RemoteInstrument.recess)
                .overlay(alignment: .top) {
                    LinearGradient(colors: [Color.black.opacity(0.10), .clear],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: 4)
                        .clipShape(shape)
                        .allowsHitTesting(false)
                }
                .overlay {
                    if focused {
                        shape.strokeBorder(RemoteInstrument.signal, lineWidth: 1.5)
                    }
                }
        }
    }

    func remoteNavigationChrome() -> some View {
        foregroundStyle(RemoteInstrument.ink)
            .toolbarBackground(.ultraThinMaterial, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
    }
}

enum RemoteGlassRole: Equatable {
    case card, panel, control
}

struct RemoteGlassBackdrop: ViewModifier {
    let radius: CGFloat
    var role: RemoteGlassRole = .card

    func body(content: Content) -> some View {
        content.background {
            let corner = min(radius, RemoteInstrument.panelRadius)
            let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
            shape
                .fill(role == .control
                      ? LinearGradient(colors: [RemoteInstrument.recess, RemoteInstrument.recess],
                                       startPoint: .top, endPoint: .bottom)
                      : RemoteInstrument.pearl)
                .overlay {
                    shape.strokeBorder(RemoteInstrument.chassisEdge.opacity(0.68), lineWidth: 0.75)
                }
                .overlay(alignment: .top) {
                    Capsule()
                        .fill(RemoteInstrument.housingRim.opacity(role == .control ? 0.25 : 0.55))
                        .frame(height: 0.75)
                        .padding(.horizontal, max(10, corner))
                        .padding(.top, 0.5)
                        .allowsHitTesting(false)
                }
                .shadow(color: RemoteInstrument.ambientShadow.opacity(role == .control ? 0.45 : 0.85),
                        radius: role == .control ? 6 : 14, x: 0, y: role == .control ? 2 : 6)
        }
    }
}

// MARK: - Nothing × Teenage Engineering Design Tokens

/// Shared architectural materials: Obsidian Matte Black (Dark) & Anodized Alabaster (Light),
/// anchored by a single living Signal Crimson LED accent.
enum RemoteInstrument {
    static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            let value = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((value >> 16) & 255) / 255,
                           green: CGFloat((value >> 8) & 255) / 255,
                           blue: CGFloat(value & 255) / 255, alpha: 1)
        })
    }

    static func adaptiveAlpha(_ light: UInt32, _ lightAlpha: CGFloat, _ dark: UInt32, _ darkAlpha: CGFloat) -> Color {
        Color(uiColor: UIColor { traits in
            let isDark = traits.userInterfaceStyle == .dark
            let value = isDark ? dark : light
            let alpha = isDark ? darkAlpha : lightAlpha
            return UIColor(red: CGFloat((value >> 16) & 255) / 255,
                           green: CGFloat((value >> 8) & 255) / 255,
                           blue: CGFloat(value & 255) / 255, alpha: alpha)
        })
    }

    // Field Unit palette. Light is the warm-grey chassis from the design board;
    // dark is the same instrument in a black edition. Flat surfaces, no gradients.
    // Surfaces
    static let canvas = adaptive(0xE8E7E3, 0x111111)
    static let reading = adaptive(0xE8E7E3, 0x111111)
    static let panel = adaptive(0xF6F5F2, 0x1C1C1C)
    static let elevated = adaptive(0xF6F5F2, 0x222222)
    static let header = adaptive(0xE8E7E3, 0x111111)
    static let navigation = adaptive(0xE0DFDA, 0x181818)
    static let recess = adaptive(0xE0DFDA, 0x0A0A0A)
    static let darkInsert = adaptive(0x1A1A1A, 0x2E2E2E)

    // Ink
    static let ink = adaptive(0x151515, 0xEDEDED)
    static let secondaryInk = adaptive(0x5C5B57, 0x9A9893)
    static let tertiaryInk = adaptive(0x8F8D87, 0x6A6863)

    // Kept for older call sites; flat in Field Unit.
    static let pearlTop = adaptive(0xF6F5F2, 0x1C1C1C)
    static let pearlMid = adaptive(0xF6F5F2, 0x1C1C1C)
    static let pearlLow = adaptive(0xF2F1EE, 0x1A1A1A)

    // Hairlines, rims & depth
    static let seam = adaptive(0xCFCDC7, 0x2C2C2C)
    static let chassisEdge = adaptive(0xC9C7C1, 0x333333)
    static let housing = adaptive(0xEFEEEA, 0x171717)
    static let housingRim = adaptive(0xFFFFFF, 0x3A3A3A)
    static let housingFoot = adaptive(0xBDBBB5, 0x000000)
    static let ambientShadow = adaptiveAlpha(0x000000, 0.06, 0x000000, 0.40)

    // Hardware keys
    static let keyFace = adaptive(0xF6F5F2, 0x222222)
    static let keyFacePressed = adaptive(0xE4E3DE, 0x1A1A1A)
    static let keyTopHighlight = adaptive(0xFFFFFF, 0x3A3A3A)
    static let keyBottomShadow = adaptive(0xBDBBB5, 0x000000)
    static let keySeam = adaptive(0xCFCDC7, 0x333333)
    static let keyInsetShadow = adaptive(0x9C9A92, 0x000000)

    // Signal accents: crimson stays the logo LED; orange is the one action key.
    static let beacon = adaptive(0xD71921, 0xFF3B30)
    static let beaconFill = adaptive(0xD71921, 0xD71921)
    static let signalMint = Color(red: 0.25, green: 0.87, blue: 0.56)
    static let orange = adaptive(0xC96200, 0xF59E0B)
    static let green = adaptive(0x1E8E3E, 0x2DB84C)
    static let danger = adaptive(0xC81E1E, 0xF87171)

    // Field Unit
    static let signal = adaptive(0xFF5A1F, 0xFF5A1F)
    static let signalLip = adaptive(0xC2410C, 0x7C2D12)
    static let signalInk = adaptive(0x151515, 0x151515)
    static let led = adaptive(0x2DB84C, 0x2DB84C)
    static let ledOff = adaptive(0xB5B3AD, 0x3A3A3A)
    /// Inverted plate: black on the grey body, bone on the black edition.
    static let plate = adaptive(0x1A1A1A, 0xE9E8E4)
    static let plateInk = adaptive(0xF6F5F2, 0x151515)
    static let plateDim = adaptive(0xA3A29D, 0x6F6D68)
    static let plateLip = adaptive(0x000000, 0xA3A29D)
    static let display = adaptive(0x121212, 0x050505)
    static let displayInk = adaptive(0xEDEDED, 0xEDEDED)
    static let displayDim = adaptive(0x8C8C8C, 0x8C8C8C)
    static let displayOff = adaptive(0x262626, 0x222222)
    static let chassis = adaptive(0xEFEEEA, 0x181818)
    static let screw = adaptive(0xB5B3AD, 0x3A3A3A)
    static let track = adaptive(0xD6D5D0, 0x0A0A0A)
    static let module = adaptive(0xDEDDD8, 0x1A1A1A)

    static let console = LinearGradient(colors: [display, display], startPoint: .top, endPoint: .bottom)
    static let pearl = LinearGradient(colors: [pearlTop, pearlMid, pearlLow], startPoint: .top, endPoint: .bottom)
    static let edge = LinearGradient(colors: [housingRim.opacity(0.7), seam], startPoint: .top, endPoint: .bottom)

    // Geometry & Physics
    static let panelRadius: CGFloat = 12
    static let controlRadius: CGFloat = 10
    static let hairline: CGFloat = 0.75
    static let controlHeight: CGFloat = 44
    static let contentWidth: CGFloat = 740
    static let composerWidth: CGFloat = 800
    static let motion = Animation.spring(response: 0.28, dampingFraction: 0.86)
    static let snappy = Animation.spring(response: 0.20, dampingFraction: 0.84)
    static let fluid = Animation.spring(response: 0.36, dampingFraction: 0.88)

    enum Space {
        static let small: CGFloat = 8
        static let inset: CGFloat = 12
        static let page: CGFloat = 16
        static let section: CGFloat = 20
    }
    enum TypeStyle {
        static let section = Font.caption2.monospaced().weight(.semibold)
        static let title = Font.title2.weight(.bold)
        static let metadata = Font.caption.monospaced()
        static let utility = Font.subheadline
    }
}

// MARK: - Ambient Depth & Dot-Matrix Primitives

/// Whisper-quiet architectural micro-dot matrix grid (Nothing / TE speaker perforation motif).
struct VampDotMatrixPattern: View {
    var spacing: CGFloat = 14
    var dotSize: CGFloat = 1.25
    var opacity: Double = 0.055
    var tint: Color = RemoteInstrument.ink

    var body: some View {
        Canvas(opaque: false, colorMode: .linear, rendersAsynchronously: true) { context, size in
            guard spacing > 2 else { return }
            let cols = Int(ceil(size.width / spacing))
            let rows = Int(ceil(size.height / spacing))
            let color = tint.opacity(opacity)
            for row in 0...rows {
                let y = CGFloat(row) * spacing + spacing * 0.5
                for col in 0...cols {
                    let x = CGFloat(col) * spacing + spacing * 0.5
                    let rect = CGRect(x: x - dotSize * 0.5, y: y - dotSize * 0.5, width: dotSize, height: dotSize)
                    context.fill(Path(ellipseIn: rect), with: .color(color))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Subtle, calm atmospheric backdrop with deep studio luminance and micro-depth.
struct RemoteBackdrop: View {
    var accentGlow: Color? = nil
    @Environment(\.remoteAppearance) private var appearance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var drift = false

    private var animates: Bool { !reduceMotion && scenePhase == .active }

    var body: some View {
        ZStack {
            RemoteInstrument.canvas
            // Whisper-soft top studio light catch — creates quiet physical depth without AI-slop gradients.
            RadialGradient(
                colors: [
                    (accentGlow ?? BeetTheme.accentBright)
                        .opacity(appearance == .dark ? 0.055 : 0.032),
                    Color.clear
                ],
                center: UnitPoint(x: drift ? 0.56 : 0.44, y: -0.06),
                startRadius: 20,
                endRadius: 340
            )
            .animation(animates ? .easeInOut(duration: 9.0).repeatForever(autoreverses: true) : nil, value: drift)
        }
        .ignoresSafeArea()
        .onAppear { if animates { drift = true } }
        .onChange(of: animates) { _, active in drift = active }
        .accessibilityHidden(true)
    }
}

/// A precision 3x3 Nothing-style glyph thinking matrix for live agent reasoning/streaming.
struct VampGlyphMatrixLoader: View {
    var color: Color = BeetTheme.accentBright
    var dotSize: CGFloat = 3.4
    var spacing: CGFloat = 3.2
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    private var animates: Bool { !reduceMotion && scenePhase == .active }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: !animates)) { timeline in
            let t = animates ? timeline.date.timeIntervalSinceReferenceDate : 0
            VStack(spacing: spacing) {
                ForEach(0..<3, id: \.self) { row in
                    HStack(spacing: spacing) {
                        ForEach(0..<3, id: \.self) { col in
                            let dist = Double(row + col)
                            let wave = animates ? (sin(t * 4.2 - dist * 0.75) + 1) * 0.5 : 0.65
                            let isCenter = row == 0 && col == 1
                            Circle()
                                .fill(isCenter ? RemoteInstrument.beacon : color)
                                .frame(width: dotSize, height: dotSize)
                                .opacity(isCenter ? (0.55 + 0.45 * wave) : (0.18 + 0.76 * wave))
                                .scaleEffect(animates ? 0.78 + 0.30 * wave : 1.0)
                        }
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// The dotted beacon from the installed Vamp app icon — exact logo silhouette,
/// now with a calm living glyph breath and apex crimson halo when active.
struct RemoteBeaconMark: View {
    var ink: Color = RemoteInstrument.ink
    var size: CGFloat = 28
    var isActive = false
    var ambientHalo = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    private static let rows: [(Int, [Int])] = [
        (1, [4, 5, 6]), (2, Array(3...7)), (3, Array(2...8)),
        (4, Array(1...9)), (5, [2, 5, 8]), (6, [2, 5, 8]),
        (7, [2, 5, 8]), (8, Array(1...9)), (9, Array(0...10))
    ]

    private var animates: Bool { (isActive || ambientHalo) && !reduceMotion && scenePhase == .active }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: !animates)) { timeline in
            let t = animates ? timeline.date.timeIntervalSinceReferenceDate : 0
            let haloWave = animates ? (sin(t * (isActive ? 3.2 : 1.6)) + 1) * 0.5 : 0
            Canvas { context, bounds in
                let step = bounds.width / 11
                let diameter = step * 0.64
                for (row, columns) in Self.rows {
                    let rowOpacity: Double
                    if isActive && animates {
                        let sweep = (sin(t * 3.8 + Double(row) * 0.45) + 1) * 0.5
                        rowOpacity = 0.62 + 0.38 * sweep
                    } else {
                        rowOpacity = 1.0
                    }
                    for column in columns {
                        let center = CGPoint(x: (CGFloat(column) + 0.5) * step, y: (CGFloat(row) + 0.6) * step)
                        context.fill(
                            Path(ellipseIn: CGRect(x: center.x - diameter / 2, y: center.y - diameter / 2,
                                                   width: diameter, height: diameter)),
                            with: .color(ink.opacity(rowOpacity)))
                    }
                }
            }
            .overlay(alignment: .top) {
                let dotSize = max(2.2, size * 0.088)
                ZStack {
                    if isActive || ambientHalo {
                        Circle()
                            .fill(RemoteInstrument.beacon.opacity(animates ? (0.14 + 0.22 * haloWave) : 0.20))
                            .frame(width: dotSize * (animates ? (1.55 + 0.65 * haloWave) : 1.75),
                                   height: dotSize * (animates ? (1.55 + 0.65 * haloWave) : 1.75))
                    }
                    Circle()
                        .fill(RemoteInstrument.beacon)
                        .frame(width: dotSize, height: dotSize)
                }
                .offset(y: -dotSize * 0.42)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct RemoteWordmark: View {
    var isLive = false
    var body: some View {
        HStack(spacing: 8) {
            RemoteBeaconMark(size: 22, isActive: isLive, ambientHalo: true)
            Text("VAMP")
                .font(.system(.headline, design: .rounded).weight(.heavy))
                .tracking(1.1)
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Vamp Companion")
    }
}

/// Shared warning/status notice strip with crisp architectural indicator rail.
struct RemoteNoticeLabel: View {
    let title: String
    let detail: String
    var actionTitle: String? = nil
    var symbol = "exclamationmark.circle.fill"
    var isWorking = false
    var isEmbedded = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: RemoteInstrument.Space.small))
            : AnyLayout(HStackLayout(alignment: .center, spacing: RemoteInstrument.Space.inset))
        layout {
            HStack(alignment: .top, spacing: RemoteInstrument.Space.inset) {
                Group {
                    if isWorking { ProgressView().tint(RemoteInstrument.orange) }
                    else { Image(systemName: symbol).foregroundStyle(RemoteInstrument.orange) }
                }
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.subheadline.weight(.semibold))
                        .foregroundStyle(RemoteInstrument.ink)
                    Text(detail).font(.caption).foregroundStyle(RemoteInstrument.secondaryInk)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let actionTitle {
                Text(actionTitle)
                    .font(.caption.monospaced().weight(.semibold))
                    .foregroundStyle(BeetTheme.accentBright)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 36)
                    .background(BeetTheme.accentBright.opacity(0.12), in: Capsule())
                    .frame(minHeight: 44)
                    .padding(.leading, dynamicTypeSize.isAccessibilitySize ? 34 : 0)
            }
        }
        .padding(.horizontal, isEmbedded ? 2 : 14)
        .padding(.vertical, verticalSizeClass == .compact ? 4 : (isEmbedded ? 4 : 12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isEmbedded ? Color.clear : RemoteInstrument.panel,
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            if !isEmbedded {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(RemoteInstrument.orange.opacity(0.32), lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
    }
}

/// Architectural settings & configuration module with crisp index tag.
struct RemoteConsoleSection<Content: View>: View {
    let index: String
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text(index)
                    .font(.caption2.monospaced().weight(.semibold))
                    .foregroundStyle(BeetTheme.accentBright)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(BeetTheme.accentBright.opacity(0.12), in: Capsule())
                    .accessibilityHidden(true)
                Text(title)
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(RemoteInstrument.ink)
                    .accessibilityAddTraits(.isHeader)
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(RemoteInstrument.Space.page)
        .remoteFaceplate()
    }
}

struct RemoteConfigurationRow<Value: View>: View {
    let title: String
    @ViewBuilder var value: Value
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 16))
        layout {
            Text(title).font(.subheadline.weight(.medium))
                .foregroundStyle(RemoteInstrument.secondaryInk)
            if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 8) }
            value.font(.subheadline.weight(.semibold)).foregroundStyle(RemoteInstrument.ink)
                .multilineTextAlignment(dynamicTypeSize.isAccessibilitySize ? .leading : .trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
        .contentShape(Rectangle())
        .overlay(alignment: .bottom) { VampHairline().opacity(0.65) }
    }
}

/// Page sections use typography and seams; only working modules get a faceplate.
struct RemoteFormSection<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VampMicroLabel(title: title)
            VStack(alignment: .leading, spacing: RemoteInstrument.Space.inset) { content }
                .font(RemoteInstrument.TypeStyle.utility)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct AppearanceMenuButton: View {
    @AppStorage("remoteAppearanceSetting") private var setting = RemoteAppearanceSetting.dark
    @Environment(\.remoteAppearance) private var current
    var body: some View {
        Menu {
            Picker("Appearance", selection: $setting) {
                ForEach(RemoteAppearanceSetting.allCases) { option in
                    Label(option.label, systemImage: option.symbol).tag(option)
                }
            }
        } label: {
            Image(systemName: current.symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(RemoteInstrument.ink)
                .frame(width: 36, height: 36)
                .contentShape(Circle())
        }
        .accessibilityLabel("Appearance, \(current.label)")
    }
}

/// Clean architectural scroll form with grouped matte panels.
struct RemoteInstrumentForm<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                ForEach(sections: content) { section in
                    VStack(alignment: .leading, spacing: 10) {
                        if !section.header.isEmpty {
                            ForEach(section.header) { header in
                                header
                                    .font(RemoteInstrument.TypeStyle.section)
                                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                                    .foregroundStyle(RemoteInstrument.secondaryInk)
                                    .textCase(.uppercase)
                                    .tracking(1.1)
                                    .padding(.horizontal, 4)
                            }
                        }
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(section.content) { row in
                                row.frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                if row.id != section.content.last?.id {
                                    VampHairline().padding(.horizontal, 14).opacity(0.65)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                        .remoteFaceplate(radius: 16)
                        if !section.footer.isEmpty {
                            ForEach(section.footer) { footer in
                                footer.font(.footnote)
                                    .foregroundStyle(RemoteInstrument.secondaryInk)
                                    .padding(.horizontal, 4)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(16)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .font(.subheadline)
        .foregroundStyle(RemoteInstrument.ink)
        .pickerStyle(.menu)
        .background(RemoteInstrument.canvas)
    }
}

/// Shared precision sliding segmented control.
struct RemoteInstrumentSegments<Selection: Hashable>: View {
    @Binding var selection: Selection
    let options: [(title: String, value: Selection)]
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        InstrumentKeyBank(
            selection: $selection,
            titles: options.map(\.title),
            values: options.map(\.value),
            isMono: false,
            vertical: dynamicTypeSize.isAccessibilitySize)
    }
}

/// Living precision hardware LED with calm breathing halo when active.
/// Automatically pauses when backgrounded and respects Reduce Motion.
struct RemoteSignal: View {
    let color: Color
    var isActive = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var pulsing = false

    private var animates: Bool { isActive && !reduceMotion && scenePhase == .active }

    var body: some View {
        ZStack {
            if isActive {
                Circle()
                    .fill(color.opacity(animates ? (pulsing ? 0.14 : 0.34) : 0.25))
                    .frame(width: animates ? (pulsing ? 13 : 9) : 11,
                           height: animates ? (pulsing ? 13 : 9) : 11)
                    .animation(animates ? .easeInOut(duration: 1.35).repeatForever(autoreverses: true) : nil,
                               value: pulsing)
            }
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
        }
        .frame(width: 12, height: 12)
        .onAppear { pulsing = animates }
        .onChange(of: animates) { _, active in pulsing = active }
        .accessibilityHidden(true)
    }
}

/// A color signal always accompanied by readable monospaced telemetry text.
struct RemoteMobileStatus: View {
    let title: String
    let color: Color
    var isActive = false
    var body: some View {
        HStack(spacing: 6) {
            RemoteSignal(color: color, isActive: isActive)
            Text(title)
                .font(.caption2.monospaced().weight(.semibold))
                .tracking(0.5)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Razor-crisp architectural hairline divider.
struct VampHairline: View {
    var vertical = false
    var body: some View {
        Rectangle().fill(RemoteInstrument.seam.opacity(0.6))
            .frame(width: vertical ? RemoteInstrument.hairline : nil,
                   height: vertical ? nil : RemoteInstrument.hairline)
            .accessibilityHidden(true)
    }
}

// MARK: - Precision Tactile Control System (Nothing × TE)

enum InstrumentGeometry {
    static let separator: CGFloat = 1
    static let border: CGFloat = 0.75
    static let pressedOffset: CGFloat = 1
    static let insetShadowHeight: CGFloat = 7
}

enum InstrumentSize {
    case compact, regular, large

    var height: CGFloat {
        switch self {
        case .compact: return 40
        case .regular: return 46
        case .large: return 76
        }
    }
    var housingRadius: CGFloat {
        switch self {
        case .compact: return 12
        case .regular: return 14
        case .large: return 16
        }
    }
    var keyRadius: CGFloat {
        switch self {
        case .compact: return 9
        case .regular: return 10
        case .large: return 12
        }
    }
    var chamberInset: CGFloat {
        switch self {
        case .compact: return 3
        case .regular, .large: return 4
        }
    }
    var fontSize: CGFloat {
        switch self {
        case .compact: return 13
        case .regular: return 13
        case .large: return 15
        }
    }
    var tracking: CGFloat {
        switch self {
        case .compact: return 0.6
        case .regular: return 0.9
        case .large: return 0.7
        }
    }
    var indicatorWidth: CGFloat {
        switch self {
        case .compact: return 10
        case .regular: return 12
        case .large: return 16
        }
    }
    var indicatorInset: CGFloat {
        switch self {
        case .compact: return 4
        case .regular: return 5
        case .large: return 6
        }
    }
    var fixedSegmentWidth: CGFloat? {
        switch self {
        case .compact: return 74
        case .regular, .large: return nil
        }
    }
    var minTotalWidth: CGFloat? {
        switch self {
        case .compact: return 154
        case .regular, .large: return nil
        }
    }
}

private struct InstrumentPressedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var instrumentPressed: Bool {
        get { self[InstrumentPressedKey.self] }
        set { self[InstrumentPressedKey.self] = newValue }
    }
}

/// Field Unit key: flat cap, printed rim, a one-point lip that the cap sinks into when pressed.
struct RemoteKeySurface: ViewModifier {
    var isPressed = false
    var isSelected = false
    var prominent = false
    var radius: CGFloat = 10
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    private var down: Bool { isPressed && isEnabled }
    private var face: Color {
        if prominent { return isEnabled ? RemoteInstrument.signal : RemoteInstrument.keyFacePressed }
        if isSelected { return RemoteInstrument.plate }
        return down ? RemoteInstrument.keyFacePressed : RemoteInstrument.keyFace
    }
    private var lip: Color {
        if prominent { return RemoteInstrument.signalLip }
        if isSelected { return RemoteInstrument.plateLip }
        return RemoteInstrument.keyBottomShadow
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .offset(y: down && !reduceMotion ? 1 : 0)
            .background {
                shape.fill(lip)
                    .offset(y: 1)
                    .overlay {
                        shape.fill(face)
                            .overlay {
                                if !prominent && !isSelected {
                                    shape.strokeBorder(RemoteInstrument.keySeam,
                                                       lineWidth: contrast == .increased ? 1.5 : 1)
                                }
                            }
                            .offset(y: down && !reduceMotion ? 1 : 0)
                    }
            }
            .opacity(isEnabled ? 1 : 0.4)
            .animation(reduceMotion ? nil : RemoteInstrument.snappy, value: isPressed)
            .animation(reduceMotion ? nil : RemoteInstrument.motion, value: isSelected)
    }
}

struct RemoteKeyButtonStyle: ButtonStyle {
    var prominent = false
    var isSelected = false
    var radius: CGFloat = 12
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(configuration.role == .destructive ? RemoteInstrument.danger :
                                (prominent ? RemoteInstrument.signalInk
                                 : (isSelected ? RemoteInstrument.plateInk : RemoteInstrument.ink)))
            .modifier(RemoteKeySurface(isPressed: configuration.isPressed, isSelected: isSelected,
                                       prominent: prominent, radius: radius))
    }
}

private struct InstrumentKeyShell<Content: View>: View {
    let isOn: Bool
    let size: InstrumentSize
    let reduceMotion: Bool
    @Environment(\.instrumentPressed) private var pressed
    @ViewBuilder let content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .modifier(RemoteKeySurface(isPressed: pressed, isSelected: isOn, radius: size.keyRadius))
    }
}

/// Signature precision status capsule dot/bar under a selected control.
struct InstrumentIndicator: View {
    var color: Color
    var visible: Bool = true
    var width: CGFloat = 12
    var height: CGFloat = 2.5
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    var body: some View {
        Capsule()
            .fill(color)
            .frame(width: visible && shown ? width : 4, height: height)
            .opacity(visible && shown ? 1 : 0)
            .onAppear { shown = visible }
            .onChange(of: visible) { _, v in shown = v }
            .animation(reduceMotion ? nil : RemoteInstrument.snappy, value: shown)
            .accessibilityHidden(true)
    }
}

struct InstrumentKeyPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.environment(\.instrumentPressed, configuration.isPressed)
    }
}

struct InstrumentKey: View {
    let isOn: Bool
    let title: String
    var labelColor: Color = RemoteInstrument.ink
    var indicatorColor: Color
    var showsIndicator: Bool = true
    var isMono: Bool = false
    var size: InstrumentSize = .regular
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let font: Font = isMono
            ? .system(size: size.fontSize, weight: .semibold, design: .monospaced)
            : .system(size: size.fontSize, weight: .semibold)
        return InstrumentKeyShell(isOn: isOn, size: size, reduceMotion: reduceMotion) {
            VStack(spacing: 0) {
                Text(title)
                    .font(font)
                    .tracking(isMono ? size.tracking : 0.1)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                    .foregroundStyle(isOn ? RemoteInstrument.plateInk : labelColor.opacity(0.76))
                InstrumentIndicator(color: indicatorColor, visible: isOn && showsIndicator,
                                    width: size.indicatorWidth, height: 2.5)
                    .padding(.bottom, size.indicatorInset)
            }
        }
    }
}

/// Fluid matched-geometry sliding instrument selector (Nothing × TE precision pill bank).
struct InstrumentKeyBank<Selection: Hashable>: View {
    typealias Size = InstrumentSize

    @Binding var selection: Selection
    let titles: [String]
    let values: [Selection]
    var accent: Color = RemoteInstrument.beacon
    var showsIndicator = true
    var isMono = false
    var size: InstrumentSize = .regular
    var vertical = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var thumbNamespace

    var body: some View {
        let layout = vertical
            ? AnyLayout(VStackLayout(spacing: 3))
            : AnyLayout(HStackLayout(spacing: 3))
        let font: Font = isMono
            ? .system(size: size.fontSize, weight: .semibold, design: .monospaced)
            : .system(size: size.fontSize, weight: .semibold)

        layout {
            ForEach(Array(values.enumerated()), id: \.element) { index, value in
                let isOn = value == selection
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    withAnimation(reduceMotion ? nil : RemoteInstrument.motion) {
                        selection = value
                    }
                } label: {
                    ZStack {
                        if isOn {
                            RoundedRectangle(cornerRadius: size.keyRadius, style: .continuous)
                                .fill(RemoteInstrument.darkInsert)
                                .overlay {
                                    RoundedRectangle(cornerRadius: size.keyRadius, style: .continuous)
                                        .strokeBorder(RemoteInstrument.housingRim.opacity(0.45), lineWidth: 0.75)
                                }
                                .shadow(color: RemoteInstrument.ambientShadow.opacity(0.75), radius: 5, x: 0, y: 2)
                                .matchedGeometryEffect(id: "vamp.segment.thumb", in: thumbNamespace)
                        }
                        HStack(spacing: 5) {
                            if isOn && showsIndicator {
                                Circle()
                                    .fill(accent)
                                    .frame(width: 5, height: 5)
                                    .transition(.scale.combined(with: .opacity))
                            }
                            Text(titles[index])
                                .font(font)
                                .tracking(isMono ? size.tracking : 0.1)
                                .lineLimit(1)
                                .minimumScaleFactor(0.82)
                        }
                        .foregroundStyle(isOn ? RemoteInstrument.plateInk : RemoteInstrument.secondaryInk)
                        .padding(.horizontal, 8)
                    }
                    .frame(width: size.fixedSegmentWidth)
                    .frame(maxWidth: size.fixedSegmentWidth == nil ? .infinity : nil,
                           maxHeight: .infinity)
                    .frame(height: vertical ? 44 : nil)
                    .contentShape(RoundedRectangle(cornerRadius: size.keyRadius, style: .continuous))
                }
                .buttonStyle(VampScalePressStyle(scale: 0.97))
                .accessibilityLabel(titles[index])
                .accessibilityAddTraits(isOn ? .isSelected : [])
                .layoutPriority(1)
            }
        }
        .frame(maxWidth: size.fixedSegmentWidth == nil ? .infinity : nil)
        .frame(minWidth: size.minTotalWidth)
        .frame(height: vertical ? nil : size.height)
        .padding(size.chamberInset)
        .background(
            RemoteInstrument.housing,
            in: RoundedRectangle(cornerRadius: size.housingRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: size.housingRadius, style: .continuous)
                .strokeBorder(RemoteInstrument.chassisEdge.opacity(0.75), lineWidth: InstrumentGeometry.border)
                .allowsHitTesting(false)
        }
        .animation(reduceMotion ? nil : RemoteInstrument.motion, value: selection)
    }
}

/// Precision circular hardware swatch deck for selecting the signal accent color.
struct InstrumentAccentBank<Selection: Hashable>: View {
    @Binding var selection: Selection
    let palettes: [Selection]
    let labels: [String]
    let colors: [Color]
    var size: InstrumentSize = .regular
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 44), spacing: 8), count: 5), spacing: 8) {
            ForEach(Array(palettes.enumerated()), id: \.element) { index, palette in
                let isOn = palette == selection
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    withAnimation(reduceMotion ? nil : RemoteInstrument.motion) {
                        selection = palette
                    }
                } label: {
                    VStack(spacing: 5) {
                        ZStack {
                            Circle()
                                .strokeBorder(isOn ? colors[index] : RemoteInstrument.seam.opacity(0.55),
                                              lineWidth: isOn ? 2 : 0.75)
                                .frame(width: 34, height: 34)
                            Circle()
                                .fill(colors[index])
                                .frame(width: isOn ? 22 : 24, height: isOn ? 22 : 24)
                                .shadow(color: isOn ? colors[index].opacity(0.45) : .clear, radius: 6, y: 2)
                        }
                        Text(labels[index].replacingOccurrences(of: " accent", with: ""))
                            .font(.system(size: 10, weight: isOn ? .semibold : .medium))
                            .foregroundStyle(isOn ? RemoteInstrument.ink : RemoteInstrument.secondaryInk)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    .frame(maxWidth: .infinity, minHeight: 56)
                    .background(
                        isOn ? RemoteInstrument.recess : Color.clear,
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(isOn ? RemoteInstrument.seam.opacity(0.8) : .clear, lineWidth: 0.75)
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(VampScalePressStyle(scale: 0.94))
                .accessibilityLabel(labels[index])
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(8)
        .background(
            RemoteInstrument.housing,
            in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(RemoteInstrument.chassisEdge.opacity(0.7), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
        .animation(reduceMotion ? nil : RemoteInstrument.motion, value: selection)
    }
}

/// Crisp, instant pointer-down scale button style (Apple Fluid Interface feel).
struct VampScalePressStyle: ButtonStyle {
    var scale: CGFloat = 0.97
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && isEnabled && !reduceMotion ? scale : 1.0)
            .opacity(isEnabled ? (configuration.isPressed ? 0.88 : 1.0) : 0.45)
            .animation(reduceMotion ? nil : RemoteInstrument.snappy, value: configuration.isPressed)
    }
}

struct VampHardwareSeam: View {
    var body: some View {
        Rectangle()
            .fill(RemoteInstrument.seam.opacity(0.6))
            .frame(width: 0.75, height: 34)
            .accessibilityHidden(true)
    }
}

struct VampMicroLabel: View {
    let title: String
    var body: some View {
        Text(title).textCase(.uppercase)
            .font(RemoteInstrument.TypeStyle.section).tracking(1.15)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .foregroundStyle(RemoteInstrument.secondaryInk)
            .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Field Unit parts

/// The app icon in miniature: dotted beacon on its dark tile.
struct RemoteLogoTile: View {
    var size: CGFloat = 40
    var isActive = false

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
            .fill(Color(red: 0.11, green: 0.114, blue: 0.125))
            .overlay {
                RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
            }
            .frame(width: size, height: size)
            .overlay { RemoteBeaconMark(ink: Color(white: 0.95), size: size * 0.66, isActive: isActive, ambientHalo: isActive) }
            .accessibilityHidden(true)
    }
}

/// Silkscreen label: mono caps, printed on the chassis.
struct FieldPrint: View {
    let text: String
    var color: Color = RemoteInstrument.secondaryInk

    var body: some View {
        Text(text.uppercased())
            .font(.system(.caption2, design: .monospaced).weight(.medium))
            .tracking(0.8)
            .foregroundStyle(color)
            .lineLimit(1)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}

/// Indicator LED. Lit ones glow a little, like the real thing.
struct FieldLED: View {
    var color: Color = RemoteInstrument.led
    var lit = true
    var size: CGFloat = 6

    var body: some View {
        Circle()
            .fill(lit ? color : RemoteInstrument.ledOff)
            .frame(width: size, height: size)
            .shadow(color: lit ? color.opacity(0.7) : .clear, radius: size * 0.6)
            .accessibilityHidden(true)
    }
}

/// Seven segments with a lit block that sweeps while work is in progress.
/// ponytail: indeterminate on purpose, the host does not report step counts.
struct FieldScanner: View {
    var segments = 7
    var height: CGFloat = 10
    var lit: Color = RemoteInstrument.signal
    var off: Color = RemoteInstrument.displayOff
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let animates = !reduceMotion && scenePhase == .active
        TimelineView(.periodic(from: .now, by: 0.16)) { timeline in
            let tick = animates ? Int(timeline.date.timeIntervalSinceReferenceDate / 0.16) : 2
            let span = segments * 2 - 2
            let head = tick % span < segments ? tick % span : span - tick % span
            HStack(spacing: 3) {
                ForEach(0..<segments, id: \.self) { index in
                    let distance = abs(index - head)
                    Rectangle()
                        .fill(distance == 0 ? lit : (distance == 1 ? lit.opacity(0.45) : off))
                        .frame(height: height)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// Square utility key with a single glyph.
struct FieldIconKey: View {
    let symbol: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .regular))
                .frame(width: 44, height: 44)
        }
        .buttonStyle(RemoteKeyButtonStyle(radius: 10))
        .accessibilityLabel(label)
    }
}

/// Four corner screws for a chassis plate.
struct FieldScrews: View {
    var inset: CGFloat = 6

    var body: some View {
        ZStack {
            let corners: [Alignment] = [.topLeading, .topTrailing, .bottomLeading, .bottomTrailing]
            ForEach(0..<4, id: \.self) { index in
                Circle()
                    .fill(RemoteInstrument.screw)
                    .frame(width: 4, height: 4)
                    .padding(inset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: corners[index])
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Keep utility actions compact on systems that group toolbar items in glass.
extension ToolbarContent {
    @ToolbarContentBuilder
    func vampUtilityAction() -> some ToolbarContent {
        if #available(iOS 26.0, *) {
            self.sharedBackgroundVisibility(.hidden)
        } else {
            self
        }
    }
}

#if DEBUG
import SwiftUI

struct RemoteKeyStatePreview: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Tactile controls").font(.title2.weight(.semibold))
            Text("Nothing × TE precision surfaces").font(.subheadline).foregroundStyle(RemoteInstrument.secondaryInk)
            Text("Resting").frame(maxWidth: .infinity, minHeight: 44)
                .modifier(RemoteKeySurface())
            Text("Pressed").frame(maxWidth: .infinity, minHeight: 44)
                .modifier(RemoteKeySurface(isPressed: true))
            Text("Selected  •").foregroundStyle(RemoteInstrument.plateInk).frame(maxWidth: .infinity, minHeight: 44)
                .modifier(RemoteKeySurface(isSelected: true))
            Text("Disabled").frame(maxWidth: .infinity, minHeight: 44)
                .modifier(RemoteKeySurface()).disabled(true)
            HStack { ProgressView(); Text("Sending") }.frame(maxWidth: .infinity, minHeight: 44)
                .modifier(RemoteKeySurface())
        }
        .font(.body)
        .padding(24)
        .background(RemoteInstrument.canvas)
    }
}

struct RemoteInstrumentFixture: View {
    @Environment(\.remoteAppearance) private var appearance
    @State private var mode = "AUTO"
    @State private var theme = "DARK"
    @State private var accentRaw = "beetRed"

    private var appearanceOverride: RemoteAppearance? {
        guard let raw = ProcessInfo.processInfo.environment["VAMP_TEST_APPEARANCE"] else { return nil }
        return RemoteAppearance(rawValue: raw)
    }

    var body: some View {
        ZStack {
            RemoteBackdrop()
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    HStack {
                        RemoteWordmark(isLive: true)
                        Spacer()
                        FieldScanner().frame(width: 90)
                    }
                    VampMicroLabel(title: "AUTO / FULL")
                    InstrumentKeyBank(
                        selection: Binding(get: { mode }, set: { mode = $0 }),
                        titles: ["AUTO", "FULL"],
                        values: ["AUTO", "FULL"],
                        isMono: true,
                        size: .compact)

                    VampMicroLabel(title: "THEME")
                    InstrumentKeyBank(
                        selection: Binding(get: { theme }, set: { theme = $0 }),
                        titles: ["SYSTEM", "LIGHT", "DARK"],
                        values: ["SYSTEM", "LIGHT", "DARK"],
                        isMono: true)

                    VampMicroLabel(title: "ACCENT")
                    InstrumentAccentBank(
                        selection: Binding(get: { accentRaw }, set: { accentRaw = $0 }),
                        palettes: AccentPalette.allCases.map(\.rawValue),
                        labels: AccentPalette.allCases.map(\.label),
                        colors: AccentPalette.allCases.map { palette in
                            let hex = palette.hexes.accentLight
                            return Color(red: Double((hex >> 16) & 0xFF) / 255,
                                         green: Double((hex >> 8) & 0xFF) / 255,
                                         blue: Double(hex & 0xFF) / 255)
                        })

                }
                .padding(.horizontal, 16)
                .padding(.vertical, 24)
            }
        }
        .environment(\.remoteAppearance, appearanceOverride ?? appearance)
        .preferredColorScheme(appearanceOverride?.colorScheme)
        .onAppear {
            let override = ProcessInfo.processInfo.environment["VAMP_INSTRUMENT_ACCENT"]
            if let override, AccentPalette.allCases.contains(where: { $0.rawValue == override }) {
                accentRaw = override
            }
        }
    }
}
#endif
