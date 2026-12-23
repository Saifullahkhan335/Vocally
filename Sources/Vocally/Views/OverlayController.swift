import AppKit
import Combine
import os
import SwiftUI

private let log = Logger(subsystem: "com.saifullahkhan.vocally", category: "overlay")

/// A small floating pill, near the bottom of the screen unless it was dragged elsewhere, that shows recording state, with the words as they're heard
/// in a card above it, without stealing focus from the app being dictated into. It's on the screen the pointer is on.
@MainActor
final class OverlayController {
    /// Room around the pill and the card for their shadows. Above the pill, the panel leaves space for the card.
    static let margin: CGFloat = 28
    /// How far the pill sits above the bottom of the screen, or the top of the Dock: low, so it covers as little
    /// as possible of what's being written.
    static let bottomGap: CGFloat = 12
    /// Room for the card at the largest pill size.
    static let contentWidth: CGFloat = OverlayView.cardWidth * 1.2
    private static let panelSize = NSSize(width: contentWidth + 2 * margin, height: 290)
    /// Dropped this close to one of the places along the bottom, the pill goes exactly there.
    private static let snapDistance: CGFloat = 8
    /// The pill springs up into place; leaving is quicker than arriving, so it gets out of the way.
    private static let entrance = Animation.spring(duration: 0.32, bounce: 0.18)
    private static let exitDuration: TimeInterval = 0.18
    /// How long the pill may stay out of sight during a dictation before it's brought to the front again. Switching
    /// Spaces hides it for about half a second, and that sorts itself out.
    private static let hiddenGrace: TimeInterval = 1

    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?
    /// Takes the panel off the screen once the pill has faded out.
    private var removeWork: DispatchWorkItem?
    /// While the pill is up, moves it to whichever screen the pointer goes to, and lets the panel take clicks
    /// only when the pointer is over the pill or the card.
    private var mouseTimer: Timer?
    /// Whether the pointer is over the pill or the card; a message stays up while it is.
    private var pointerInside = false
    private var isPresented = false
    /// Set while recording, transcribing or showing a message; otherwise the pill is idle, if it's shown at all.
    private var active = false
    /// Where the pointer and the panel were when a drag of the pill began.
    private var dragStart: (mouse: NSPoint, origin: NSPoint)?
    /// When the pill, though it's up, was first found out of sight: covered by something, or not on the screen at
    /// all. Nil while it can be seen.
    private var hiddenSince: TimeInterval?
    /// Whether it has been brought to the front since it went out of sight.
    private var broughtBack = false
    private let model = OverlayModel()
    private var subscriptions: Set<AnyCancellable> = []
    private unowned let controller: DictationController

