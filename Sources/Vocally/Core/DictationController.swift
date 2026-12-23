import AppKit
import Carbon.HIToolbox
import os
import SwiftUI

private let log = Logger(subsystem: "com.saifullahkhan.vocally", category: "dictation")

/// What's heard while recording: the input level and the words so far. They change many times a second, so they're
/// kept out of `DictationController`, where every change updates all of Vocally's windows and menus.
@MainActor
final class LiveFeedback: ObservableObject {
    @Published fileprivate(set) var level: Float = 0
    /// The words heard so far while recording, for the floating pill.
    @Published fileprivate(set) var text = ""
}

/// Central app state: wires the hotkey, recorder, transcriber, history and text insertion together.
@MainActor
final class DictationController: ObservableObject {
    enum Phase: Equatable {
        case idle
        case loadingModel(Double)
        case ready
        case recording
        case transcribing
        case failed(String)

        var isBusy: Bool {
            switch self {
            case .loadingModel, .transcribing: true
            default: false
            }
        }
    }

    /// Where a recording was started from; only hotkey and menu bar dictation paste into other apps.
    enum Origin {
        case hotkey
        case menuBar
        case window
    }

    @Published private(set) var phase: Phase = .idle {
        didSet {
            updateEscapeKey()
            // However the recording ends (stopped, cancelled, failed), what was playing before it starts again.
            if oldValue == .recording, phase != .recording { media.resume() }
        }
    }
    @Published private(set) var lastText: String = ""
    @Published private(set) var lastNotice: String?
    @Published private(set) var micGranted = AudioRecorder.permissionGranted
    @Published private(set) var accessibilityGranted = TextInserter.hasAccessibility
    @Published private(set) var downloadedModels: Set<String> = []

    private static let defaults = UserDefaults.standard

    @Published var modelID = defaults.string(forKey: PrefKey.model) ?? WhisperModel.defaultID {
        didSet {
            Self.defaults.set(modelID, forKey: PrefKey.model)
            if oldValue != modelID { Task { await loadModel() } }
        }
    }
    @Published var hotkeyID = defaults.string(forKey: PrefKey.hotkey) ?? HotkeyPreset.defaultID {
        didSet {
            Self.defaults.set(hotkeyID, forKey: PrefKey.hotkey)
            hotkeys.register(HotkeyPreset.named(hotkeyID))
        }
    }
    @Published var hotkeyMode = defaults.string(forKey: PrefKey.hotkeyMode) ?? HotkeyMode.holdToTalk.rawValue {
        didSet { Self.defaults.set(hotkeyMode, forKey: PrefKey.hotkeyMode) }
    }
    @Published var doubleTapFn = defaults.object(forKey: PrefKey.doubleTapFn) as? Bool ?? true {
        didSet {
            Self.defaults.set(doubleTapFn, forKey: PrefKey.doubleTapFn)
            updateFnMonitor(askForAccess: true)
        }
    }
    @Published var languageID = defaults.string(forKey: PrefKey.language) ?? "auto" {
        didSet { Self.defaults.set(languageID, forKey: PrefKey.language) }
    }
    @Published var autoPaste = defaults.object(forKey: PrefKey.autoPaste) as? Bool ?? true {
        didSet { Self.defaults.set(autoPaste, forKey: PrefKey.autoPaste) }
    }
    @Published var restoreClipboard = defaults.object(forKey: PrefKey.restoreClipboard) as? Bool ?? true {
        didSet { Self.defaults.set(restoreClipboard, forKey: PrefKey.restoreClipboard) }
    }
    @Published var playSounds = defaults.object(forKey: PrefKey.playSounds) as? Bool ?? true {
        didSet { Self.defaults.set(playSounds, forKey: PrefKey.playSounds) }
    }
    @Published var pauseMedia = defaults.object(forKey: PrefKey.pauseMedia) as? Bool ?? true {
        didSet { Self.defaults.set(pauseMedia, forKey: PrefKey.pauseMedia) }
    }
    @Published var showOverlay = defaults.object(forKey: PrefKey.showOverlay) as? Bool ?? true {
        didSet {
            Self.defaults.set(showOverlay, forKey: PrefKey.showOverlay)
            overlay.refreshIdle()
        }
    }
    /// Keeps a small pill on screen between dictations; clicking it starts one.
    @Published var alwaysShowPill = defaults.bool(forKey: PrefKey.alwaysShowPill) {
        didSet {
            Self.defaults.set(alwaysShowPill, forKey: PrefKey.alwaysShowPill)
            overlay.refreshIdle()
        }
    }
    @Published var pillPosition = PillPosition(rawValue: defaults.string(forKey: PrefKey.pillPosition) ?? "") ?? .center {
        didSet { Self.defaults.set(pillPosition.rawValue, forKey: PrefKey.pillPosition) }
    }
    /// Where the pill was last dropped, used while `pillPosition` is `custom`.
    @Published private var customPillSpot = PillSpot(stored: defaults.array(forKey: PrefKey.pillSpot)) ?? PillSpot(x: 0.5, y: 0) {
        didSet { Self.defaults.set(customPillSpot.stored, forKey: PrefKey.pillSpot) }
    }
    var pillSpot: PillSpot { pillPosition.spot ?? customPillSpot }

