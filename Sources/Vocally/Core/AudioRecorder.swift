import AVFoundation
import ExceptionCatcher
import os

private let log = Logger(subsystem: "com.saifullahkhan.vocally", category: "audio")

/// Captures microphone audio and converts it to 16 kHz mono Float32, the format Whisper expects.
final class AudioRecorder {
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

    /// Called on the main queue with a 0...1 input level while recording.
    var onLevel: ((Float) -> Void)?

    /// The engine of the recording in progress; each recording gets a new one (see `start()`).
    private var engine: AVAudioEngine?
    private let lock = NSLock()
    private var samples: [Float] = []
    private let targetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!

    private(set) var isRecording = false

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

    func start() throws {
        guard !isRecording else { return }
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

        // AVAudioEngine reports some failures, such as a tap format that doesn't match the microphone, by
        // raising an Objective-C exception. Uncaught, one left the app in a state that crashed it soon after.
        var startError: Error?
        let exception = ExceptionCatcher.catching {
            input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat, block: tap)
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
        isRecording = true
    }

    var sampleCount: Int {
        lock.withLock { samples.count }
    }

    /// The samples captured so far from `index` on, while recording carries on.
    func samples(from index: Int) -> [Float] {
        lock.withLock { index < samples.count ? Array(samples[index...]) : [] }
    }

    /// Stops recording and returns the captured 16 kHz samples.
    func stop() -> [Float] {
        guard isRecording, let engine else { return [] }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        self.engine = nil
        isRecording = false
        DispatchQueue.main.async { self.onLevel?(0) }
        return lock.withLock { samples }
    }
}