    init(controller: DictationController) {
        self.controller = controller
        controller.live.$level
            .sink { [weak self] level in
                MainActor.assumeIsolated {
                    self?.model.levels.add(level)
                    self?.model.hear(level)
                }
            }
            .store(in: &subscriptions)
        controller.live.$text
            .sink { [weak self] text in MainActor.assumeIsolated { self?.model.words = text } }
            .store(in: &subscriptions)
        controller.$phase
            .sink { [weak self] phase in MainActor.assumeIsolated { self?.model.follow(phase) } }
            .store(in: &subscriptions)
        model.dragChanged = { [weak self] in self?.dragChanged() }
        model.dragEnded = { [weak self] in self?.dragEnded() }
        // On a switch to another Space, such as another app's full screen, the pill is brought to the front there.
        _ = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.bringToFront() }
        }
    }

    /// The idle pill is up between dictations when the user asked for it and hasn't hidden it for a while.
    private var idleWanted: Bool {
        controller.showOverlay && controller.alwaysShowPill && !controller.pillSnoozed
    }

    /// Shows or takes away the idle pill after a setting changed. A dictation or message on screen is left alone;
    /// it goes to the idle pill, or away, when it's over.
    func refreshIdle() {
        panel?.sharingType = controller.hideFromScreenCapture ? .none : .readOnly
        guard !active else { return }
        if idleWanted {
            if !model.idle { withAnimation(OverlayView.morph) { model.idle = true } }
            present()
        } else if isPresented {
            dismiss()
        }
    }

    /// Builds the panel ahead of time, so the first dictation's pill doesn't wait for it.
    func prepare() {
        if panel == nil { panel = makePanel() }
    }

    func show() {
        // Recording takes over the pill from any message still on screen.
        hideWork?.cancel()
        model.message = nil
        model.done = nil
        model.startRecording()
        active = true
        withAnimation(OverlayView.morph) { model.idle = false }
        present()
    }

    private func present() {
        removeWork?.cancel()
        let panel = panel ?? makePanel()
        self.panel = panel
        position(panel)
        isPresented = true
        hiddenSince = nil
        broughtBack = false
        if panel.isVisible {
            // Still brought to the front: another app's window may have come up over it since it was shown.
            panel.orderFrontRegardless()
            withAnimation(Self.entrance) { model.isShown = true }
        } else {
            panel.ignoresMouseEvents = true
            panel.orderFrontRegardless()
            // Let the panel draw the pill hidden first, so that it animates in.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isPresented else { return }
                withAnimation(Self.entrance) { self.model.isShown = true }
            }
        }
        guard mouseTimer == nil else { return }
        mouseTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel else { return }
                // In case the end of a drag never arrived.
                if self.dragStart != nil, NSEvent.pressedMouseButtons & 1 == 0 { self.dragEnded() }
                self.position(panel)
                self.updateMouseEvents()
                self.keepInSight(panel)
            }
        }
    }

    /// Brings the pill, if it's up, to the front of the Space now on screen.
    private func bringToFront() {
        guard isPresented, let panel else { return }
        position(panel)
        panel.orderFrontRegardless()
    }

    /// Keeps the pill in sight while it's up. If something takes it off the screen, it's put straight back. During a
    /// dictation, if it stays out of sight (behind another window, say), it's brought to the front again, and what
    /// was in the way is logged.
    private func keepInSight(_ panel: NSPanel) {
        guard isPresented else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard panel.isVisible else {
            if hiddenSince == nil {
                hiddenSince = now
                log.notice("The pill was taken off the screen; putting it back")
            }
            panel.orderFrontRegardless()
            return
        }
        if panel.occlusionState.contains(.visible) || !active {
            if let since = hiddenSince, broughtBack {
                log.notice("The pill can be seen again \(now - since, format: .fixed(precision: 1)) s after it went out of sight")
            }
            hiddenSince = nil
            broughtBack = false
            return
        }
        guard let since = hiddenSince else {
            hiddenSince = now
            return
        }
        guard !broughtBack, now - since >= Self.hiddenGrace else { return }
        broughtBack = true
        log.notice("The pill has been out of sight for \(now - since, format: .fixed(precision: 1)) s; bringing it to the front. \(Self.surroundings(of: panel), privacy: .public)")
        panel.orderFrontRegardless()
    }

    /// For the log: what might be keeping the pill out of sight.
    private static func surroundings(of panel: NSPanel) -> String {
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none"
        // Dozens during Mission Control or a Space switch.
        let onScreen = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]])?.count ?? 0
        let above = (CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow], CGWindowID(panel.windowNumber)) as? [[String: Any]]) ?? []
        // Window bounds here are measured down from the top of the main screen.
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let frame = panel.frame
        let area = CGRect(x: frame.minX, y: top - frame.maxY, width: frame.width, height: frame.height)
        let covering = above.compactMap { window -> String? in
            guard let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary), rect.intersects(area) else { return nil }
            return "\(window[kCGWindowOwnerName as String] as? String ?? "?") (level \(window[kCGWindowLayer as String] as? Int ?? 0))"
        }
        return "Front app: \(front). Screen: \(panel.screen?.localizedName ?? "none"), on this Space: \(panel.isOnActiveSpace). "
            + "\(onScreen) windows on screen. Over the pill: \(covering.isEmpty ? "nothing" : covering.joined(separator: ", "))."
    }

    /// The panel is larger than the pill and the card, and its transparent part would otherwise catch clicks meant
    /// for the app underneath.
    private func updateMouseEvents() {
        // At the edge of the screen the pointer can leave the pill behind; the drag still needs its events.
        guard dragStart == nil, let panel, let host = panel.contentView else { return }
        let pointer = NSEvent.mouseLocation
        pointerInside = ([model.pillFrame] + model.cardFrames.values).contains { frame in
            !frame.isEmpty && panel.convertToScreen(host.convert(frame, to: nil)).contains(pointer)
        }
        if panel.ignoresMouseEvents == pointerInside { panel.ignoresMouseEvents = !pointerInside }
    }

    /// After the words were pasted or copied: a moment of confirmation in the pill, then back to the idle pill or away.
    func finish(words: Int, pasted: Bool) {
        guard isPresented else { return hide() }
        // A message already up, such as the paste going wrong, says more; it goes away on its own timer.
        guard model.message == nil else { return }
        hideWork?.cancel()
        withAnimation(OverlayView.morph) { model.done = Completion(words: words, pasted: pasted) }
        hide(after: 1.1)
    }

    /// Ends a dictation or a message: back to the idle pill, or off the screen.
    func hide() {
        hideWork?.cancel()
        active = false
        if idleWanted {
            withAnimation(OverlayView.morph) {
                model.message = nil
                model.done = nil
                model.idle = true
            }
            present()
        } else {
            dismiss()
        }
    }

    private func dismiss() {
        hideWork?.cancel()
        mouseTimer?.invalidate()
        mouseTimer = nil
        pointerInside = false
        isPresented = false
        hiddenSince = nil
        broughtBack = false
        // A drag can't outlast the pill. One whose end never arrived would otherwise keep the pill where it was left,
        // e.g. on a screen that's since been disconnected.
        dragStart = nil
        guard let panel, panel.isVisible else { return }
        panel.ignoresMouseEvents = true
        withAnimation(.easeIn(duration: Self.exitDuration)) { model.isShown = false }
        removeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isPresented else { return }
            panel.orderOut(nil)
            // Only now, so a message doesn't turn back into the recording controls while it fades out.
            self.model.message = nil
            self.model.done = nil
            self.model.idle = false
        }
        removeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.exitDuration, execute: work)
    }

    /// Briefly shows a message in the pill, e.g. when the transcript couldn't be pasted. Its icon follows the app's
    /// state unless `symbol` names one. It stays up while the pointer is over it, so it can be read to the end.
    func flash(_ text: String, symbol: String? = nil, for seconds: TimeInterval? = nil) {
        hideWork?.cancel()
        model.done = nil
        model.message = Notice(text, symbol: symbol, phase: controller.phase)
        active = true
        withAnimation(OverlayView.morph) { model.idle = false }
        present()
        hide(after: seconds ?? Notice.readingTime(of: text))
    }

    private func hide(after seconds: TimeInterval) {
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.pointerInside { self.hide(after: 1) } else { self.hide() }
        }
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
        panel.isFloatingPanel = true
        // Full-screen apps cover windows at lower levels, the status bar's included. Other apps' always-on-top
        // windows go up to the screen saver's level (the Claude app keeps a full-screen one there), and at the same
        // level whichever came up last is on top, so the pill goes on the next level up, the one for accessibility
        // tools. Only the lock screen and the pointer are above it.
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.assistiveTechHighWindow)))
        // Stays up when Vocally goes to the background, e.g. right after dictation is started from the menu bar,
        // and when Vocally is hidden along with other apps.
        panel.hidesOnDeactivate = false
        panel.canHide = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // The pill and the card change size inside the panel, so they draw their own shadows to match.
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.sharingType = controller.hideFromScreenCapture ? .none : .readOnly
        // On every Space, other apps' full-screen ones included. Those also need Vocally to be a menu bar app
        // (LSUIElement in Info.plist): macOS doesn't put an app with a Dock icon above another app's full screen.
        panel.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .stationary]
        let host = ClickThroughHostingView(rootView: OverlayView()
            .environmentObject(controller)
            .environmentObject(model))
        host.sizingOptions = []
        panel.contentView = host
        return panel
    }

    /// Puts the pill on the screen the pointer is on, the one the user is working on: click on another screen
    /// while speaking and the pill moves there. It doesn't follow the pointer around within a screen.
    /// (`NSScreen.main` isn't reliably that screen for an app in the background.)
    private func position(_ panel: NSPanel) {
        guard dragStart == nil, let frame = pointerScreen?.visibleFrame else { return }
        let size = panel.frame.size
        let spot = controller.pillSpot
        // `OverlayView` places the pill the same fraction of the way across the panel as the panel is across the
        // screen. So the pill and the card stay on the screen at any width, and grow away from a nearby edge.
        let x = frame.minX + spot.x * (frame.width - size.width)
        // The edge of the pill that stays put as its height changes: the bottom one, or the top one in the upper half
        // of the screen, where the card grows downwards below the pill.
        let edge = frame.minY + Self.bottomGap + spot.y * (frame.height - 2 * Self.bottomGap)
        let y = spot.isUpper ? edge + Self.bottomGap - size.height : edge - Self.bottomGap
        let origin = NSPoint(x: x.rounded(), y: y.rounded())
        if panel.frame.origin != origin { panel.setFrameOrigin(origin) }
    }

    private var pointerScreen: NSScreen? {
        let pointer = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { NSMouseInRect(pointer, $0.frame, false) }) ?? NSScreen.main
    }

    /// The pill follows the pointer while it's dragged, onto other screens too, but not off the edge of one.
    private func dragChanged() {
        guard isPresented, let panel, let area = pillArea else { return }
        let mouse = NSEvent.mouseLocation
        if dragStart == nil { dragStart = (mouse, panel.frame.origin) }
        guard let start = dragStart, let pill = pillOnScreen else { return }
        var origin = NSPoint(x: start.origin.x + mouse.x - start.mouse.x, y: start.origin.y + mouse.y - start.mouse.y)
        // Where the pill is within the panel, to keep the pill itself, not the panel, inside the area.
        let inset = NSPoint(x: pill.minX - panel.frame.minX, y: pill.minY - panel.frame.minY)
        origin.x = min(max(origin.x + inset.x, area.minX), area.maxX - pill.width) - inset.x
        origin.y = min(max(origin.y + inset.y, area.minY), area.maxY - pill.height) - inset.y
        panel.setFrameOrigin(origin)
    }

    /// Dropped, the pill stays where it is, for later dictations too.
    private func dragEnded() {
        guard dragStart != nil else { return }
        dragStart = nil
        guard let panel, let pill = pillOnScreen, let area = pillArea else { return }
        let room = area.width - pill.width
        let left = pill.minX - area.minX
        let preset = PillPosition.presets.first { abs(left - ($0.spot?.x ?? 0) * room) <= Self.snapDistance }
        if let preset, pill.minY - area.minY <= Self.snapDistance {
            controller.pillPosition = preset
        } else {
            let edge = pill.midY > area.midY ? pill.maxY : pill.minY
            controller.placePill(at: PillSpot(x: left / room, y: (edge - area.minY) / area.height))
        }
        // The pill's place in the panel changes along with the panel's on the screen; drawn first, so it doesn't jump.
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        position(panel)
    }

    private var pillOnScreen: NSRect? {
        guard let panel, let host = panel.contentView, !model.pillFrame.isEmpty else { return nil }
        return panel.convertToScreen(host.convert(model.pillFrame, to: nil))
    }

    /// Where on the pointer's screen the pill can go.
    private var pillArea: NSRect? {
        pointerScreen?.visibleFrame.insetBy(dx: Self.margin, dy: Self.bottomGap)
    }
}

