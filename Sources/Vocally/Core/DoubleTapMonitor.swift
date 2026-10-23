import AppKit
import Carbon.HIToolbox
import os

private let log = Logger(subsystem: "com.saifullahkhan.vocally", category: "hotkey")

/// Watches the keyboard system-wide for the Fn (🌐) key pressed twice in quick succession.
///
/// Fn is a modifier, so a regular hotkey can't be bound to it on its own; this taps the keyboard instead,
/// which needs Accessibility access. The tap also keeps a double press from triggering the 🌐 key's own
/// action, such as switching the input language (see `FnKeyGate`).
final class DoubleTapMonitor {
    var onDoubleTap: (() -> Void)?

    private var gate: FnKeyGate?
    private var tap: CFMachPort?
    private var runLoop: CFRunLoop?

    deinit {
        stop()
    }

    /// Returns `false` if the keyboard can't be tapped yet because Accessibility access is missing.
    @discardableResult
    func start() -> Bool {
        guard tap == nil else { return true }
        // A tap that can hold events back needs Accessibility access; without it creating one would fail.
        guard AXIsProcessTrusted() else { return false }
        let gate = FnKeyGate(
            onDoubleTap: { [weak self] in DispatchQueue.main.async { self?.onDoubleTap?() } },
            send: { $0.post(tap: .cghidEventTap) }
        )
        let mask = [CGEventType.flagsChanged, .keyDown, .keyUp].reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            // A tap at the tail only sees what earlier taps let through (other dictation apps watch Fn too).
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let gate = Unmanaged<FnKeyGate>.fromOpaque(userInfo).takeUnretainedValue()
                let passes = gate.handle(type, event, at: ProcessInfo.processInfo.systemUptime)
                return passes ? Unmanaged.passUnretained(event) : nil
            },
            userInfo: Unmanaged.passUnretained(gate).toOpaque()
        ) else { return false }
        gate.tap = tap

        // Every key press waits for this tap, so it gets a thread of its own rather than queueing behind
        // whatever the main thread is doing (starting the microphone can take seconds).
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        let started = DispatchSemaphore(value: 0)
        let loop = RunLoopBox()
        let thread = Thread {
            loop.value = CFRunLoopGetCurrent()
            CFRunLoopAddSource(loop.value, source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            started.signal()
            CFRunLoopRun()
        }
        thread.name = "Vocally keyboard tap"
        thread.qualityOfService = .userInteractive
        thread.start()
        started.wait()

        self.gate = gate
        self.tap = tap
        runLoop = loop.value
        return true
    }

    func stop() {
        guard let tap, let runLoop, let gate else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        CFMachPortInvalidate(tap)
        // On the tap's thread: let a held-back 🌐 press through, then end the thread.
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) {
            gate.flush()
            CFRunLoopStop(CFRunLoopGetCurrent())
        }
        CFRunLoopWakeUp(runLoop)
        self.tap = nil
        self.runLoop = nil
        self.gate = nil
    }
}

private final class RunLoopBox: @unchecked Sendable {
    var value: CFRunLoop?
}

/// Decides, for each key event, whether it continues to apps.
///
/// Right after every Fn release macOS sends a key press of its own for the 🌐 key, and that is what switches
/// the input language (or opens the emoji picker, depending on System Settings). After a first tap this holds
/// it back: a double press drops it, so only dictation starts; otherwise it's sent on once a second press is
/// ruled out, so a single press still works, slightly later. Everything else passes straight through.
final class FnKeyGate {
    /// Marks events this gate sends on itself, so it lets them through.
    static let resentMarker: Int64 = 0x564F_434C // "VOCL"

    /// The tap feeding this gate; macOS switches taps off if they're ever too slow, and this turns it back on.
    var tap: CFMachPort?

    private let onDoubleTap: () -> Void
    private let send: (CGEvent) -> Void
    private var detector = FnDoubleTapDetector()
    private var fnIsDown = false
    private var held: [CGEvent] = []
    private var holdUntil: TimeInterval = 0
    private var dropUntil: TimeInterval = 0
    private var releaseTimer: Timer?

    init(onDoubleTap: @escaping () -> Void, send: @escaping (CGEvent) -> Void) {
        self.onDoubleTap = onDoubleTap
        self.send = send
    }

