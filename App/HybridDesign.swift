import AppKit
import SwiftUI

// MARK: - Spotlight × Theater
//
// The hybrid design system. Flat native materials, one accent, every size on
// the 4 pt grid, type on a 1.2 ratio from 13, durations on ×1.618 from 100 ms.
// Breakpoints come from the parts, not from devices:
//   lane docks at 8 + 256 deck + 8 + 608 chat + 8 + 272 lane + 8 = 1168
//   deck docks at 8 + 256 + 8 + 608 + 8                          =  888
//   compact gutters and turn headings below 640, short windows below 600.

enum Hy {
    /// Set with the appearance (see `Theme.applyAppearance`). Read at draw
    /// time, so OLED differs from dark without a second NSAppearance.
    nonisolated(unsafe) static var oled = false

    // MARK: Scale

    enum Grid {
        static let unit: CGFloat = 4
        static let gutter: CGFloat = 8
        static let deckWidth: CGFloat = 256
        static let laneWidth: CGFloat = 272
        static let column: CGFloat = 640
        static let band: CGFloat = 52
    }

    enum Break {
        static let laneDocks: CGFloat = 1168
        static let deckDocks: CGFloat = 888
        static let compact: CGFloat = 640
        static let short: CGFloat = 600
    }

    /// 13 × 1.2ᵏ, each on a 4 pt line.
    enum TypeScale {
        static let caption: CGFloat = 11   // 16 line
        static let body: CGFloat = 13      // 20 line
        static let reading: CGFloat = 16   // 24 line
        static let turn: CGFloat = 19      // 28 line
        static let title: CGFloat = 22     // 28 line
        static let hero: CGFloat = 32      // 40 line
    }

    // MARK: Colour — Field Unit
    //
    // light #E8E7E3 warm grey ground, #F6F5F2 modules, near-black ink
    // dark  #111111 "black edition" ground, #1C1C1C modules, bone ink
    // OLED  #000 everywhere, hairlines instead of fills
    // Third-tier ink holds 4.5:1 on both ground and module.

    private typealias RGBA = (hex: UInt32, alpha: CGFloat)

    private static func color(_ name: String, light: RGBA, dark: RGBA, oled: RGBA? = nil) -> Color {
        // Unnamed on purpose: AppKit caches a named dynamic colour per
        // appearance, and OLED shares the dark appearance with Dark.
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let value = isDark ? ((Hy.oled ? oled : nil) ?? dark) : light
            return NSColor(srgbRed: CGFloat((value.hex >> 16) & 0xFF) / 255,
                           green: CGFloat((value.hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(value.hex & 0xFF) / 255,
                           alpha: value.alpha)
        })
    }

    static let bg = color("bg", light: (0xE8E7E3, 1), dark: (0x111111, 1), oled: (0x000000, 1))
    static let panel = color("panel", light: (0xE0DFDA, 0.92), dark: (0x181818, 0.9), oled: (0x000000, 1))
    static let raise = color("raise", light: (0xF6F5F2, 1), dark: (0x1C1C1C, 1), oled: (0x000000, 1))
    static let hover = color("hover", light: (0x000000, 0.05), dark: (0xFFFFFF, 0.06))
    static let sel = color("sel", light: (0x000000, 0.08), dark: (0xFFFFFF, 0.10), oled: (0xFFFFFF, 0.09))
    static let line = color("line", light: (0x2B2721, 0.12), dark: (0xFFFFFF, 0.08), oled: (0xFFFFFF, 0.10))
    static let line2 = color("line2", light: (0x2B2721, 0.20), dark: (0xFFFFFF, 0.14), oled: (0xFFFFFF, 0.16))
    static let text = color("text", light: (0x151515, 1), dark: (0xEDEDED, 1), oled: (0xFFFFFF, 0.86))
    static let text2 = color("text2", light: (0x4F4E4A, 1), dark: (0xA6A49E, 1), oled: (0xEBEBF5, 0.62))
    static let text3 = color("text3", light: (0x67655F, 1), dark: (0x8A8883, 1), oled: (0xEBEBF5, 0.52))
    static let ok = color("ok", light: (0x1E8E3E, 1), dark: (0x2DB84C, 1))
    static let warn = color("warn", light: (0xB45309, 1), dark: (0xFBBF24, 1))
    static let bad = color("bad", light: (0xC81E1E, 1), dark: (0xF87171, 1))
    /// Solid fill for white-text danger badges/buttons (≥ 5.2:1 WCAG AA in light & dark).
    static let badFill = color("badFill", light: (0xC81E1E, 1), dark: (0xDC2626, 1))
    static let code = color("code", light: (0x000000, 0.05), dark: (0xFFFFFF, 0.08))
    static let well = color("well", light: (0x000000, 0.05), dark: (0x000000, 0.35), oled: (0xFFFFFF, 0.04))
    static let sheen = color("sheen", light: (0xFFFFFF, 0.5), dark: (0xFFFFFF, 0.05), oled: (0x000000, 0))
    static let shadow = color("shadow", light: (0x000000, 0.06), dark: (0x000000, 0.40), oled: (0x000000, 0))
    static let scrim = color("scrim", light: (0x000000, 0.12), dark: (0x000000, 0.28))