    /// Keeps the pill where it was dropped.
    func placePill(at spot: PillSpot) {
        customPillSpot = spot
        pillPosition = .custom
    }
    @Published var pillSize = PillSize(rawValue: defaults.string(forKey: PrefKey.pillSize) ?? "") ?? .medium {
        didSet { Self.defaults.set(pillSize.rawValue, forKey: PrefKey.pillSize) }
    }
    @Published var pillOpacity = defaults.object(forKey: PrefKey.pillOpacity) as? Double ?? 1 {
        didSet { Self.defaults.set(pillOpacity, forKey: PrefKey.pillOpacity) }
    }
    /// While set and in the future, the always-on pill is hidden; it still comes up for a dictation.
    @Published private(set) var pillHiddenUntil = defaults.object(forKey: PrefKey.pillHiddenUntil) as? Date {
        didSet {
            Self.defaults.set(pillHiddenUntil, forKey: PrefKey.pillHiddenUntil)
            scheduleUnsnooze()
            overlay.refreshIdle()
        }
    }
    /// Leaves the pill out of screen sharing, recordings and screenshots.
    @Published var hideFromScreenCapture = defaults.bool(forKey: PrefKey.hideFromCapture) {
        didSet {
            Self.defaults.set(hideFromScreenCapture, forKey: PrefKey.hideFromCapture)
            overlay.refreshIdle()
        }
    }
    @Published var showInDock = defaults.bool(forKey: PrefKey.showInDock) {
        didSet {
            Self.defaults.set(showInDock, forKey: PrefKey.showInDock)
            Self.applyDockPolicy()
        }
    }
    @Published var livePreview = defaults.object(forKey: PrefKey.livePreview) as? Bool ?? true {
        didSet { Self.defaults.set(livePreview, forKey: PrefKey.livePreview) }
    }

    let history = HistoryStore()
    let live = LiveFeedback()

    private let recorder = AudioRecorder()
    private let sounds = SoundPlayer()
    private let media = MediaPauser()
    private let transcriber = Transcriber()
    private let hotkeys = HotkeyManager()
    /// Esc cancels dictation. It's only taken over while recording or transcribing, so it works as usual otherwise.
    private let escapeKey = HotkeyManager(id: 2)
    private var escapeKeyRegistered = false
    /// The transcription in progress, so it can be cancelled.
    private var transcription: Task<Void, Never>?
    private let fnMonitor = DoubleTapMonitor()
    private lazy var overlay = OverlayController(controller: self)
    private var unsnoozeTimer: Timer?
    private var origin: Origin = .hotkey
    /// The app and window that were in front when dictation started; the transcript is pasted back there.
    private var target: PasteTarget?
    /// The most recently active app other than Vocally. Opening the menu bar panel makes Vocally active,
    /// so dictation started from there pastes into this app instead.
    private var lastOtherApp: NSRunningApplication?
    /// When the current recording started; set before `phase` turns to `.recording`.
    private(set) var recordingStarted: Date?
    /// Counts recordings, so a microphone that comes on after its recording was stopped is told apart.
    private var recordingNumber = 0
    private var liveTranscription: LiveTranscription?
    private var permissionTimer: Timer?
    private var promptedForAccessibility = false
    /// Whether the selected model finished loading, so recording can go ahead after an unrelated failure.
    private var modelLoaded = false