@MainActor
private final class OverlayModel: ObservableObject {
    /// Shown in the pill in place of the recording controls.
    @Published var message: Notice?
    /// Set for a moment once the words are in, to confirm they were pasted or copied.
    @Published var done: Completion?
    /// The pill fades and grows in when it's shown, and fades out before the panel goes.
    @Published var isShown = false
    /// The small pill shown between dictations, when it's always on.
    @Published var idle = false
    var dragChanged: () -> Void = {}
    var dragEnded: () -> Void = {}
    /// Set while the transcript is being made. It stays set as the pill fades out afterwards, so the pill doesn't
    /// switch back to listening on its way out.
    @Published private(set) var transcribing = false
    /// The words heard so far.
    @Published var words = ""
    @Published private(set) var startedAt = Date()
    /// Set when nothing at all has come from the microphone a few seconds into a recording: a muted or wrong input.
    @Published private(set) var noSound = false
    let levels = LevelHistory()
    /// Whether this recording has heard anything louder than a dead input.
    private var heardSound = false
    private var silenceCheck: DispatchWorkItem?
    /// Just above nothing at all. Even a quiet room gives more (the level is RMS × 12, and room noise is around
    /// 0.001–0.003 RMS); a muted microphone, or one that sends nothing, gives zeros. So a pause before speaking
    /// doesn't set it off.
    private static let soundLevel: Float = 0.006
    private static let silenceDelay: TimeInterval = 4
    /// Where the pill and the card are in the panel's content view, which the mouse handling reads.
    var pillFrame: CGRect = .zero
    var cardFrames: [UUID: CGRect] = [:]