    // Field Unit hardware parts, the same values the iOS companion ships.
    /// The composer body and other housings.
    static let chassis = color("chassis", light: (0xEFEEEA, 1), dark: (0x181818, 1), oled: (0x000000, 1))
    /// Recessed slot cut into a chassis: the editor, LED tracks.
    static let track = color("track", light: (0xDEDDD8, 1), dark: (0x0A0A0A, 1), oled: (0x0A0A0A, 1))
    /// A key's face and the 1 pt lip under it.
    static let keyFace = color("keyFace", light: (0xF6F5F2, 1), dark: (0x222222, 1), oled: (0x111111, 1))
    static let keyFaceDown = color("keyFaceDown", light: (0xE4E3DE, 1), dark: (0x1A1A1A, 1), oled: (0x0A0A0A, 1))
    static let keyRim = color("keyRim", light: (0xCFCDC7, 1), dark: (0x333333, 1))
    static let keyLip = color("keyLip", light: (0xBDBBB5, 1), dark: (0x000000, 1))
    /// Inverted plate: black on the light unit, bone on the black one.
    static let plate = color("plate", light: (0x1A1A1A, 1), dark: (0xE9E8E4, 1))
    static let plateInk = color("plateInk", light: (0xF6F5F2, 1), dark: (0x151515, 1))
    static let plateDim = color("plateDim", light: (0xA3A29D, 1), dark: (0x5C5B57, 1))
    static let plateLip = color("plateLip", light: (0x000000, 1), dark: (0xA3A29D, 1))
    /// LCD readout. Always dark.
    static let display = color("display", light: (0x121212, 1), dark: (0x050505, 1))
    static let displayInk = color("displayInk", light: (0xEDEDED, 1), dark: (0xEDEDED, 1))
    static let displayDim = color("displayDim", light: (0x8C8C8C, 1), dark: (0x8C8C8C, 1))
    static let displayOff = color("displayOff", light: (0x2A2A2A, 1), dark: (0x222222, 1))
    static let led = color("led", light: (0x2DB84C, 1), dark: (0x2DB84C, 1))
    static let ledOff = color("ledOff", light: (0xB5B3AD, 1), dark: (0x3A3A3A, 1))
    static let screw = color("screw", light: (0xB5B3AD, 1), dark: (0x3A3A3A, 1))
    /// The logo's apex dot.
    static let beacon = color("beacon", light: (0xD71921, 1), dark: (0xFF3B30, 1))

    static var accent: Color { Theme.accent }
    static var accentWash: Color { Theme.accent.opacity(0.24) }
    /// Ink on an accent fill: near-black on signal orange, white otherwise.
    static var onAccent: Color { Theme.onAccent }

    // MARK: Motion
    //
    // Apple Fluid + Design-Engineering calibrated motion:
    // - All UI transitions stay ≤ 340 ms (most 150–240 ms) so the app feels crisp.
    // - Critically damped springs for chrome/panels; gentle 0.10–0.12 bounce only
    //   where tactile confirmation or physical momentum benefits from it.

    enum Motion {
        static let t1: Double = 0.10
        static let t2: Double = 0.15
        static let t3: Double = 0.22
        static let t4: Double = 0.28
        static let t5: Double = 0.34

        static func out(_ duration: Double = t3) -> Animation {
            .timingCurve(0.23, 1, 0.32, 1, duration: duration)
        }
        static let settle = Animation.spring(duration: 0.24, bounce: 0)
        static let spring = Animation.spring(duration: 0.24, bounce: 0.12)
        static let glide = Animation.spring(duration: 0.34, bounce: 0.08)
        static let hover = Animation.easeOut(duration: t2)
    }
}

