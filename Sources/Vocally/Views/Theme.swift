import AppKit
import SwiftUI

/// The app's look: brand colours taken from the app icon, spacing and corner sizes, and motion timings.
/// Standard controls keep the system accent colour; the brand gradient marks Vocally's own elements.
enum Theme {
    /// The icon's violet-to-blue, a little deeper at the blue end so white symbols on it stay legible.
    static let brand = LinearGradient(colors: [Color(red: 0.40, green: 0.30, blue: 0.98), Color(red: 0.12, green: 0.52, blue: 0.92)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing)
    static let recording = LinearGradient(colors: [Color(red: 0.96, green: 0.33, blue: 0.38), Color(red: 0.82, green: 0.12, blue: 0.22)],
                                          startPoint: .topLeading, endPoint: .bottomTrailing)
    static let brandTint = Color(red: 0.40, green: 0.30, blue: 0.98)
    static let recordingTint = Color(red: 0.90, green: 0.20, blue: 0.27)

    /// Card surface: white on the light window background, a faint lift on the dark one.
    static let cardFill = adaptive(light: .white, dark: .white.withAlphaComponent(0.06))
    static let cardBorder = adaptive(light: .black.withAlphaComponent(0.09), dark: .white.withAlphaComponent(0.10))
    static let keyFill = adaptive(light: .white, dark: .white.withAlphaComponent(0.14))

    enum Spacing {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
    }

    enum Radius {
        static let sm: CGFloat = 5
        static let md: CGFloat = 9
        static let lg: CGFloat = 14
    }

    enum Motion {
        /// Hover, press and small state changes.
        static let quick = Animation.easeOut(duration: 0.15)
        /// Content swapping in and out.
        static let standard = Animation.easeInOut(duration: 0.25)
    }

    private static func adaptive(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        })
    }
}

// MARK: - Status

extension DictationController.Phase {
    /// A word or two for status badges.
    var shortLabel: String {
        switch self {
        case .idle: "Starting"
        case .loadingModel(let p): p > 0 && p < 1 ? "Downloading" : "Loading model"
        case .ready: "Ready"
        case .recording: "Listening"
        case .transcribing: "Transcribing"
        case .failed: "Needs attention"
        }
    }

    var tint: Color {
        switch self {
        case .ready: .green
        case .recording: Theme.recordingTint
        case .transcribing, .loadingModel, .idle: .orange
        case .failed: .yellow
        }
    }
}

/// A coloured dot with the phase's name, so the state never depends on colour alone.
struct StatusBadge: View {
    let phase: DictationController.Phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(phase.tint)
                .frame(width: 7, height: 7)
                .opacity(pulse ? 0.35 : 1)
                .animation(pulse ? .easeInOut(duration: 0.8).repeatForever() : .default, value: pulse)
            Text(phase.shortLabel)
                .font(.caption.weight(.medium))
                .monospacedDigit()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(phase.tint.opacity(0.14), in: Capsule())
        .accessibilityElement(children: .combine)
    }

    private var pulse: Bool { phase == .recording && !reduceMotion }
}

/// A small rounded square in the brand gradient with the icon's symbol, standing in for the app icon.
struct AppGlyph: View {
    var size: CGFloat = 28

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
            .fill(Theme.brand)
            .frame(width: size, height: size)
            .overlay(
                Image(systemName: "waveform.and.mic")
                    .font(.system(size: size * 0.5, weight: .semibold))
                    .foregroundStyle(.white)
            )
            .accessibilityHidden(true)
    }
}

// MARK: - Cards

/// A rounded surface that groups related content, with an optional heading.
struct Card<Content: View>: View {
    var title: String?
    var systemImage: String?
    /// A link at the trailing end of the heading, such as "Show All".
    var action: (title: String, perform: () -> Void)?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            if let title {
                HStack(alignment: .firstTextBaseline) {
                    HStack(spacing: 6) {
                        if let systemImage {
                            Image(systemName: systemImage).accessibilityHidden(true)
                        }
                        Text(title)
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: Theme.Spacing.sm)
                    if let action {
                        Button(action.title, action: action.perform)
                            .buttonStyle(.link)
                            .font(.subheadline)
                    }
                }
            }
            content
        }
        .padding(Theme.Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.cardFill, in: RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous).strokeBorder(Theme.cardBorder))
    }
}

/// A compact grouped surface for the menu bar panel, like a Control Center module. It's drawn from the text
/// colour at low opacity, so it reads on the panel's translucent background in light and dark mode alike.
/// A tint marks a state: red while recording, orange or yellow when something needs attention.
struct Module<Content: View>: View {
    var tint: Color?
    var spacing: CGFloat = Theme.Spacing.sm
    @ViewBuilder var content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.md + 1, style: .continuous)
        VStack(alignment: .leading, spacing: spacing) { content }
            .padding(Theme.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(tint.map { AnyShapeStyle($0.opacity(0.12)) } ?? AnyShapeStyle(.primary.opacity(0.05)), in: shape)
            .overlay(shape.strokeBorder(tint.map { AnyShapeStyle($0.opacity(0.3)) } ?? AnyShapeStyle(.primary.opacity(0.08))))
    }
}