    func startRecording() {
        startedAt = Date()
        transcribing = false
        levels.reset()
        heardSound = false
        noSound = false
        silenceCheck?.cancel()
        // Checked on a timer, not as levels come in: an input that sends nothing at all sends no levels either.
        let check = DispatchWorkItem { [weak self] in
            guard let self, !self.heardSound, !self.transcribing else { return }
            withAnimation(OverlayView.morph) { self.noSound = true }
            AccessibilityNotification.Announcement("Vocally can't hear your microphone").post()
        }
        silenceCheck = check
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.silenceDelay, execute: check)
    }

    func hear(_ level: Float) {
        guard !heardSound, level >= Self.soundLevel else { return }
        heardSound = true
        silenceCheck?.cancel()
        if noSound { withAnimation(OverlayView.morph) { noSound = false } }
    }

    func follow(_ phase: DictationController.Phase) {
        switch phase {
        case .recording: transcribing = false
        case .transcribing:
            transcribing = true
            silenceCheck?.cancel()
            noSound = false
        default: break
        }
    }
}

/// The input levels for the waveform, oldest first. A new one comes in ten times a second, so they're kept apart from
/// `OverlayModel`: each one only redraws the waveform.
@MainActor
private final class LevelHistory: ObservableObject {
    @Published private(set) var samples: [LevelSample] = []
    /// How long the newest level took to come in, so the waveform slides along at the pace they arrive.
    private(set) var interval: TimeInterval = 0.1
    private var lastAdded: TimeInterval?
    private var nextID = 0