// MARK: - Materials

extension Hy {
    /// Panels 8 pt inside the window take the window's own corner minus the
    /// inset (concentric), so their curves run parallel to the window's. The
    /// fallback is the value measured on macOS 26+: an 18 pt window corner.
    static var panelShape: AnyShape {
        if #available(macOS 26.0, *) {
            return AnyShape(ConcentricRectangle(corners: .concentric(minimum: .fixed(10)), isUniform: true))
        }
        return AnyShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

extension View {
    /// Glass panel: blur, a hairline and a 1 pt top highlight. Nothing moves:
    /// the panels are on screen all the time, so any idle motion here costs
    /// a full-panel redraw over a material every frame.
    func hyPanel(radius: CGFloat = 16, floating: Bool = false) -> some View {
        modifier(HyPanelModifier(radius: radius, floating: floating))
    }

    /// The raised surface: composer, approval card, edit card, menus.
    func hyRaised(radius: CGFloat = 16, shadow: Bool = true) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return self
            .background(shape.fill(Hy.raise))
            .overlay(shape.strokeBorder(Hy.line2, lineWidth: 0.5).allowsHitTesting(false))
            .shadow(color: shadow ? Hy.shadow : .clear, radius: 12, y: 8)
    }
}

private struct HyPanelModifier: ViewModifier {
    let radius: CGFloat
    let floating: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = Hy.panelShape
        content
            .background {
                if Hy.oled {
                    shape.fill(Color.black)
                } else if reduceTransparency {
                    shape.fill(Hy.raise)
                } else {
                    shape.fill(.ultraThinMaterial).overlay(shape.fill(Hy.panel))
                }
            }
            .overlay {
                ZStack(alignment: .top) {
                    // A 1 pt stroke clipped to the shape leaves a 0.5 pt
                    // hairline inside the edge.
                    shape.stroke(Hy.line2, lineWidth: 1)
                    shape.stroke(Hy.sheen, lineWidth: 2).mask(alignment: .top) {
                        Rectangle().frame(height: 1.5)
                    }
                }
                .clipShape(shape)
                .allowsHitTesting(false)
            }
            .shadow(color: floating ? Color.black.opacity(Hy.oled ? 0 : 0.35) : .clear, radius: 32, y: 16)
    }
}

// MARK: - Signals

/// Accent dot that breathes between 35 and 100 % while something works.
struct HyLiveDot: View {
    var size: CGFloat = 6
    var color: Color = Hy.accent
    @State private var lit = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
            .opacity(lit || reduceMotion ? 1 : 0.35)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.timingCurve(0.45, 0, 0.55, 1, duration: 1.6).repeatForever(autoreverses: true)) {
                    lit = true
                }
            }
            .accessibilityHidden(true)
    }
}

/// Green status dot with a ring that expands and fades every 2.6 s.
struct HyPulseDot: View {
    var color: Color = Hy.ok
    var live = true
    @State private var expand = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .background {
                if live && !reduceMotion && !Hy.oled {
                    Circle()
                        .stroke(color.opacity(expand ? 0 : 0.5), lineWidth: 2)
                        .frame(width: expand ? 20 : 8, height: expand ? 20 : 8)
                }
            }
            .onAppear {
                guard live, !reduceMotion else { return }
                withAnimation(Hy.Motion.out(2.6).repeatForever(autoreverses: false)) { expand = true }
            }
            .accessibilityHidden(true)
    }
}

