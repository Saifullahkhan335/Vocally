import AVFoundation
import CoreAudio
import ExceptionCatcher
import os

private let log = Logger(subsystem: "com.saifullahkhan.vocally", category: "audio")

/// Captures microphone audio and converts it to 16 kHz mono Float32, the format Whisper expects.
final class AudioRecorder: @unchecked Sendable {
    enum RecorderError: LocalizedError {
        case noInputDevice
        case converterUnavailable
        case microphoneNotReady

        var errorDescription: String? {
            switch self {
            case .noInputDevice: "No microphone was found."
            case .converterUnavailable: "Could not prepare the audio converter."
            case .microphoneNotReady: "The microphone wasn't ready. Try again."
            }
        }
    }

    /// Called on the main queue with a 0...1 input level, about ten times a second while recording.
    var onLevel: ((Float) -> Void)?

    /// Starting and stopping the microphone takes a third of a second or more, longer while a Bluetooth headset
    /// switches over, so it happens on this queue instead of holding up the main thread. The engine is only
    /// touched here.
    private let queue = DispatchQueue(label: "com.saifullahkhan.vocally.audio", qos: .userInitiated)
    /// The engine of the recording in progress; each recording gets a new one (see `startEngine()`).
    private var engine: AVAudioEngine?
    /// The next recording's engine, made ahead of time (see `prepare()`), with the microphone it was made for.
    private var spare: SpareEngine?
    private var deviceListener: AudioObjectPropertyListenerBlock?
    /// Engines no longer needed, kept alive a while before they're freed (see `retire(_:)`).
    private var retired: [(engine: AVAudioEngine, at: TimeInterval)] = []
    /// When the default microphone last changed.
    private var lastDeviceChange: TimeInterval = 0
    private let lock = NSLock()
    private var samples: [Float] = []
    private let targetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!

