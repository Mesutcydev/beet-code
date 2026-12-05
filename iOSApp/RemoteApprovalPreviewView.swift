import SwiftUI

// MARK: - Approval preview

/// Precision diff / command preview for approval cards.
struct RemoteApprovalPreviewView: View {
    let preview: RemoteApprovalPreview
    @Environment(\.remoteAppearance) private var appearance
    @ScaledMetric(relativeTo: .footnote) private var codeFontSize: CGFloat = 12.5
    @ScaledMetric(relativeTo: .footnote) private var codeLineHeight: CGFloat = 19
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let collapsedLines = 14

    private var parsed: (shown: [String], hidden: Int) { preview.lines() }

    private var visibleLines: [String] {
        expanded ? parsed.shown : Array(parsed.shown.prefix(Self.collapsedLines))
    }

    private var remaining: Int {
        let hiddenByCollapse = expanded ? 0 : max(0, parsed.shown.count - Self.collapsedLines)
        return hiddenByCollapse + parsed.hidden
    }

    var body: some View {
        if preview.hasContent {
            VStack(alignment: .leading, spacing: 0) {
                header
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .overlay(alignment: .bottom) { VampHairline().opacity(0.65) }
                lineList
                    .padding(.vertical, 4)
                if remaining > 0 || (expanded && parsed.shown.count > Self.collapsedLines) {
                    VampHairline().opacity(0.65)
                    Button {
                        withAnimation(reduceMotion ? nil : RemoteInstrument.motion) { expanded.toggle() }
                    } label: {
                        Text(expanded ? "Show less" : "Show \(remaining) more line\(remaining == 1 ? "" : "s")")
                            .font(.caption.monospaced().weight(.semibold))
                            .foregroundStyle(BeetTheme.accentBright)
                            .frame(maxWidth: .infinity, minHeight: 40)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(VampScalePressStyle(scale: 0.98))
                }
            }
            .background(
                appearance == .dark ? Color(red: 0.065, green: 0.068, blue: 0.082) : RemoteInstrument.recess,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(RemoteInstrument.seam.opacity(0.75), lineWidth: 0.75)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private var header: some View {
        HStack(spacing: 7) {
            Image(systemName: preview.isDiff ? "doc.text" : "terminal")
                .font(.caption.weight(.semibold))
                .foregroundStyle(RemoteInstrument.secondaryInk)
                .accessibilityHidden(true)
            Text(preview.isDiff ? (preview.path ?? "Edit") : "Command")
                .font(.caption.monospaced().weight(.medium))
                .foregroundStyle(RemoteInstrument.ink.opacity(0.85))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 6)
            if preview.isDiff, let added = preview.added, let removed = preview.removed {
                Text("+\(added)")
                    .font(.caption2.monospacedDigit().weight(.bold))
                    .foregroundStyle(Self.addedText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Self.addedText.opacity(0.14), in: Capsule())
                Text("-\(removed)")
                    .font(.caption2.monospacedDigit().weight(.bold))
                    .foregroundStyle(Self.removedText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Self.removedText.opacity(0.14), in: Capsule())
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(diffAccessibilitySummary)
    }

    private var lineList: some View {
        ScrollView([.horizontal, .vertical], showsIndicators: true) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(visibleLines.enumerated()), id: \.offset) { _, line in
                    Text(line.isEmpty ? " " : line)
                        .font(.system(size: codeFontSize, design: .monospaced))
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(height: codeLineHeight)
                        .foregroundStyle(color(for: line))
                        .padding(.horizontal, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(background(for: line))
                }
            }
            .padding(.vertical, 2)
            .textSelection(.enabled)
        }
        .frame(height: min(CGFloat(visibleLines.count) * codeLineHeight + 4, 240))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(preview.isDiff
                            ? "Diff, \(parsed.shown.count) lines"
                            : "Command: \(preview.content ?? "")")
    }

    private static let addedText = RemoteInstrument.green
    private static let removedText = RemoteInstrument.danger

    private func color(for line: String) -> Color {
        guard preview.isDiff else { return RemoteInstrument.ink }
        if line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("@@") {
            return RemoteInstrument.secondaryInk
        }
        if line.hasPrefix("+") { return Self.addedText }
        if line.hasPrefix("-") { return Self.removedText }
        return RemoteInstrument.ink
    }

    private func background(for line: String) -> Color {
        guard preview.isDiff else { return .clear }
        if line.hasPrefix("+++") || line.hasPrefix("---") { return .clear }
        if line.hasPrefix("+") { return Self.addedText.opacity(0.12) }
        if line.hasPrefix("-") { return Self.removedText.opacity(0.12) }
        return .clear
    }

    private var diffAccessibilitySummary: String {
        guard preview.isDiff else { return "Command to run" }
        let path = preview.path ?? "a file"
        let added = preview.added ?? 0
        let removed = preview.removed ?? 0
        return "\(path), \(added) line\(added == 1 ? "" : "s") added, \(removed) removed"
    }
}