    var hotkey: HotkeyPreset { HotkeyPreset.named(hotkeyID) }
    var model: WhisperModel { WhisperModel.named(modelID) }
    var mode: HotkeyMode { HotkeyMode(rawValue: hotkeyMode) ?? .holdToTalk }
    var languageCode: String? { SpokenLanguage.all.first { $0.id == languageID }?.code }

    var statusText: String {
        switch phase {
        case .idle: "Starting…"
        case .loadingModel(let p): p > 0 && p < 1 ? "Downloading \(model.name) model… \(Int(p * 100))%" : "Loading \(model.name) model…"
        case .ready: "Ready — \(mode == .holdToTalk ? "hold" : "press") \(hotkey.label)\(doubleTapFn ? " or double-press Fn" : "") to dictate"
        case .recording: "Listening…"
        case .transcribing: "Transcribing…"
        case .failed(let message): message
        }
    }

    var menuBarSymbol: String {
        switch phase {
        case .recording: "mic.fill"
        case .transcribing, .loadingModel: "waveform"
        case .failed: "mic.slash"
        default: "mic"
        }
    }

    init() {
        recorder.onLevel = { [weak self] value in self?.live.level = value }
        hotkeys.onPress = { [weak self] in Task { @MainActor in self?.hotkeyPressed() } }
        hotkeys.onRelease = { [weak self] in Task { @MainActor in self?.hotkeyReleased() } }
        hotkeys.register(hotkey)
        escapeKey.onPress = { [weak self] in Task { @MainActor in self?.cancel() } }
        fnMonitor.onDoubleTap = { [weak self] in Task { @MainActor in self?.toggleRecording(from: .hotkey) } }
        updateFnMonitor(askForAccess: false)
        refreshDownloadedModels()

        lastOtherApp = Self.otherApp(NSWorkspace.shared.frontmostApplication)
        _ = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = Self.otherApp(note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication) else { return }
            MainActor.assumeIsolated { self?.lastOtherApp = app }
        }

