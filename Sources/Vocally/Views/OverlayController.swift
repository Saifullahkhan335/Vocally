import AppKit
import SwiftUI

/// A small floating pill near the bottom of the screen that shows recording state, and the words as they're
/// heard, without stealing focus from the app being dictated into.
@MainActor
final class OverlayController {
    /// Room around the pill for its shadow. Above it, the panel leaves space for the pill to grow into.
    private static let margin: CGFloat = 24
    private static let panelSize = NSSize(width: OverlayView.wideWidth + 2 * margin, height: 180)

    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?
    /// While the pill is up, lets the panel take clicks only when the pointer is over the pill.
    private var mouseTimer: Timer?
    private var message: String? {
        didSet { model.message = message }
    }
    private let model = OverlayModel()
    private unowned let controller: DictationController

    init(controller: DictationController) {
        self.controller = controller
    }

    func show() {
        // Recording takes over the pill from any message still on screen.
        hideWork?.cancel()
        message = nil
        present()
    }

    private func present() {
        let panel = panel ?? makePanel()
        self.panel = panel
        position(panel)
        panel.ignoresMouseEvents = true
        panel.orderFrontRegardless()
        mouseTimer?.invalidate()
        mouseTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateMouseEvents() }
        }
    }

    /// The panel is larger than the pill, and its transparent part would otherwise catch clicks meant for
    /// the app underneath.
    private func updateMouseEvents() {
        guard let panel, let host = panel.contentView else { return }
        let pill = panel.convertToScreen(host.convert(model.pillFrame, to: nil))
        let over = pill.contains(NSEvent.mouseLocation)
        if panel.ignoresMouseEvents == over { panel.ignoresMouseEvents = !over }
    }

    func hide() {
        hideWork?.cancel()
        mouseTimer?.invalidate()
        mouseTimer = nil
        message = nil
        panel?.orderOut(nil)
    }

    /// Briefly shows a message in the pill, e.g. when the transcript couldn't be pasted.
    func flash(_ text: String, for seconds: TimeInterval = 4) {
        hideWork?.cancel()
        message = text
        present()
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: Self.panelSize),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // The pill changes size inside the panel, so it draws its own shadow to match.
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let host = ClickThroughHostingView(rootView: OverlayView()
            .environmentObject(controller)
            .environmentObject(model)
            .padding(Self.margin)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom))
        host.sizingOptions = []
        panel.contentView = host
        return panel
    }

    private func position(_ panel: NSPanel) {
        guard let screen = NSScreen.main else { return }
        let frame = screen.visibleFrame
        let size = panel.frame.size
        // The pill's bottom edge stays 80 pt above the bottom of the screen, and it grows upwards from there.
        panel.setFrameOrigin(NSPoint(x: frame.midX - size.width / 2, y: frame.minY + 80 - Self.margin))
    }
}

@MainActor
private final class OverlayModel: ObservableObject {
    @Published var message: String?
    /// Where the pill is in the panel's content view, which the mouse handling reads.
    var pillFrame: CGRect = .zero
}

private struct OverlayView: View {
    static let wideWidth: CGFloat = 400

    @EnvironmentObject var controller: DictationController
    @EnvironmentObject var model: OverlayModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The words heard so far, unless there's a message to show instead.
    private var words: String { model.message == nil ? controller.liveText : "" }

    var body: some View {
        content
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 18)
            .padding(.vertical, words.isEmpty ? 0 : 14)
            .frame(width: width, height: words.isEmpty ? height : nil, alignment: words.isEmpty ? .center : .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: cornerRadius))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(.white.opacity(0.15)))
            .shadow(color: .black.opacity(0.25), radius: 10, y: 3)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.pillFrame = $0 }
    }

    @ViewBuilder
    private var content: some View {
        if let message = model.message {
            HStack(spacing: 10) {
                Image(systemName: "doc.on.clipboard").foregroundStyle(.orange)
                Text(message).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    if controller.phase == .transcribing {
                        ProgressView().controlSize(.small)
                        Text("Transcribing…")
                    } else {
                        Image(systemName: "mic.fill")
                            .foregroundStyle(Theme.recordingTint)
                            .symbolEffect(.pulse, isActive: !reduceMotion)
                        LevelBars(level: controller.level)
                        Text("Listening")
                    }
                    Spacer(minLength: 0)
                    CancelButton { controller.cancel() }
                }
                .frame(height: 22)
                if !words.isEmpty {
                    LiveWords(text: words)
                }
            }
        }
    }

    private var width: CGFloat { model.message != nil ? 380 : words.isEmpty ? 220 : Self.wideWidth }
    private var height: CGFloat { model.message != nil ? 72 : 52 }
    private var cornerRadius: CGFloat { words.isEmpty ? 26 : 18 }
}

/// Discards the dictation; Esc does the same.
private struct CancelButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(hovering ? .primary : .secondary)
                .frame(width: 22, height: 22)
                .background(.primary.opacity(hovering ? 0.15 : 0.08), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Cancel (Esc)")
        .accessibilityLabel("Cancel dictation")
    }
}

/// Lets the first click on the pill press its button, even though the panel never becomes key.
private final class ClickThroughHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The words heard so far, newest at the bottom. Once they fill three lines, older ones scroll out of view.
private struct LiveWords: View {
    let text: String

    var body: some View {
        BottomLines {
            Text(Self.tail(of: text))
            Text(verbatim: "1\n2\n3").hidden()
        }
        .font(.system(size: 13))
        .contentTransition(.identity)
        .clipped()
    }

    /// The end of a long text from a word boundary on, still more than fits.
    private static func tail(of text: String) -> String {
        guard text.count > 300 else { return text }
        let tail = text.suffix(300)
        guard let space = tail.firstIndex(where: \.isWhitespace) else { return String(tail) }
        return String(tail[tail.index(after: space)...])
    }
}

/// Lays out its first subview in full but is no taller than its second, hidden one, and shows the bottom of the
/// first: a text that keeps growing stays on its newest lines.
private struct BottomLines: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let full = subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        let limit = subviews[1].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: full.width, height: min(full.height, limit.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let unlimited = ProposedViewSize(width: proposal.width, height: nil)
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.maxY), anchor: .bottomLeading, proposal: unlimited)
        subviews[1].place(at: bounds.origin, proposal: unlimited)
    }
}

struct LevelBars: View {
    var level: Float
    private let weights: [Float] = [0.5, 0.8, 1.0, 0.7, 0.45]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(weights.indices, id: \.self) { i in
                Capsule()
                    .fill(Theme.brand)
                    .frame(width: 3, height: CGFloat(4 + 18 * min(1, level * weights[i] * 1.4)))
            }
        }
        .frame(height: 22)
        .animation(.easeOut(duration: 0.08), value: level)
    }
}
