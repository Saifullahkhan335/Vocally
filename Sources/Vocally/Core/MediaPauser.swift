import AppKit
import CoreAudio
import os

private let log = Logger(subsystem: "com.saifullahkhan.vocally", category: "media")

/// Pauses music and videos playing in other apps while dictating, and resumes them afterwards.
///
/// It presses the keyboard's play/pause media key, which every player (Music, Spotify, browsers) responds to. That
/// key toggles, and with nothing playing it would start music instead, so it's only pressed when Core Audio says
/// another app is actually playing sound, and only pressed again to resume what was paused here.
@MainActor
final class MediaPauser {
    private var paused = false

    func pause() {
        guard !paused, Self.otherAppIsPlaying() else { return }
        log.notice("Pausing media for dictation")
        Self.pressPlayPause()
        paused = true
    }

    func resume() {
        guard paused else { return }
        paused = false
        log.notice("Resuming media after dictation")
        Self.pressPlayPause()
    }

    /// Whether a process other than Vocally is sending sound to an output device right now.
    private static func otherAppIsPlaying() -> Bool {
        // Core Audio only reports which process is playing on macOS 14.4 and later.
        guard #available(macOS 14.4, *) else { return false }
        let me = ProcessInfo.processInfo.processIdentifier
        return processObjects().contains { process in
            guard property(process, kAudioProcessPropertyIsRunningOutput, default: UInt32(0)) != 0 else { return false }
            let pid = property(process, kAudioProcessPropertyPID, default: me)
            // Our own start/stop sounds don't count, nor do those of another copy of Vocally.
            return pid != me && NSRunningApplication(processIdentifier: pid)?.bundleIdentifier != Bundle.main.bundleIdentifier
        }
    }

    @available(macOS 14.4, *)
    private static func processObjects() -> [AudioObjectID] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    private static func property<T: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, default value: T) -> T {
        var address = address(selector)
        var result = value
        var size = UInt32(MemoryLayout<T>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &result) == noErr else { return value }
        return result
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    /// Sends a press and release of the play/pause media key. Like pasting, this needs Accessibility access.
    private static func pressPlayPause() {
        let playKey = 16 // NX_KEYTYPE_PLAY
        for (flags, state) in [(0xA00, 0xA), (0xB00, 0xB)] {
            let event = NSEvent.otherEvent(
                with: .systemDefined, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(flags)),
                timestamp: 0, windowNumber: 0, context: nil, subtype: 8,
                data1: (playKey << 16) | (state << 8), data2: -1
            )
            event?.cgEvent?.post(tap: .cghidEventTap)
        }
    }
}