    init() { reset() }

    func reset() {
        let first = nextID
        nextID += Waveform.count
        samples = (first..<nextID).map { LevelSample(id: $0, level: 0) }
        lastAdded = nil
    }

    func add(_ level: Float) {
        let now = ProcessInfo.processInfo.systemUptime
        if let lastAdded { interval = min(max(now - lastAdded, 0.05), 0.25) }
        lastAdded = now
        samples.removeFirst()
        samples.append(LevelSample(id: nextID, level: level))
        nextID += 1
    }
}

private struct LevelSample: Identifiable {
    let id: Int
    let level: Float
}

/// What the pill confirms at the end of a dictation.
private struct Completion: Equatable {
    let words: Int
    let pasted: Bool
}

/// A message shown in the pill, with an icon for what kind of message it is.
private struct Notice: Equatable {
    enum Tone { case info, waiting, warning }

    let text: String
    let symbol: String
    let tone: Tone

    /// A problem gets a warning sign and waiting for the model an hourglass. Other messages are mostly about the
    /// clipboard, unless `symbol` says otherwise.
    init(_ text: String, symbol: String?, phase: DictationController.Phase) {
        self.text = text
        switch phase {
        case .failed:
            tone = .warning
            self.symbol = symbol ?? "exclamationmark.triangle.fill"
        case .idle, .loadingModel:
            tone = .waiting
            self.symbol = symbol ?? "hourglass"
        default:
            tone = .info
            self.symbol = symbol ?? "doc.on.clipboard"
        }
    }

    /// Long enough to read the message, at about four words a second after a moment to notice it.
    static func readingTime(of text: String) -> TimeInterval {
        max(3, 1.5 + Double(text.split(separator: " ").count) / 4)
    }
}

private struct OverlayView: View {
    static let cardWidth: CGFloat = 320
    static let pillWidth: CGFloat = 176
    static let pillHeight: CGFloat = 32
    /// The badge at the start of the pill (the red microphone, or the spinner while transcribing), centred in the
    /// pill's rounded end.
    static let badgeSize: CGFloat = 22
    static let morph = Animation.spring(duration: 0.3, bounce: 0.1)
    static let cardRadius: CGFloat = 18
    static let idleWidth: CGFloat = 48
    static let idleHeight: CGFloat = 22
    /// The brand colours lifted for the dark surface, so the waveform and the spinner glow instead of sinking in.
    static let brandBright = LinearGradient(colors: [Color(red: 0.70, green: 0.60, blue: 1.0), Color(red: 0.40, green: 0.76, blue: 1.0)],
                                            startPoint: .leading, endPoint: .trailing)

    @EnvironmentObject var controller: DictationController
    @EnvironmentObject var model: OverlayModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The words heard so far, unless there's a message to show instead.
    private var words: String {
        model.message == nil && model.done == nil && !model.idle && controller.livePreview ? model.words : ""
    }

    private var spot: PillSpot { controller.pillSpot }

    /// The point of the pill and the card that stays put as they change size.
    private var anchor: UnitPoint { UnitPoint(x: spot.x, y: spot.isUpper ? 0 : 1) }