/// The step node, 16 pt: done fills green, running spins, waiting pulses
/// amber, skipped is dashed, to-do is hollow.
struct HyNode: View {
    enum State: Equatable { case todo, done, now, wait, skip, failed }
    let state: State
    @SwiftUI.State private var spin = false
    @SwiftUI.State private var pulse = false
    @SwiftUI.State private var ticked = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            switch state {
            case .todo:
                Circle().strokeBorder(Hy.line2, lineWidth: 1.5)
            case .skip:
                Circle().strokeBorder(Hy.line2, style: StrokeStyle(lineWidth: 1.5, dash: [2.5, 2.5]))
            case .done:
                Circle().fill(Hy.ok)
                    .overlay(Image(systemName: "checkmark").font(.system(size: 8, weight: .bold)).foregroundStyle(.white))
                    .scaleEffect(ticked || reduceMotion ? 1 : 0.72)
                    .onAppear {
                        if reduceMotion {
                            ticked = true
                        } else {
                            withAnimation(Hy.Motion.spring) { ticked = true }
                        }
                    }
            case .failed:
                Circle().fill(Hy.badFill)
                    .overlay(Image(systemName: "xmark").font(.system(size: 7, weight: .bold)).foregroundStyle(.white))
            case .now:
                Circle().trim(from: 0, to: 0.75)
                    .stroke(Hy.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .padding(1)
                    .rotationEffect(.degrees(spin ? 360 : 0))
                    .onAppear {
                        guard !reduceMotion else { return }
                        withAnimation(.linear(duration: 1).repeatForever(autoreverses: false)) { spin = true }
                    }
            case .wait:
                Circle().strokeBorder(Hy.warn, lineWidth: 2)
                    .background {
                        if !reduceMotion {
                            Circle().stroke(Hy.warn.opacity(pulse ? 0 : 0.5), lineWidth: 2)
                                .frame(width: pulse ? 28 : 16, height: pulse ? 28 : 16)
                        }
                    }
                    .onAppear {
                        guard !reduceMotion else { return }
                        withAnimation(Hy.Motion.out(1.6).repeatForever(autoreverses: false)) { pulse = true }
                    }
            }
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
}

/// Solid 8 × 16 accent caret, blinking at 1 Hz.
struct HyCaret: View {
    @State private var on = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        RoundedRectangle(cornerRadius: 2, style: .continuous)
            .fill(Hy.accent)
            .frame(width: 8, height: 16)
            .opacity(on ? 1 : 0)
            .task {
                guard !reduceMotion else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(500))
                    on.toggle()
                }
            }
            .accessibilityHidden(true)
    }
}

/// A label whose light sweeps left to right while its step runs.
struct HyShimmer: ViewModifier {
    var active: Bool
    @State private var phase: CGFloat = 1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if active && !reduceMotion {
            content
                .foregroundStyle(Hy.text2)
                .overlay {
                    GeometryReader { proxy in
                        LinearGradient(stops: [.init(color: .clear, location: 0.4),
                                               .init(color: Hy.text, location: 0.5),
                                               .init(color: .clear, location: 0.6)],
                                       startPoint: .leading, endPoint: .trailing)
                            .frame(width: proxy.size.width * 2.5)
                            .offset(x: proxy.size.width * (phase * 2.5 - 1.5))
                    }
                    .mask(content)
                    .allowsHitTesting(false)
                }
                .onAppear {
                    withAnimation(.linear(duration: 1.6).repeatForever(autoreverses: false)) { phase = -0.2 }
                }
        } else {
            content
        }
    }
}

extension View {
    func hyShimmer(_ active: Bool) -> some View { modifier(HyShimmer(active: active)) }
}

/// Small key-cap label: ⌘K, ⌘N.
struct HyKbd: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .regular))
            .foregroundStyle(Hy.text2)
            .padding(.horizontal, 4)
            .frame(height: 20)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(Hy.oled ? Color.clear : Hy.sel))
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(Hy.oled ? Hy.line2 : .clear, lineWidth: 0.5))
            .accessibilityHidden(true)
    }
}

// MARK: - Buttons

/// Icon button on the 4 pt grid: 32 round in bars, 28 square in rows.
struct HyIconButtonStyle: ButtonStyle {
    var size: CGFloat = 32
    var radius: CGFloat? = nil
    var isOn = false

    func makeBody(configuration: Configuration) -> some View {
        HyIconButtonBody(configuration: configuration, size: size,
                         radius: radius ?? size / 2, isOn: isOn)
    }
}

private struct HyIconButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let size: CGFloat
    let radius: CGFloat
    let isOn: Bool
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        configuration.label
            .font(.system(size: 15, weight: .regular))
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(hovering || isOn ? Hy.text : (Hy.oled ? Hy.text3 : Hy.text2))
            .frame(width: size, height: size)
            .background(shape.fill(isOn ? Hy.sel : hovering ? Hy.hover : .clear))
            .contentShape(shape)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.94 : 1)
            .opacity(isEnabled ? 1 : 0.4)
            .animation(Hy.Motion.hover, value: hovering)
            .animation(Hy.Motion.spring, value: configuration.isPressed)
            .onHover { hovering = $0 && isEnabled }
    }
}

/// Text buttons: 32 high, radius 8, 12 side padding, 13 / 20.
struct HyButtonStyle: ButtonStyle {
    enum Kind { case plain, fill, tint, destructive }
    var kind: Kind = .plain
    var height: CGFloat = 32

