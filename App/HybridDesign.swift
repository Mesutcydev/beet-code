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

    // MARK: Colour
    //
    // dark  #1C1C1E ground, #2A2A2D raised, white text at 92 / 68 / 56 %
    // light #FFFFFF ground, black text at 88 / 78 / 68 %
    // OLED  #000 everywhere, hairlines instead of fills, text 86 / 62 / 52 %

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

    static let bg = color("bg", light: (0xFFFFFF, 1), dark: (0x1C1C1E, 1), oled: (0x000000, 1))
    static let panel = color("panel", light: (0xF2F2F5, 0.9), dark: (0x2A2A2D, 0.86), oled: (0x000000, 1))
    static let raise = color("raise", light: (0xFFFFFF, 1), dark: (0x2A2A2D, 1), oled: (0x000000, 1))
    static let hover = color("hover", light: (0x000000, 0.04), dark: (0xFFFFFF, 0.06))
    static let sel = color("sel", light: (0x000000, 0.07), dark: (0xFFFFFF, 0.10), oled: (0xFFFFFF, 0.09))
    static let line = color("line", light: (0x000000, 0.08), dark: (0xFFFFFF, 0.08), oled: (0xFFFFFF, 0.10))
    static let line2 = color("line2", light: (0x000000, 0.13), dark: (0xFFFFFF, 0.14), oled: (0xFFFFFF, 0.16))
    static let text = color("text", light: (0x000000, 0.88), dark: (0xFFFFFF, 0.92), oled: (0xFFFFFF, 0.86))
    static let text2 = color("text2", light: (0x3C3C43, 0.78), dark: (0xEBEBF5, 0.68), oled: (0xEBEBF5, 0.62))
    static let text3 = color("text3", light: (0x3C3C43, 0.68), dark: (0xEBEBF5, 0.56), oled: (0xEBEBF5, 0.52))
    static let ok = color("ok", light: (0x248A3D, 1), dark: (0x30D158, 1))
    static let warn = color("warn", light: (0xB25000, 1), dark: (0xFFB340, 1))
    static let bad = color("bad", light: (0xD70015, 1), dark: (0xFF6961, 1))
    static let code = color("code", light: (0x000000, 0.05), dark: (0xFFFFFF, 0.08))
    static let well = color("well", light: (0x000000, 0.04), dark: (0x000000, 0.30), oled: (0xFFFFFF, 0.04))
    static let sheen = color("sheen", light: (0xFFFFFF, 0.5), dark: (0xFFFFFF, 0.05), oled: (0x000000, 0))
    static let shadow = color("shadow", light: (0x000000, 0.08), dark: (0x000000, 0.28), oled: (0x000000, 0))
    static let scrim = color("scrim", light: (0x000000, 0.12), dark: (0x000000, 0.28))

    static var accent: Color { Theme.accent }
    static var accentWash: Color { Theme.accent.opacity(0.24) }

    // MARK: Motion
    //
    // out    cubic-bezier(.16, 1, .3, 1)   settling
    // spring cubic-bezier(.34, 1.56, .64, 1) small overshoot for presses
    // glide  cubic-bezier(.34, 1.2, .64, 1)  panels and the docking composer

    enum Motion {
        static let t1: Double = 0.10
        static let t2: Double = 0.16
        static let t3: Double = 0.26
        static let t4: Double = 0.42
        static let t5: Double = 0.68

        static func out(_ duration: Double = t4) -> Animation {
            .timingCurve(0.16, 1, 0.3, 1, duration: duration)
        }
        static let spring = Animation.spring(duration: t3, bounce: 0.38)
        static let glide = Animation.spring(duration: t5, bounce: 0.16)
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
    /// Glass panel: blur, a hairline, a 1 pt top highlight and a slow sheen.
    /// OLED: true black with a hairline and nothing moving.
    func hyPanel(radius: CGFloat = 16, sheen: Bool = true, floating: Bool = false) -> some View {
        modifier(HyPanelModifier(radius: radius, sheen: sheen, floating: floating))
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
    let sheen: Bool
    let floating: Bool

    func body(content: Content) -> some View {
        let shape = Hy.panelShape
        content
            .background {
                if Hy.oled {
                    shape.fill(Color.black)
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
                    if sheen && !Hy.oled { HySheen(radius: radius) }
                }
                .clipShape(shape)
                .allowsHitTesting(false)
            }
            .shadow(color: floating ? Color.black.opacity(Hy.oled ? 0 : 0.35) : .clear, radius: 32, y: 16)
    }
}

/// A narrow white band that crosses the panel for 38 % of a 13 s cycle and
/// rests for the remainder. No frames are produced while it rests.
struct HySheen: View {
    var radius: CGFloat
    @State private var phase: CGFloat = -0.6
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var activeState

    var body: some View {
        GeometryReader { proxy in
            LinearGradient(
                stops: [.init(color: .clear, location: 0.46),
                        .init(color: Hy.sheen, location: 0.5),
                        .init(color: .clear, location: 0.54)],
                startPoint: .leading, endPoint: .trailing)
                .frame(width: proxy.size.width * 3)
                .rotationEffect(.degrees(15))
                .offset(x: proxy.size.width * phase * 2 - proxy.size.width)
        }
        .clipShape(Hy.panelShape)
        .opacity(reduceMotion || activeState == .inactive ? 0 : 1)
        .task(id: reduceMotion) {
            guard !reduceMotion else { return }
            while !Task.isCancelled {
                phase = 1.5
                withAnimation(.timingCurve(0.45, 0, 0.55, 1, duration: 4.94)) { phase = -0.6 }
                try? await Task.sleep(for: .seconds(13))
            }
        }
        .accessibilityHidden(true)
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
                    .scaleEffect(ticked || reduceMotion ? 1 : 0.4)
                    .onAppear { withAnimation(Hy.Motion.spring) { ticked = true } }
            case .failed:
                Circle().fill(Hy.bad)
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
        case .fill: .white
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
