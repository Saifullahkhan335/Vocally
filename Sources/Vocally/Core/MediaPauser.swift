import AppKit
import CoreAudio
import os

private let log = Logger(subsystem: "com.saifullahkhan.vocally", category: "media")

/// Pauses music and videos playing in other apps while dictating, and resumes them afterwards.
///
/// It presses the keyboard's play/pause media key, which every player (Music, Spotify, browsers) responds to. That
/// key toggles: pressed while nothing is playing, it *starts* playback, which is the worst thing to happen just as
/// someone starts speaking. So it's only pressed when another app is audibly playing right now, and only pressed
/// again to resume what was paused here.
///
/// "Audibly" matters. Browsers and Spotify keep their audio stream running for a while after you pause them, so
/// Core Audio still lists them as playing. Vocally therefore listens to those apps' output for a moment through a
/// process tap (macOS 14.2+; the "System Audio Recording" permission) and only counts them as playing if the
/// output isn't silent. Without that permission the tap hears silence, so Vocally doesn't pause anything.
@MainActor
final class MediaPauser {
    private var paused = false
    /// Bumped by every pause and resume, so a check still running when the dictation ends doesn't press the key.
    private var generation = 0

    /// Pauses whatever is playing. Takes up to a few tenths of a second when an app has its audio stream open, to
    /// check that it's really playing; returns at once otherwise.
    func pause() async {
        guard !paused else { return }
        generation += 1
        let attempt = generation
        let candidates = Self.processesRunningOutput()
        guard !candidates.isEmpty else { return }
        let names = candidates.map(\.name).joined(separator: ", ")
        let peak = await Task.detached { AudibilityCheck.peak(of: candidates.map(\.object)) }.value
        guard attempt == generation, !paused else { return } // The dictation already ended.
        guard let peak, peak > AudibilityCheck.silence else {
            log.notice("Not pausing media: \(names, privacy: .public) has audio open but is silent (peak \(peak ?? -1))")
            return
        }
        log.notice("Pausing media for dictation: \(names, privacy: .public) is playing (peak \(peak))")
        Self.pressPlayPause()
        paused = true
    }

    func resume() {
        generation += 1
        guard paused else { return }
        paused = false
        log.notice("Resuming media after dictation")
        Self.pressPlayPause()
    }

    /// Processes other than Vocally that have an output stream running right now. That includes ones that are
    /// paused but haven't closed their stream yet.
    private static func processesRunningOutput() -> [(object: AudioObjectID, name: String)] {
        // Core Audio only reports which process is playing on macOS 14.4 and later.
        guard #available(macOS 14.4, *) else { return [] }
        let me = ProcessInfo.processInfo.processIdentifier
        return CoreAudioProperty.processObjects().compactMap { process in
            guard CoreAudioProperty.get(process, kAudioProcessPropertyIsRunningOutput, default: UInt32(0)) != 0 else { return nil }
            let pid = CoreAudioProperty.get(process, kAudioProcessPropertyPID, default: me)
            let app = NSRunningApplication(processIdentifier: pid)
            // Our own start/stop sounds don't count, nor do those of another copy of Vocally.
            guard pid != me, app?.bundleIdentifier != Bundle.main.bundleIdentifier else { return nil }
            return (process, app?.localizedName ?? "pid \(pid)")
        }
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

/// Listens to some processes' audio output for a moment and reports how loud it was.
enum AudibilityCheck {
    /// Peaks at or below this (about −70 dBFS) count as silence. Paused players send exact zeros.
    static let silence: Float = 0.0003
    /// How long to listen once audio arrives, and how long to wait for it at most.
    static let listen: TimeInterval = 0.2
    static let timeout: TimeInterval = 0.6

    /// The loudest sample the processes produced over a short window, or nil if they couldn't be listened to.
    /// Blocks for up to `timeout`, so call it off the main thread.
    nonisolated static func peak(of processes: [AudioObjectID]) -> Float? {
        guard #available(macOS 14.2, *) else { return nil }
        let description = CATapDescription(stereoMixdownOfProcesses: processes)
        description.name = "Vocally media check"
        description.isPrivate = true
        description.muteBehavior = .unmuted

        var tap = AudioObjectID(kAudioObjectUnknown)
        guard check(AudioHardwareCreateProcessTap(description, &tap), "create the tap") else { return nil }
        defer { AudioHardwareDestroyProcessTap(tap) }

        let format = CoreAudioProperty.get(tap, kAudioTapPropertyFormat, default: AudioStreamBasicDescription())
        guard format.mFormatID == kAudioFormatLinearPCM, format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              format.mBitsPerChannel == 32 else {
            log.error("Media check: unexpected tap format \(format.mFormatID) / \(format.mFormatFlags)")
            return nil
        }

        let settings: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Vocally media check",
            kAudioAggregateDeviceUIDKey: "com.saifullahkhan.vocally.media-check.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString]],
        ]
        var device = AudioObjectID(kAudioObjectUnknown)
        guard check(AudioHardwareCreateAggregateDevice(settings as CFDictionary, &device), "create the device") else { return nil }
        defer { AudioHardwareDestroyAggregateDevice(device) }

        let meter = Meter()
        var proc: AudioDeviceIOProcID?
        let queue = DispatchQueue(label: "com.saifullahkhan.vocally.media-check")
        let created = AudioDeviceCreateIOProcIDWithBlock(&proc, device, queue) { _, input, _, _, _ in
            meter.add(UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)))
        }
        guard check(created, "add the IO proc"), let proc else { return nil }
        defer { AudioDeviceDestroyIOProcID(device, proc) }
        guard check(AudioDeviceStart(device, proc), "start the device") else { return nil }
        meter.wait(listen: listen, timeout: timeout)
        AudioDeviceStop(device, proc)
        return meter.result
    }

    private nonisolated static func check(_ status: OSStatus, _ step: String) -> Bool {
        if status != noErr { log.error("Media check: couldn't \(step, privacy: .public) (\(status))") }
        return status == noErr
    }

    /// Collects the peak across the buffers the tap delivers, and lets the caller wait for enough of them.
    private final class Meter: @unchecked Sendable {
        private let lock = NSCondition()
        private var peak: Float = 0
        private var firstBuffer: Date?
        private var heardAnything = false

        func add(_ buffers: UnsafeMutableAudioBufferListPointer) {
            var loudest: Float = 0
            for buffer in buffers {
                guard let data = buffer.mData else { continue }
                let samples = data.assumingMemoryBound(to: Float.self)
                for i in 0..<Int(buffer.mDataByteSize) / MemoryLayout<Float>.size { loudest = max(loudest, abs(samples[i])) }
            }
            lock.lock()
            peak = max(peak, loudest)
            if firstBuffer == nil { firstBuffer = Date() }
            heardAnything = true
            lock.broadcast()
            lock.unlock()
        }

        /// Returns once something loud was heard, `listen` seconds after the first buffer, or after `timeout`.
        func wait(listen: TimeInterval, timeout: TimeInterval) {
            let deadline = Date().addingTimeInterval(timeout)
            lock.lock()
            defer { lock.unlock() }
            while peak <= AudibilityCheck.silence {
                let end = firstBuffer.map { min(deadline, $0.addingTimeInterval(listen)) } ?? deadline
                guard Date() < end else { break }
                lock.wait(until: end)
            }
        }

        /// The peak, or nil if no audio arrived at all (so nothing can be said either way).
        var result: Float? {
            lock.lock()
            defer { lock.unlock() }
            return heardAnything ? peak : nil
        }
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