    func makeBody(configuration: Configuration) -> some View {
        HyButtonBody(configuration: configuration, kind: kind, height: height)
    }
}

private struct HyButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let kind: HyButtonStyle.Kind
    let height: CGFloat
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        configuration.label
            .font(.system(size: 13, weight: kind == .fill ? .semibold : .regular))
            .lineLimit(1)
            .foregroundStyle(foreground)
            .padding(.horizontal, 12)
            .frame(minHeight: height)
            .background(shape.fill(fill))
            .overlay(shape.strokeBorder(Hy.oled && kind == .tint ? Hy.line2 : .clear, lineWidth: 0.5))
            .brightness(kind == .fill && hovering ? 0.06 : 0)
            .contentShape(shape)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .opacity(isEnabled ? 1 : 0.45)
            .animation(Hy.Motion.hover, value: hovering)
            .animation(Hy.Motion.spring, value: configuration.isPressed)
            .onHover { hovering = $0 && isEnabled }
    }

    private var foreground: Color {
        switch kind {
        case .fill: Hy.onAccent
        case .destructive: Hy.bad
        case .tint: Hy.text
        case .plain: hovering ? Hy.text : Hy.text2
        }
    }

    private var fill: Color {
        switch kind {
        case .fill: Hy.accent
        case .tint: Hy.oled ? .clear : Hy.sel
        case .plain, .destructive: hovering ? Hy.hover : .clear
        }
    }
}

/// Capsule suggestion / chip button: 32 high, radius 16.
struct HyPillButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HyPillBody(configuration: configuration)
    }
}

private struct HyPillBody: View {
    let configuration: ButtonStyleConfiguration
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        configuration.label
            .font(.system(size: 13))
            .foregroundStyle(Hy.text)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(Capsule().fill(Hy.oled ? Color.clear : (hovering ? Hy.text.opacity(0.14) : Hy.sel)))
            .overlay(Capsule().strokeBorder(Hy.oled ? Hy.line2 : .clear, lineWidth: 0.5))
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.95 : 1)
            .animation(Hy.Motion.hover, value: hovering)
            .animation(Hy.Motion.spring, value: configuration.isPressed)
            .onHover { hovering = $0 }
    }
}

// MARK: - Transitions

/// Rise: 24 below, 97 %, 6 pt blur, settling over 680 ms.
private struct HyRiseModifier: ViewModifier {
    let progress: CGFloat
    func body(content: Content) -> some View {
        content
            .opacity(progress)
            .offset(y: (1 - progress) * 24)
            .scaleEffect(0.97 + 0.03 * progress)
            .blur(radius: (1 - progress) * 6)
    }
}

/// Depth: arrives from 120 pt behind the glass with a 6 pt blur.
private struct HyDepthModifier: ViewModifier {
    let progress: CGFloat
    func body(content: Content) -> some View {
        content
            .opacity(progress)
            .scaleEffect(0.91 + 0.09 * progress)
            .blur(radius: (1 - progress) * 6)
    }
}

extension AnyTransition {
    static var hyRise: AnyTransition {
        .modifier(active: HyRiseModifier(progress: 0), identity: HyRiseModifier(progress: 1))
    }
    static var hyDepth: AnyTransition {
        .modifier(active: HyDepthModifier(progress: 0), identity: HyDepthModifier(progress: 1))
    }
    static func hySlide(_ edge: Edge) -> AnyTransition {
        .move(edge: edge).combined(with: .opacity)
    }
}

// MARK: - Text

extension View {
    /// 11 / 16 caption in the third text tier.
    func hyCaption() -> some View {
        font(.system(size: Hy.TypeScale.caption)).foregroundStyle(Hy.text3)
    }

    /// 11 / 16 semibold label: "You", group names, panel headings.
    func hyLabel() -> some View {
        font(.system(size: Hy.TypeScale.caption, weight: .semibold)).foregroundStyle(Hy.text3)
    }
}

// MARK: - Field Unit parts
//
// The Teenage Engineering language shared with the iOS companion: flat keys
// with a 1 pt rim and lip that sink 1 pt when pressed, mono silkscreen
// labels, LEDs, an LCD readout and the dotted beacon logo.