    var body: some View {
        // The pill and the card line up as far along their widths as the pill is across the screen: at their left
        // edges on the left, at their middles in the middle.
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            if !spot.isUpper { card }
            pill
                .alignmentGuide(.leading) { [x = spot.x] in $0.width * x }
            if spot.isUpper { card }
        }
        .animation(Self.morph, value: model.transcribing)
        .animation(Self.morph, value: model.noSound)
        .scaleEffect(controller.pillSize.scale, anchor: anchor)
        .opacity(model.isShown ? controller.pillOpacity : 0)
        .scaleEffect(model.isShown || reduceMotion ? 1 : 0.9, anchor: anchor)
        .offset(y: model.isShown || reduceMotion ? 0 : spot.isUpper ? -8 : 8)
        .alignmentGuide(.leading) { [x = spot.x, width = OverlayController.contentWidth] in ($0.width - width) * x }
        .frame(width: OverlayController.contentWidth, alignment: .leading)
        .padding(spot.isUpper ? .top : .bottom, OverlayController.bottomGap)
        .padding(spot.isUpper ? .bottom : .top, OverlayController.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: spot.isUpper ? .top : .bottom)
        // A dark island in light and dark mode alike: it reads the same over any app, however bright or colourful.
        .environment(\.colorScheme, .dark)
    }

    /// The live words, or the hint about the microphone, next to the pill.
    @ViewBuilder
    private var card: some View {
        if showsSilenceHint {
            silenceHint
                .alignmentGuide(.leading) { [x = spot.x] in $0.width * x }
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96, anchor: anchor)))
        } else if !words.isEmpty {
            caption
                .alignmentGuide(.leading) { [x = spot.x] in $0.width * x }
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96, anchor: anchor)))
        }
    }

    private var showsSilenceHint: Bool {
        model.noSound && model.message == nil && model.done == nil && !model.idle && !model.transcribing
    }

    /// Nothing is coming from the microphone: said in the card's place, so it's seen while there's time to fix it.
    private var silenceHint: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: "mic.slash.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Vocally can't hear you")
                    .font(.system(size: 13, weight: .semibold))
                Text("Check that your microphone isn't muted, or pick another input in System Settings → Sound.")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.72))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(width: Self.cardWidth, alignment: .leading)
        .hudSurface(RoundedRectangle(cornerRadius: Self.cardRadius, style: .continuous))
        .modifier(CardFrameReader())
        .accessibilityElement(children: .combine)
    }

    /// The words as they're heard. They dim while the final transcript is being made.
    private var caption: some View {
        LiveWords(text: words)
            .foregroundStyle(.white.opacity(model.transcribing ? 0.55 : 0.95))
            .padding(.horizontal, 16)
            .padding(.top, 13 - LiveWords.fade)
            .padding(.bottom, 13)
            .frame(width: Self.cardWidth, alignment: .leading)
            .hudSurface(RoundedRectangle(cornerRadius: Self.cardRadius, style: .continuous))
            .modifier(CardFrameReader())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(words)
    }

    private var pill: some View {
        ZStack {
            if let message = model.message {
                NoticeView(notice: message)
            } else if model.idle {
                IdlePill()
            } else if let done = model.done {
                doneStatus(done)
            } else if model.transcribing {
                transcribingStatus
            } else {
                listeningControls
            }
        }
        .hudSurface(RoundedRectangle(cornerRadius: Self.pillHeight / 2, style: .continuous))
        .animation(Self.morph, value: model.message)
        .animation(Self.morph, value: model.idle)
        .animation(Self.morph, value: model.done)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.pillFrame = $0 }
        // Drag it anywhere on the screen, by its buttons too (the idle pill is all button), which a plain gesture
        // would leave out. A few points of slack leave clicks to the buttons.
        .highPriorityGesture(DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { _ in model.dragChanged() }
            .onEnded { _ in model.dragEnded() })
        .contextMenu {
            if controller.alwaysShowPill {
                Button("Hide for 1 Hour") { controller.snoozePill(for: 3600) }
                Divider()
            }
            ForEach(PillPosition.presets) { position in
                Toggle("Move to \(position.label)", isOn: Binding(get: { controller.pillPosition == position },
                                                                   set: { _ in controller.pillPosition = position }))
            }
        }
    }

    private var listeningControls: some View {
        HStack(spacing: 6) {
            FinishButton(history: model.levels) { controller.stopRecording() }
            Waveform(history: model.levels)
            Text(model.startedAt, style: .timer)
                .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(.white.opacity(0.85))
                .accessibilityLabel(Text("Recording time \(Text(model.startedAt, style: .timer))"))
                // A new timer for each recording; one carried over ticks on the old one's schedule, up to a second late.
                .id(model.startedAt)
            CancelButton { controller.cancel() }
        }
        .frame(width: Self.pillWidth, height: Self.pillHeight)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Listening")
    }

    private var transcribingStatus: some View {
        HStack(spacing: 6) {
            Spinner()
                .frame(width: Self.pillHeight, height: Self.pillHeight)
            Text("Transcribing…")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.9))
            Spacer(minLength: 0)
            CancelButton { controller.cancel() }
        }
        .frame(width: Self.pillWidth, height: Self.pillHeight)
        .accessibilityElement(children: .contain)
    }

    /// The words are in: a green tick, and whether they were pasted or copied.
    private func doneStatus(_ done: Completion) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark")
                .font(.system(size: 10, weight: .heavy))
                .foregroundStyle(.white)
                .frame(width: Self.badgeSize, height: Self.badgeSize)
                .background(Color(red: 0.20, green: 0.74, blue: 0.42), in: Circle())
                .frame(width: Self.pillHeight, height: Self.pillHeight)
                .transition(.scale(scale: 0.5).combined(with: .opacity))
            Text(done.pasted ? "Pasted" : "Copied")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
            Text(done.words == 1 ? "1 word" : "\(done.words) words")
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.6))
            Spacer(minLength: 0)
        }
        .frame(width: Self.pillWidth, height: Self.pillHeight)
        .accessibilityElement(children: .combine)
    }
}

