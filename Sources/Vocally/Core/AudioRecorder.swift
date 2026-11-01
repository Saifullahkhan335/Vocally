import AVFoundation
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
            }
        }
    }

    private func startEngine() throws {
        guard engine == nil else { return }
        lock.withLock { samples.removeAll(keepingCapacity: true) }

        // A new engine for every recording: one kept from an earlier recording goes on reporting the old
        // microphone's format after the input changes (AirPods connecting, or a headset switching between
        // 24 and 48 kHz), and a tap installed in that format makes AVAudioEngine raise an exception.
        let engine = AVAudioEngine()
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
                }
                DispatchQueue.main.async { self.onLevel?(0) }
                // Handed over rather than kept, so a recording that's just starting never sees the last one's audio.
                continuation.resume(returning: self.lock.withLock {
                    defer { self.samples = [] }
                    return self.samples
                })
            }
        }
    }
}