    /// Returns whether `event` should continue to apps.
    func handle(_ type: CGEventType, _ event: CGEvent, at now: TimeInterval) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return true
        }
        guard event.getIntegerValueField(.eventSourceUserData) != Self.resentMarker else { return true }
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)

        if type == .flagsChanged, keyCode == Int64(kVK_Function) {
            fnIsDown = event.flags.contains(.maskSecondaryFn)
            if detector.fnChanged(isDown: fnIsDown, at: now) {
                log.notice("Fn double-press detected")
                held.removeAll()
                releaseTimer?.invalidate()
                dropUntil = now + 0.15
                onDoubleTap()
            } else if !fnIsDown {
                if let deadline = detector.secondTapDeadline {
                    // A first tap: hold back the 🌐 press that follows until a second tap is ruled out.
                    holdUntil = now + 0.15
                    scheduleRelease(after: deadline - now)
                } else {
                    sendHeld()
                }
            }
            return true
        }

        if keyCode == FnDoubleTapDetector.globeKeyCode, type == .keyDown || type == .keyUp {
            if now < dropUntil { return false }
            if now < holdUntil, let copy = event.copy() {
                held.append(copy)
                return false
            }
            return true
        }

        if type == .keyDown || type == .flagsChanged {
            detector.otherKeyPressed(keyCode: keyCode)
        }
        // Typing straight after a single Fn press: switch the language first, then deliver the key.
        if type == .keyDown, !held.isEmpty, let copy = event.copy() {
            sendHeld(then: copy)
            return false
        }
        return true
    }

    /// Sends on anything held back, e.g. when the tap is being removed.
    func flush() {
        sendHeld()
    }

    private func scheduleRelease(after delay: TimeInterval) {
        releaseTimer?.invalidate()
        let timer = Timer(timeInterval: max(0, delay), repeats: false) { [weak self] _ in
            // A second press already under way decides once it's released.
            guard let self, !self.fnIsDown else { return }
            self.sendHeld()
        }
        RunLoop.current.add(timer, forMode: .common)
        releaseTimer = timer
    }

    private func sendHeld(then next: CGEvent? = nil) {
        releaseTimer?.invalidate()
        releaseTimer = nil
        holdUntil = 0
        for event in held + (next.map { [$0] } ?? []) {
            event.setIntegerValueField(.eventSourceUserData, value: Self.resentMarker)
            send(event)
        }
        held.removeAll()
    }
}

/// Turns Fn presses and releases into double-press detections. A press only counts when Fn is released
/// quickly with no other key in between, so shortcuts like Fn-Delete or Fn-arrow never trigger it.
struct FnDoubleTapDetector {
    /// macOS follows every Fn release with a key press of its own for the 🌐 key, which isn't another key.
    static let globeKeyCode: Int64 = 179

    /// Longest time between the starts of the two presses. A single press's 🌐 action waits this long.
    var interval: TimeInterval = 0.4
    /// Longest a press can be held and still count as a tap.
    var maxTapLength: TimeInterval = 0.3

    private var pressStart: TimeInterval?
    private var usedAsModifier = false
    private var lastTapStart: TimeInterval?

    /// After a first tap: the latest time a second press can start and still count.
    var secondTapDeadline: TimeInterval? {
        lastTapStart.map { $0 + interval }
    }

    /// Returns `true` when this release completes a double press.
    mutating func fnChanged(isDown: Bool, at time: TimeInterval) -> Bool {
        if isDown {
            pressStart = time
            usedAsModifier = false
            return false
        }
        guard let start = pressStart else { return false }
        pressStart = nil
        guard !usedAsModifier, time - start <= maxTapLength else {
            lastTapStart = nil
            return false
        }
        if let previous = lastTapStart, start - previous <= interval {
            lastTapStart = nil
            return true
        }
        lastTapStart = start
        return false
    }

    /// Any other key or modifier: Fn is being used as a modifier, or the taps aren't back to back.
    mutating func otherKeyPressed(keyCode: Int64) {
        guard keyCode != Self.globeKeyCode else { return }
        if pressStart != nil {
            usedAsModifier = true
        } else {
            lastTapStart = nil
        }
    }
}