/// Tells the mouse handling where a card is. Each card has its own entry: when one takes another's place, or the card
/// moves to the pill's other side, the old one can go after the new one has come.
private struct CardFrameReader: ViewModifier {
    @EnvironmentObject var model: OverlayModel
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.cardFrames[id] = $0 }
            .onDisappear { model.cardFrames[id] = nil }
    }
}

private struct NoticeView: View {
    let notice: Notice

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            icon
                .font(.system(size: 13, weight: .semibold))
                .accessibilityHidden(true)
            Text(notice.text)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white.opacity(0.95))
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        // A one-line message is as tall as the pill.
        .padding(.vertical, Theme.Spacing.sm)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var icon: some View {
        let image = Image(systemName: notice.symbol)
        switch notice.tone {
        case .info: image.foregroundStyle(OverlayView.brandBright)
        case .waiting: image.foregroundStyle(.orange)
        case .warning: image.symbolRenderingMode(.multicolor)
        }
    }
}

private extension View {
    /// The frosted surface of the pill and the card, with a fine rim that separates it from what's underneath.
    func hudSurface(_ shape: some InsettableShape) -> some View {
        modifier(HUDSurface(shape: shape))
    }
}

private struct HUDSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content
            .background {
                // Near-black and almost opaque: the words and the waveform keep their contrast over any app,
                // where a frosted material picked up the colours behind it.
                shape.fill(.ultraThickMaterial)
                shape.fill(Color(white: 0.09).opacity(0.9))
                // A faint sheen along the top edge gives it a little depth.
                shape.fill(LinearGradient(colors: [.white.opacity(0.09), .clear], startPoint: .top, endPoint: .center))
            }
            .overlay(shape.strokeBorder(.white.opacity(contrast == .increased ? 0.45 : 0.13), lineWidth: 1))
            .shadow(color: .black.opacity(0.28), radius: 10, y: 4)
    }
}

/// The red recording badge. Clicking it finishes the dictation, as the shortcut does; on hover it shows a stop sign.
private struct FinishButton: View {
    @ObservedObject var history: LevelHistory
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            // A rounded stop square says what a click does: finish, and paste.
            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .fill(.white)
                .frame(width: 8, height: 8)
                .scaleEffect(hovering ? 1.15 : 1)
                .frame(width: OverlayView.badgeSize, height: OverlayView.badgeSize)
                .background {
                    Circle()
                        .fill(Self.disc)
                        .overlay(Circle().fill(.white.opacity(hovering ? 0.15 : 0)))
                        .overlay(Circle().strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
                }
                // A violet glow that swells with your voice.
                .background {
                    Circle()
                        .fill(Theme.brandTint.opacity(0.55))
                        .scaleEffect(reduceMotion ? 1 : 1 + CGFloat(min(level, 1)) * 0.5)
                        .blur(radius: 3.5)
                        .animation(.easeOut(duration: 0.12), value: level)
                }
                .pillEnd()
        }
        .buttonStyle(PillButtonStyle())
        .onHover { hovering = $0 }
        .animation(Theme.Motion.quick, value: hovering)
        .help("Finish and paste")
        .accessibilityLabel("Finish dictation")
    }

    private var level: Float { history.samples.last?.level ?? 0 }

    /// The brand violet to blue, a touch brighter than the window's so it glows on the dark pill.
    private static let disc = LinearGradient(colors: [Color(red: 0.55, green: 0.42, blue: 1.0), Color(red: 0.22, green: 0.55, blue: 1.0)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing)
}

/// A brand-coloured arc turning in a faint ring, in the badge's place while transcribing.
private struct Spinner: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var turning = false

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.12), lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: 0.3)
                .stroke(OverlayView.brandBright, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(turning ? 360 : 0))
                .animation(reduceMotion ? nil : .linear(duration: 0.9).repeatForever(autoreverses: false), value: turning)
        }
        .frame(width: OverlayView.badgeSize - 4, height: OverlayView.badgeSize - 4)
        .onAppear { turning = true }
        .accessibilityLabel("Transcribing")
    }
}

/// Between dictations: a small microphone pill. On hover it shows the shortcut; clicking it starts dictating into the
/// app in front.
private struct IdlePill: View {
    @EnvironmentObject var controller: DictationController
    @State private var hovering = false