    static func requestPermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    static var permissionGranted: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    /// Turns the microphone on, returning once it's listening. A stop requested meanwhile waits for this.
    func start() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                continuation.resume(with: Result { try self.startEngine() })
                // It didn't start, and took the spare with it.
                if self.engine == nil { self.makeSpare() }
            }
        }
    }

    /// Makes the next recording's engine in the background, so starting to record doesn't wait for it.
    ///
    /// Getting an engine's microphone input is what's slow: normally a fraction of a second, but 3 s every time
    /// while another app such as Discord is using the microphone, and 11 s the first time after launch. Once made,
    /// it starts in a tenth of a second. Until it's started, the microphone isn't in use.
    func prepare() {
        queue.async {
            self.watchDefaultInput()
            self.makeSpare()
        }
    }

    /// On `queue`.
    private func makeSpare() {
        guard engine == nil, spare == nil, Self.permissionGranted, let device = Self.currentInput() else { return }
        let started = Date()
        let engine = AVAudioEngine()
        _ = engine.inputNode
        spare = SpareEngine(engine: engine, device: device)
        log.notice("Microphone input ready in \(Date().timeIntervalSince(started), format: .fixed(precision: 2)) s (\(device.sampleRate, format: .fixed(precision: 0)) Hz)")
    }

    /// The spare engine is for the microphone that was in use when it was made, so it's remade when that changes.
    /// On `queue`.
    private func watchDefaultInput() {
        guard deviceListener == nil else { return }
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            self.lastDeviceChange = ProcessInfo.processInfo.systemUptime
            if let spare = self.spare { self.retire(spare.engine) }
            self.spare = nil
            // Give the new microphone a moment to settle into its format.
            self.queue.asyncAfter(deadline: .now() + 0.5) { self.makeSpare() }
        }
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, listener) == noErr {
            deviceListener = listener
        }
    }

    /// The spare engine, if it's still right for the microphone in use now; otherwise a new one. On `queue`.
    private func takeEngine() -> AVAudioEngine {
        defer { spare = nil }
        guard let spare else { return AVAudioEngine() }
        if let device = Self.currentInput(), spare.device == device,
           spare.engine.inputNode.outputFormat(forBus: 0).sampleRate == device.sampleRate {
            return spare.engine
        }
        retire(spare.engine)
        return AVAudioEngine()
    }

    /// Frees an engine later instead of now. On `queue`.
    ///
    /// When the microphone changes, an engine's audio unit queues a callback to it on a queue of its own. If the
    /// engine is freed before that callback runs, the callback uses freed memory and the app crashes (twice on
    /// 2026-12-08, both right after the default input changed). So engines are kept for 30 s, and only freed once
    /// the microphone has been settled for 10 s.
    private func retire(_ engine: AVAudioEngine) {
        retired.append((engine, ProcessInfo.processInfo.systemUptime))
        queue.asyncAfter(deadline: .now() + 30) { self.freeRetired() }
    }

    /// On `queue`.
    private func freeRetired() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastDeviceChange >= 10 else {
            queue.asyncAfter(deadline: .now() + 10) { self.freeRetired() }
            return
        }
        retired.removeAll { now - $0.at >= 30 }
    }

    /// The default input device and the rate it runs at now.
    private static func currentInput() -> InputDevice? {
        let id = CoreAudioProperty.get(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice,
                                       default: AudioObjectID(kAudioObjectUnknown))
        guard id != kAudioObjectUnknown else { return nil }
        return InputDevice(id: id, sampleRate: CoreAudioProperty.get(id, kAudioDevicePropertyNominalSampleRate, default: Float64(0)))
    }

    private func startEngine() throws {
        guard engine == nil else { return }
        lock.withLock { samples.removeAll(keepingCapacity: true) }

        // A new engine for every recording: one kept from an earlier recording goes on reporting the old
        // microphone's format after the input changes (AirPods connecting, or a headset switching between
        // 24 and 48 kHz), and a tap installed in that format makes AVAudioEngine raise an exception. The spare
        // is only used while the microphone and its rate are still the ones it was made for.
        //
        // Even then a spare can go stale: after a few idle minutes with AirPods at 24 kHz, the spare's tap
        // failed with "format mismatch" though the device and rate hadn't changed (2026-12-09, several times an
        // hour), while a brand-new engine made right after started fine. So a failed start is retried once with
        // a new engine before the user sees an error.
        do {
            try startEngine(with: takeEngine())
        } catch RecorderError.microphoneNotReady {
            log.notice("Retrying with a new microphone engine")
            try startEngine(with: AVAudioEngine())
        }
    }

    private func startEngine(with engine: AVAudioEngine) throws {
        var started = false
        defer { if !started { retire(engine) } }
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else { throw RecorderError.noInputDevice }
        guard let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else { throw RecorderError.converterUnavailable }

        let ratio = targetFormat.sampleRate / inputFormat.sampleRate
        let tap: AVAudioNodeTapBlock = { [weak self] buffer, _ in
            guard let self else { return }
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
            guard let out = AVAudioPCMBuffer(pcmFormat: self.targetFormat, frameCapacity: capacity) else { return }

            var fed = false
            var error: NSError?
            converter.convert(to: out, error: &error) { _, status in
                if fed {
                    status.pointee = .noDataNow
                    return nil
                }
                fed = true
                status.pointee = .haveData
                return buffer
            }
            guard error == nil, let channel = out.floatChannelData?[0] else { return }

            let chunk = Array(UnsafeBufferPointer(start: channel, count: Int(out.frameLength)))
            self.lock.withLock { self.samples.append(contentsOf: chunk) }

            let rms = sqrt(chunk.reduce(0) { $0 + $1 * $1 } / Float(max(chunk.count, 1)))
            let level = min(1, rms * 12)
            DispatchQueue.main.async { self.onLevel?(level) }
        }
        // A tenth of a second per buffer, whatever the microphone's rate (the shortest AVAudioEngine allows), so
        // the level moves smoothly. A Bluetooth headset at 24 kHz delivered 4096 frames only six times a second.
        let bufferSize = AVAudioFrameCount(inputFormat.sampleRate / 10)

        // AVAudioEngine reports some failures, such as a tap format that doesn't match the microphone, by
        // raising an Objective-C exception. Uncaught, one left the app in a state that crashed it soon after.
        var startError: Error?
        let exception = ExceptionCatcher.catching {
            input.installTap(onBus: 0, bufferSize: bufferSize, format: inputFormat, block: tap)
            engine.prepare()
            do { try engine.start() } catch { startError = error }
        }
        if let exception {
            log.error("Couldn't start the \(inputFormat.sampleRate, format: .fixed(precision: 0)) Hz microphone: \(exception.reason ?? exception.name.rawValue, privacy: .public)")
            throw RecorderError.microphoneNotReady
        }
        if let startError {
            input.removeTap(onBus: 0)
            throw startError
        }
        started = true
        self.engine = engine
    }

    var sampleCount: Int {
        lock.withLock { samples.count }
    }

    /// The samples captured so far from `index` on, while recording carries on.
    func samples(from index: Int) -> [Float] {
        lock.withLock { index < samples.count ? Array(samples[index...]) : [] }
    }

    /// Stops recording and returns the captured 16 kHz samples. If the microphone is still starting, it stops
    /// right after.
    func stop() async -> [Float] {
        await withCheckedContinuation { continuation in
            queue.async {
                if let engine = self.engine {
                    engine.inputNode.removeTap(onBus: 0)
                    engine.stop()
                    self.engine = nil
                    self.retire(engine)
                }
                DispatchQueue.main.async { self.onLevel?(0) }
                // Handed over rather than kept, so a recording that's just starting never sees the last one's audio.
                continuation.resume(returning: self.lock.withLock {
                    defer { self.samples = [] }
                    return self.samples
                })
                // Ready for the next recording. Queued after the stop, so the samples are handed over first.
                self.queue.async { self.makeSpare() }
            }
        }
    }
}

private struct InputDevice: Equatable {
    let id: AudioObjectID
    let sampleRate: Float64
}

private struct SpareEngine {
    let engine: AVAudioEngine
    let device: InputDevice
}
