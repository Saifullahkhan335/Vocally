import AppKit
import CoreAudio
import notify
import os

private let log = Logger(subsystem: "com.saifullahkhan.vocally", category: "media")

/// Pauses music and videos playing in other apps while dictating, and resumes them afterwards.
///
/// It goes through macOS's Now Playing service, which passes play and pause on to the app that played media last
/// (the one Control Center shows). It sends that app "pause" instead of pressing the play/pause media key: the key
/// toggles, so whenever Vocally wrongly thought something was playing (a Discord call's faint hiss passed for music)
/// the key *started* the paused video just as the user began to speak. A pause can't start anything.
///
/// Apps other than Apple's may send these commands but can't ask whether anything is playing, so whether to play
/// again afterwards is learned from the pause itself: macOS announces whenever the Now Playing app starts or stops
/// playing, and right after a pause that can only mean it stopped. Without that announcement nothing was playing,
/// and nothing is sent when the dictation ends.
@MainActor
final class MediaPauser {
    private enum State {
        case idle
        /// Pause was sent, and whether it paused anything isn't known yet. `resume` is set when the dictation ended
        /// in the meantime.
        case checking(resume: Bool)
        /// Something was paused; it plays again when the dictation ends.
        case paused
    }

    private var state = State.idle

    /// Pauses whatever is playing. Returns at once; whether anything was paused is known a moment later.
    func pause() {
        switch state {
        case .idle:
            break
        case .checking:
            // The last dictation ended before its pause was answered and a new one started: the answer is this one's.
            state = .checking(resume: false)
            return
        case .paused:
            return
        }
        // When no other app has sound running, nothing is playing, so nothing is sent. Where macOS can't say (before
        // 14.4) the pause is sent anyway: it can't start anything, and the answer to it still says what to resume.
        let apps = Self.appsWithSoundRunning()
        guard apps?.isEmpty != true, NowPlaying.isAvailable else { return }
        state = .checking(resume: false)
        Task {
            let paused = await NowPlaying.pause()
            guard case .checking(let resume) = state else { return }
            let names = apps?.joined(separator: ", ") ?? "unknown before macOS 14.4"
            if paused {
                log.notice("Paused media for dictation (sound running in \(names, privacy: .public))")
            } else {
                log.notice("Nothing was playing, so nothing will be resumed (sound running in \(names, privacy: .public))")
            }
            state = paused ? .paused : .idle
            if resume { self.resume() }
        }
    }

    /// Plays again what `pause` paused, if anything.
    func resume() {
        switch state {
        case .idle:
            return
        case .checking:
            state = .checking(resume: true) // Done once the pause is answered.
        case .paused:
            state = .idle
            log.notice("Resuming media after dictation")
            NowPlaying.send(.play)
        }
    }

    /// Apps other than Vocally with sound output running. That includes apps that are paused but haven't closed
    /// their audio yet, and calls, so it only says what *might* be playing. Nil when macOS can't tell.
    private static func appsWithSoundRunning() -> [String]? {
        // Core Audio only reports which process is playing on macOS 14.4 and later.
        guard #available(macOS 14.4, *) else { return nil }
        let me = ProcessInfo.processInfo.processIdentifier
        return CoreAudioProperty.processObjects().compactMap { process in
            guard CoreAudioProperty.get(process, kAudioProcessPropertyIsRunningOutput, default: UInt32(0)) != 0 else { return nil }
            let pid = CoreAudioProperty.get(process, kAudioProcessPropertyPID, default: me)
            let app = NSRunningApplication(processIdentifier: pid)
            // Our own start/stop sounds don't count, nor do those of another copy of Vocally.
            guard pid != me, app?.bundleIdentifier != Bundle.main.bundleIdentifier else { return nil }
            return app?.localizedName ?? "pid \(pid)"
        }
    }
}

/// macOS's Now Playing service (the private MediaRemote framework), which passes play and pause on to the app that
/// played media last.
enum NowPlaying {
    enum Command: UInt32 {
        case play = 0
        case pause = 1
    }

    private typealias SendCommand = @convention(c) (UInt32, CFDictionary?) -> Bool

    private static let sendCommand: SendCommand? = {
        guard let framework = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY),
              let function = dlsym(framework, "MRMediaRemoteSendCommand") else {
            log.error("MediaRemote isn't available, so media isn't paused while dictating")
            return nil
        }
        return unsafeBitCast(function, to: SendCommand.self)
    }()

    static var isAvailable: Bool { sendCommand != nil }

    static func send(_ command: Command) {
        _ = sendCommand?(command.rawValue, nil)
    }

    /// Sends pause, and reports whether it paused anything: whether macOS announced within `timeout` that the Now
    /// Playing app's playing state changed. Apps answer within a few tenths of a second (Brave: 0.13 s).
    static func pause(timeout: TimeInterval = 1.5) async -> Bool {
        // Listening starts before the pause is sent, so a quick answer isn't missed.
        guard let change = PlayingStateChange() else { return false }
        send(.pause)
        return await change.wait(timeout: timeout)
    }
}

/// Waits for macOS to announce that the Now Playing app started or stopped playing. The announcement doesn't say
/// which; that's only told to Apple's own apps.
private final class PlayingStateChange: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.saifullahkhan.vocally.now-playing")
    // Only used on `queue`.
    private var token = NOTIFY_TOKEN_INVALID
    private var changed: Bool?
    private var waiter: CheckedContinuation<Bool, Never>?

    init?() {
        let status = queue.sync {
            notify_register_dispatch("com.apple.MediaRemote.nowPlayingApplicationIsPlayingDidChange", &token, queue) { [weak self] _ in
                self?.finish(changed: true)
            }
        }
        guard status == UInt32(NOTIFY_STATUS_OK) else {
            log.error("Couldn't listen for Now Playing changes (\(status)), so media isn't paused")
            return nil
        }
    }

    /// Whether the announcement came within `timeout`.
    func wait(timeout: TimeInterval) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                if let changed { return continuation.resume(returning: changed) }
                waiter = continuation
                queue.asyncAfter(deadline: .now() + timeout) { [self] in finish(changed: false) }
            }
        }
    }

    /// On `queue`.
    private func finish(changed: Bool) {
        guard self.changed == nil else { return }
        self.changed = changed
        notify_cancel(token)
        waiter?.resume(returning: changed)
        waiter = nil
    }
}

/// Small helpers for reading Core Audio object properties.
enum CoreAudioProperty {
    @available(macOS 14.4, *)
    static func processObjects() -> [AudioObjectID] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    static func get<T: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, default value: T) -> T {
        var address = address(selector)
        var result = value
        var size = UInt32(MemoryLayout<T>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &result) == noErr else { return value }
        return result
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }
}