    var body: some View {
        Button { controller.startRecording(from: .hotkey) } label: {
            HStack(spacing: 6) {
                Image(systemName: "mic.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(hovering ? AnyShapeStyle(OverlayView.brandBright) : AnyShapeStyle(.white.opacity(0.85)))
                if hovering {
                    Text(controller.hotkey.label)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.85))
                        .fixedSize()
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, hovering ? 12 : 0)
            .frame(minWidth: OverlayView.idleWidth, minHeight: OverlayView.idleHeight)
            .contentShape(Capsule())
        }
        .buttonStyle(PillButtonStyle())
        .onHover { hovering = $0 }
        .animation(OverlayView.morph, value: hovering)
        .help("Click to dictate, or press \(controller.hotkey.label). Drag to move; right-click for more.")
        .accessibilityLabel("Start dictation")
    }
}

/// Discards the dictation; Esc does the same.
private struct CancelButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white.opacity(hovering ? 1 : 0.7))
                .frame(width: 20, height: 20)
                .background(.white.opacity(hovering ? 0.2 : 0.1), in: Circle())
                .pillEnd()
        }
        .buttonStyle(PillButtonStyle())
        .onHover { hovering = $0 }
        .animation(Theme.Motion.quick, value: hovering)
        .help("Cancel (Esc)")
        .accessibilityLabel("Cancel dictation")
    }
}

private extension View {
    /// Centres a button in the pill's rounded end, so it sits evenly inside the curve, and lets the whole end take
    /// the click: a target bigger than the button looks.
    func pillEnd() -> some View {
        frame(width: OverlayView.pillHeight, height: OverlayView.pillHeight)
            .contentShape(Circle())
    }
}

/// Dims and shrinks a little while pressed.
private struct PillButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.75 : 1)
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(Theme.Motion.quick, value: configuration.isPressed)
    }
}

/// Lets the first click on the pill press its button, even though the panel never becomes key.
private final class ClickThroughHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The input level over the last couple of seconds, newest on the right, so it's clear the microphone hears you.
private struct Waveform: View {
    static let count = 18
    @ObservedObject var history: LevelHistory
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        OverlayView.brandBright
            .mask {
                HStack(spacing: 2) {
                    ForEach(history.samples) { sample in
                        Capsule().frame(width: 2, height: Self.height(for: sample.level))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                // Slide along by one bar in the time until the next level comes in.
                .animation(reduceMotion ? nil : .linear(duration: history.interval), value: history.samples.last?.id)
            }
            // Older levels fade out to the left.
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.35)],
                                 startPoint: .leading, endPoint: .trailing))
            .frame(height: 16)
            .accessibilityHidden(true)
    }

    /// Quiet input still shows as a row of dots; speech fills most of the height.
    private static func height(for level: Float) -> CGFloat {
        3 + 13 * CGFloat(min(1, pow(level, 0.75) * 1.15))
    }
}

/// The words heard so far, newest at the bottom. Once they fill five lines, older ones scroll out of view at the
/// top, fading out.
private struct LiveWords: View {
    /// How much of the line above shows as it fades out, once the text is longer than five lines.
    static let fade: CGFloat = 10
    let text: String

    var body: some View {
        BottomLines(extra: Self.fade) {
            Text(Self.tail(of: text))
            Text(verbatim: "1\n2\n3\n4\n5").hidden()
        }
        .font(.system(size: 13))
        .lineSpacing(4)
        .contentTransition(.identity)
        .mask {
            VStack(spacing: 0) {
                // Just a hint of the line above, so it doesn't compete with the five below.
                LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black.opacity(0.25), location: 0.6),
                                       .init(color: .black, location: 1)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: Self.fade)
                Color.black
            }
        }
    }

    /// The end of a long text from a word boundary on, still more than fits.
    private static func tail(of text: String) -> String {
        guard text.count > 400 else { return text }
        let tail = text.suffix(400)
        guard let space = tail.firstIndex(where: \.isWhitespace) else { return String(tail) }
        return String(tail[tail.index(after: space)...])
    }
}

/// Lays out its first subview in full, shows the bottom of it no taller than its second, hidden one, plus `extra`
/// points above: a text that keeps growing stays on its newest lines. The extra room is empty until the text
/// is taller than the limit.
private struct BottomLines: Layout {
    var extra: CGFloat = 0

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let full = subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        let limit = subviews[1].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: full.width, height: min(full.height, limit.height) + extra)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let unlimited = ProposedViewSize(width: proposal.width, height: nil)
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.maxY), anchor: .bottomLeading, proposal: unlimited)
        subviews[1].place(at: bounds.origin, proposal: unlimited)
    }
}