/// Silkscreen label: mono caps printed on the chassis.
struct FieldPrint: View {
    let text: String
    var color: Color = Hy.text3
    var size: CGFloat = 10

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: size, weight: .medium, design: .monospaced))
            .tracking(0.8)
            .foregroundStyle(color)
            .lineLimit(1)
    }
}

/// Indicator LED. A lit one glows a little, like the real part.
struct FieldLED: View {
    var color: Color = Hy.led
    var lit = true
    var size: CGFloat = 6

    var body: some View {
        Circle()
            .fill(lit ? color : Hy.ledOff)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// Segments with a lit block sweeping while work runs.
/// ponytail: indeterminate on purpose, the agent reports no step count.
struct FieldScanner: View {
    var segments = 7
    var height: CGFloat = 8
    var lit: Color = Hy.accent
    var off: Color = Hy.track
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var activeState

    var body: some View {
        let animates = !reduceMotion && activeState != .inactive
        TimelineView(.animation(minimumInterval: 0.16, paused: !animates)) { timeline in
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

/// The flat TE key. `key` is the moulded face, `signal` the orange primary,
/// `plate` the inverted latched/selected face.
struct FieldKeyStyle: ButtonStyle {
    enum Tone { case key, signal, plate }
    var tone: Tone = .key
    var radius: CGFloat = 8

    func makeBody(configuration: Configuration) -> some View {
        FieldKeyBody(configuration: configuration, tone: tone, radius: radius)
    }
}

private struct FieldKeyBody: View {
    let configuration: ButtonStyleConfiguration
    let tone: FieldKeyStyle.Tone
    let radius: CGFloat
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let down = configuration.isPressed && isEnabled && !reduceMotion
        configuration.label
            .foregroundStyle(ink)
            .offset(y: down ? 1 : 0)
            .background {
                shape.fill(lip)
                    .offset(y: 1)
                    .overlay {
                        shape.fill(face)
                            .overlay { if hovering && isEnabled { shape.fill(Hy.hover) } }
                            .overlay {
                                if tone == .key {
                                    shape.strokeBorder(Hy.keyRim, lineWidth: contrast == .increased ? 1.5 : 1)
                                }
                            }
                            .offset(y: down ? 1 : 0)
                    }
            }
            .contentShape(shape)
            .opacity(isEnabled ? 1 : 0.4)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: configuration.isPressed)
            .onHover { hovering = $0 }
    }

    private var face: Color {
        switch tone {
        case .key: configuration.isPressed ? Hy.keyFaceDown : Hy.keyFace
        case .signal: Hy.accent
        case .plate: Hy.plate
        }
    }

    private var lip: Color {
        switch tone {
        case .key: Hy.keyLip
        case .signal: Color.black.opacity(0.35)
        case .plate: Hy.plateLip
        }
    }

    private var ink: Color {
        switch tone {
        case .key: Hy.text
        case .signal: Hy.onAccent
        case .plate: Hy.plateInk
        }
    }
}

/// The dotted beacon from the Vamp app icon, with its red apex dot.
struct FieldBeacon: View {
    var ink: Color = Hy.text
    var size: CGFloat = 24

    private static let rows: [(Int, [Int])] = [
        (1, [4, 5, 6]), (2, Array(3...7)), (3, Array(2...8)),
        (4, Array(1...9)), (5, [2, 5, 8]), (6, [2, 5, 8]),
        (7, [2, 5, 8]), (8, Array(1...9)), (9, Array(0...10)),
    ]

    var body: some View {
        Canvas { context, bounds in
            let step = bounds.width / 11
            let diameter = step * 0.64
            for (row, columns) in Self.rows {
                for column in columns {
                    let x = (CGFloat(column) + 0.5) * step, y = (CGFloat(row) + 0.6) * step
                    context.fill(Path(ellipseIn: CGRect(x: x - diameter / 2, y: y - diameter / 2,
                                                        width: diameter, height: diameter)),
                                 with: .color(ink))
                }
            }
        }
        .overlay(alignment: .top) {
            let dot = max(2.2, size * 0.088)
            Circle().fill(Hy.beacon).frame(width: dot, height: dot).offset(y: -dot * 0.42)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// The app icon in miniature: dotted beacon on its dark tile.
struct FieldLogoTile: View {
    var size: CGFloat = 32

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
            .fill(Color(hex: 0x1C1D20))
            .overlay(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
            .frame(width: size, height: size)
            .overlay { FieldBeacon(ink: Color(white: 0.95), size: size * 0.66) }
            .accessibilityHidden(true)
    }
}