/// One figure with a label underneath, such as "1,240 / words this week".
struct StatTile: View {
    let value: String
    let label: String
    let systemImage: String
    var help: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value)
                .font(.system(.title2, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .foregroundStyle(Theme.brand)
                    .frame(width: 14)
                    .accessibilityHidden(true)
                Text(label)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .font(.caption)
        }
        .padding(Theme.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.cardFill, in: RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous).strokeBorder(Theme.cardBorder))
        .help(help ?? "")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label): \(value)")
    }
}

// MARK: - Keys

/// A keyboard key, such as ⌥ or Space, drawn as a key cap.
struct KeyCap: View {
    let label: Text

    init(_ text: String) { label = Text(text) }
    init(label: Text) { self.label = label }

    var body: some View {
        label
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(.primary)
            .padding(.horizontal, 6)
            .frame(minWidth: 22, minHeight: 20)
            .background(Theme.keyFill, in: RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous).strokeBorder(Theme.cardBorder))
    }
}

/// The keys of a shortcut label such as "⌃⌥ Space", one cap each.
struct ShortcutKeys: View {
    let label: String

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(Self.keys(in: label).enumerated()), id: \.offset) { KeyCap($0.element) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.spoken(label))
    }

    /// "⌃⌥ Space" → ["⌃", "⌥", "Space"]; a label without modifiers, like "F5", is one key.
    static func keys(in label: String) -> [String] {
        let parts = label.split(separator: " ", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return [label] }
        return parts[0].map(String.init) + [parts[1]]
    }

    private static let names: [String: String] = ["⌃": "Control", "⌥": "Option", "⌘": "Command", "⇧": "Shift"]

    static func spoken(_ label: String) -> String {
        keys(in: label).map { names[$0] ?? $0 }.joined(separator: " ")
    }
}

/// The Fn (globe) key.
struct FnKey: View {
    var body: some View {
        KeyCap(label: Text("fn \(Image(systemName: "globe"))"))
            .accessibilityLabel("Fn")
    }
}

// MARK: - Buttons

/// Copies text, then briefly confirms with a checkmark.
struct CopyButton: View {
    let text: String
    var title = "Copy"
    @State private var copiedAt: Date?

    var body: some View {
        Button {
            TextInserter.copy(text)
            withAnimation(Theme.Motion.quick) { copiedAt = .now }
        } label: {
            Label(copiedAt == nil ? title : "Copied", systemImage: copiedAt == nil ? "doc.on.doc" : "checkmark")
                .contentTransition(.symbolEffect(.replace))
        }
        .help("Copy to the clipboard")
        .task(id: copiedAt) {
            guard copiedAt != nil else { return }
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            withAnimation(Theme.Motion.quick) { copiedAt = nil }
        }
    }
}

/// A filled button in the brand gradient, or the recording red, with hover and press feedback.
struct FilledButtonStyle: ButtonStyle {
    var recording = false

    func makeBody(configuration: Configuration) -> some View {
        FilledButton(configuration: configuration, recording: recording)
    }

    private struct FilledButton: View {
        let configuration: Configuration
        let recording: Bool
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
            configuration.label
                .font(.body.weight(.semibold))
                .foregroundStyle(isEnabled ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
                .frame(maxWidth: .infinity, minHeight: 34)
                .background(isEnabled ? AnyShapeStyle(recording ? Theme.recording : Theme.brand) : AnyShapeStyle(.quaternary), in: shape)
                .overlay(shape.fill(.white.opacity(hovering && isEnabled && !configuration.isPressed ? 0.10 : 0)))
                .overlay(shape.fill(.black.opacity(configuration.isPressed ? 0.15 : 0)))
                .contentShape(shape)
                .onHover { hovering = $0 }
                .animation(Theme.Motion.quick, value: hovering)
                .animation(Theme.Motion.quick, value: configuration.isPressed)
        }
    }
}

/// A plain button that gets a soft highlight on hover, for footers and small icon buttons.
struct SubtleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        SubtleButton(configuration: configuration)
    }

    private struct SubtleButton: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
            configuration.label
                .padding(.horizontal, 7)
                .frame(minWidth: 26, minHeight: 26)
                .background(shape.fill(.primary.opacity(configuration.isPressed ? 0.14 : hovering && isEnabled ? 0.07 : 0)))
                .contentShape(shape)
                .opacity(isEnabled ? 1 : 0.4)
                .onHover { hovering = $0 }
                .animation(Theme.Motion.quick, value: hovering)
        }
    }
}