        // Permissions can change in System Settings while the app is running.
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshPermissions() }
        }

        Task {
            micGranted = await AudioRecorder.requestPermission()
            if micGranted { recorder.prepare() }
            // Pasting and the Fn shortcut need it, so ask now rather than after a dictation fails to paste.
            if autoPaste || doubleTapFn, !accessibilityGranted { requestAccessibility() }
            await loadModel()
        }
    }

    // MARK: - Model

    func loadModel() async {
        let id = modelID
        phase = .loadingModel(0)
        modelLoaded = false
        do {
            try await transcriber.load(modelID: id) { [weak self] progress in
                Task { @MainActor in
                    guard let self, case .loadingModel = self.phase else { return }
                    self.phase = .loadingModel(progress)
                }
            }
            guard id == modelID else { return }
            refreshDownloadedModels()
            modelLoaded = true
            phase = .ready
            if showOverlay {
                overlay.prepare()
                scheduleUnsnooze()
                overlay.refreshIdle()
            }
        } catch {
            guard id == modelID else { return }
            refreshDownloadedModels()
            phase = .failed("Couldn't load model: \(error.localizedDescription)")
        }
    }

    func deleteModel(_ id: String) {
        guard id != modelID else { return }
        try? Transcriber.deleteModel(id)
        refreshDownloadedModels()
    }

    func refreshDownloadedModels() {
        downloadedModels = Set(WhisperModel.all.map(\.id).filter(Transcriber.isDownloaded))
    }

    // MARK: - Pill and Dock

    var pillSnoozed: Bool { (pillHiddenUntil ?? .distantPast) > Date() }

    func snoozePill(for seconds: TimeInterval) { pillHiddenUntil = Date().addingTimeInterval(seconds) }
    func unsnoozePill() { pillHiddenUntil = nil }

    /// Brings the always-on pill back when its snooze runs out.
    private func scheduleUnsnooze() {
        unsnoozeTimer?.invalidate()
        unsnoozeTimer = nil
        guard let until = pillHiddenUntil, until > Date() else { return }
        unsnoozeTimer = Timer.scheduledTimer(withTimeInterval: until.timeIntervalSinceNow + 0.5, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.unsnoozePill() }
        }
    }

    /// Vocally is a menu bar app (LSUIElement); with the setting on it also gets a Dock icon and an app menu.
    static func applyDockPolicy() {
        let dock = defaults.bool(forKey: PrefKey.showInDock)
        NSApp.setActivationPolicy(dock ? .regular : .accessory)
        // Leaving the Dock deactivates the app, which would hide the Settings window just being used.
        if !dock { DispatchQueue.main.async { NSApp.activate(ignoringOtherApps: true) } }
    }

    // MARK: - Permissions

    func refreshPermissions() {
        // Only set on a change: each change to the controller updates every window and menu that shows it.
        let mic = AudioRecorder.permissionGranted
        if mic != micGranted {
            micGranted = mic
            if mic { recorder.prepare() }
        }
        let trusted = TextInserter.hasAccessibility
        // Watching the keyboard works as soon as access is granted, even before the restart below.
        if trusted, doubleTapFn { fnMonitor.start() }
        if trusted, !accessibilityGranted, Bundle.main.bundleURL.pathExtension == "app" {
            // macOS can keep rejecting simulated keystrokes from a process that started without access,
            // so restart once access is granted. Wait until no recording or model load is in progress.
            if phase != .recording, !phase.isBusy { relaunch() }
            return
        }
        if trusted != accessibilityGranted { accessibilityGranted = trusted }
    }

    func requestMicrophone() {
        Task {
            micGranted = await AudioRecorder.requestPermission()
            if !micGranted { TextInserter.openMicrophoneSettings() }
        }
    }

    func requestAccessibility() {
        promptedForAccessibility = true
        guard !TextInserter.hasAccessibility else { return refreshPermissions() }
        // A leftover entry from an earlier build looks switched on in System Settings but is ignored;
        // clear it so the switch the user turns on is the one that counts.
        TextInserter.resetAccessibility()
        TextInserter.requestAccessibility()
        TextInserter.openAccessibilitySettings()
    }

    /// True while a model is downloading: restarting then would cut the download off.
    var isDownloadingModel: Bool {
        if case .loadingModel(let p) = phase { return p > 0 && p < 1 }
        return false
    }

    /// Restarts Vocally on request, e.g. when something seems stuck. A recording or transcription in progress
    /// is thrown away first (which also resumes paused music); a model download is never interrupted.
    func restart() {
        guard !isDownloadingModel else { return }
        log.notice("Restarting at the user's request")
        cancel()
        relaunch()
    }

    /// Quits and starts a fresh copy of the app once this one has exited (so the hotkey is free again).
    /// `open -n`: for up to a second after the process exits, Launch Services can still list it as running,
    /// and a plain `open` then launches nothing. The loop has already waited for the exit, so -n never
    /// makes a second copy.
    private func relaunch() {
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = [
            "-c",
            "while /bin/kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open -n \"$0\"",
            Bundle.main.bundlePath,
        ]
        guard (try? shell.run()) != nil else { return }
        NSApp.terminate(nil)
    }

    /// Starts or stops watching for a double-press of Fn, which needs Accessibility access. Without it the
    /// app asks for access, and watching starts once it's granted.
    private func updateFnMonitor(askForAccess: Bool) {
        guard doubleTapFn else { return fnMonitor.stop() }
        if !fnMonitor.start(), askForAccess { requestAccessibility() }
    }

    nonisolated private static func otherApp(_ app: NSRunningApplication?) -> NSRunningApplication? {
        app?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : app
    }

    // MARK: - Recording

    private func hotkeyPressed() {
        switch mode {
        case .holdToTalk:
            startRecording(from: .hotkey)
        case .toggle:
            phase == .recording ? stopRecording() : startRecording(from: .hotkey)
        }
    }

    private func hotkeyReleased() {
        if mode == .holdToTalk, phase == .recording { stopRecording() }
    }

    func toggleRecording(from origin: Origin) {
        phase == .recording ? stopRecording() : startRecording(from: origin)
    }

    func startRecording(from origin: Origin) {
        guard phase == .ready || isFailedButLoaded else {
            // Say why nothing happens, e.g. the model is still downloading.
            if phase != .transcribing { notify(statusText, flash: true) }
            return
        }
        guard micGranted else {
            requestMicrophone()
            fail("Microphone access is needed. Enable it in System Settings.")
            return
        }
        self.origin = origin
        let frontmost = Self.otherApp(NSWorkspace.shared.frontmostApplication)
        switch origin {
        case .hotkey: target = frontmost.map { PasteTarget(app: $0) }
        case .menuBar: target = (frontmost ?? lastOtherApp).map { PasteTarget(app: $0) }
        case .window: target = nil
        }
        let started = Date()
        recordingStarted = started
        lastNotice = nil
        live.text = ""
        // Only sends a command, so the microphone doesn't wait for it.
        if pauseMedia { media.pause() }
        phase = .recording
        // The pill goes up at once. The microphone takes a moment longer to come on, and the start sound says when
        // it's listening.
        if showOverlay { overlay.show() }
        recordingNumber += 1
        let number = recordingNumber
        Task {
            guard number == recordingNumber, phase == .recording else { return }
            do {
                try await recorder.start()
            } catch {
                guard number == recordingNumber, phase == .recording else { return }
                fail("Couldn't start recording: \(error.localizedDescription)")
                return
            }
            // Stopped or cancelled while the microphone was coming on; the recorder stops it again right away.
            guard number == recordingNumber, phase == .recording else { return }
            log.notice("Listening \(Date().timeIntervalSince(started), format: .fixed(precision: 2)) s after the start")
            if playSounds { sounds.play(.start) }
            // The preview keeps the model busy while recording, so only run it when the pill is there to show it.
            // Holds on to the pill's text only, not the controller, which holds the live transcription.
            let preview: ((String) -> Void)? = showOverlay && livePreview ? { [live] text in
                withAnimation(.smooth(duration: 0.2)) { live.text = text }
            } : nil
            liveTranscription = LiveTranscription(recorder: recorder, transcriber: transcriber, language: languageCode, onPreview: preview)
        }
    }

    /// Throws away the current recording, or the transcription in progress, without pasting anything.
    func cancel() {
        switch phase {
        case .recording:
            liveTranscription?.cancel()
            liveTranscription = nil
            Task { _ = await recorder.stop() }
        case .transcribing:
            transcription?.cancel()
            transcription = nil
        default:
            return
        }
        log.notice("Dictation cancelled")
        overlay.hide()
        phase = .ready
        if playSounds { sounds.play(.cancel) }
    }

    private func updateEscapeKey() {
        let active = phase == .recording || phase == .transcribing
        guard active != escapeKeyRegistered else { return }
        escapeKeyRegistered = active
        if active {
            escapeKey.register(keyCode: UInt32(kVK_Escape), modifiers: 0)
        } else {
            escapeKey.unregister()
        }
    }

    func stopRecording() {
        guard phase == .recording else { return }
        let duration = Date().timeIntervalSince(recordingStarted ?? Date())
        let live = liveTranscription
        liveTranscription = nil
        if playSounds { sounds.play(.stop) }

        // Ignore accidental taps shorter than ~0.3 s.
        guard recorder.sampleCount > 16_000 * 3 / 10 else {
            live?.cancel()
            Task { _ = await recorder.stop() }
            overlay.hide()
            phase = .ready
            return
        }

        phase = .transcribing
        let stopped = Date()
        transcription = Task {
            defer { if !Task.isCancelled { transcription = nil } }
            let samples = await recorder.stop()
            if Task.isCancelled {
                live?.cancel()
                return
            }
            do {
                let text: String
                if let live {
                    text = try await live.finish(with: samples)
                } else {
                    text = try await transcriber.transcribe(samples, language: languageCode)
                }
                guard !Task.isCancelled else { return }
                log.notice("\(duration, format: .fixed(precision: 1)) s dictation ready \(Date().timeIntervalSince(stopped), format: .fixed(precision: 2)) s after stopping")
                // `deliver` ends the pill: with a tick, or with a message when something went wrong.
                phase = .ready
                deliver(text, duration: duration)
            } catch {
                guard !Task.isCancelled else { return }
                overlay.hide()
                fail("Transcription failed: \(error.localizedDescription)")
            }
        }
    }

    private var isFailedButLoaded: Bool {
        if case .failed = phase { return modelLoaded } else { return false }
    }

    private func deliver(_ text: String, duration: TimeInterval) {
        guard !text.isEmpty else {
            notify("No speech detected.", flash: true, symbol: "waveform.slash")
            return
        }
        let words = text.split(whereSeparator: \.isWhitespace).count
        lastText = text
        history.add(Transcript(id: UUID(), text: text, date: Date(), duration: duration, modelID: modelID))

        // Never paste into Vocally itself; when it was frontmost there's no target text field.
        if origin != .window, autoPaste, let target, !target.app.isTerminated {
            // While speaking the user may have clicked into another app or window, e.g. on another screen.
            let switchedBack = target.bringBack()
            let bundleID = target.app.bundleIdentifier ?? "unknown app"
            let name = target.app.localizedName ?? "the app"
            let pasted = TextInserter.insert(text, into: target.app, restoreClipboard: restoreClipboard,
                                             after: switchedBack ? 0.3 : 0.08) { [weak self] in
                log.notice("Paste into \(bundleID, privacy: .public) skipped: it didn't come back to the front")
                self?.notify("Copied to clipboard — press ⌘V. Couldn't switch back to \(name).", flash: true)
            }
            log.notice("Paste into \(bundleID, privacy: .public)\(switchedBack ? " after switching back" : "", privacy: .public): \(pasted ? "sending ⌘V" : "blocked, no Accessibility access", privacy: .public)")
            if pasted {
                overlay.finish(words: words, pasted: true)
            } else {
                accessibilityGranted = false
                notify("Copied to clipboard — press ⌘V. Turn on Vocally in Accessibility settings to paste automatically.", flash: true)
                if !promptedForAccessibility { requestAccessibility() }
            }
        } else {
            TextInserter.copy(text)
            overlay.finish(words: words, pasted: false)
            notify("Copied to clipboard.")
        }
    }

    /// Shows a message in the window and menu bar; with `flash`, also briefly on screen, since dictation is
    /// usually started while another app is in front. `symbol` overrides the pill's icon for the message.
    private func notify(_ message: String, flash: Bool = false, symbol: String? = nil) {
        lastNotice = message
        if flash {
            // With the pill turned off mid-dictation, it still has to go away.
            if showOverlay { overlay.flash(message, symbol: symbol) } else { overlay.hide() }
        }
    }

    private func fail(_ message: String) {
        phase = .failed(message)
        if showOverlay { overlay.flash(message) }
    }
}
