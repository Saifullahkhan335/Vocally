import Foundation

/// Transcribes a recording in pieces while the user is still talking. Whenever about ten seconds of new audio
/// has built up, the part up to a pause is transcribed in the background, so stopping only leaves the last
/// few seconds to do instead of the whole recording. Each piece gets the text before it as context, so its
/// punctuation and capitals carry on across the joins. In between, it can transcribe what's been said since the
/// last piece as a preview, so the words show up while the user is still talking.
@MainActor
final class LiveTranscription {
    private static let sampleRate = 16_000
    /// Pieces are at least this long, so there are few joins and each has context to work with.
    private static let pieceLength = 10 * sampleRate
    /// Past this, cut even without a clear pause, staying well inside Whisper's 30-second window.
    private static let maxPieceLength = 20 * sampleRate
    /// Whisper returns nothing for a second of audio or less.
    private static let minPreviewLength = sampleRate * 5 / 4
    /// How much new audio to wait for before updating the preview.
    private static let previewStep = sampleRate / 2
    /// A second's worth of 0.1 s stretches with sound in them. Given less than that on its own, Whisper drops a
    /// short word, or makes words up for the silence and key clicks around it.
    private static let minSoundFrames = 10

    private let recorder: AudioRecorder
    private let transcriber: Transcriber
    private let language: String?
    /// Gets everything heard so far whenever the preview changes. Without it there's no preview.
    private let onPreview: ((String) -> Void)?
    private var texts: [String] = []
    private var transcribedUpTo = 0
    /// Where the last piece starts, and how many texts came before it.
    private var lastPiece: (start: Int, textsBefore: Int)?
    private var previewedUpTo = 0
    private var previewPass: Task<String, Error>?
    private var stopping = false
    private var failure: Error?
    private var loop: Task<Void, Never>?

    init(recorder: AudioRecorder, transcriber: Transcriber, language: String?, onPreview: ((String) -> Void)? = nil) {
        self.recorder = recorder
        self.transcriber = transcriber
        self.language = language
        self.onPreview = onPreview
        loop = Task { [weak self] in await self?.run() }
    }

    /// Stops transcribing pieces, e.g. when the recording is thrown away.
    func cancel() {
        stopping = true
        previewPass?.cancel()
    }

    /// Waits for the piece in progress, then transcribes the rest of `recording` and returns the whole text.
    func finish(with recording: [Float]) async throws -> String {
        // A preview in progress isn't needed any more, so it's cut short; a piece is, so that one is waited for.
        cancel()
        await loop?.value
        if let failure { throw failure }
        let sound = Self.soundFrames(in: recording[min(transcribedUpTo, recording.count)...])
        // Silence after the last piece adds nothing, and Whisper would make words up for it.
        guard sound > 0 else { return context }
        if sound < Self.minSoundFrames, let lastPiece {
            // Just a short word or the click of the shortcut: redo the last piece with it rather than it alone.
            texts.removeSubrange(lastPiece.textsBefore...)
            transcribedUpTo = lastPiece.start
        }
        let text = try await transcriber.transcribe(Array(recording[transcribedUpTo...]), language: language, prompt: context)
        if !text.isEmpty { texts.append(text) }
        return context
    }

    /// The text so far, for Whisper to carry on from.
    private var context: String {
        texts.joined(separator: " ")
    }

    private func run() async {
        while !stopping {
            try? await Task.sleep(for: .milliseconds(200))
            guard !stopping else { continue }
            guard let piece = nextPiece() else {
                await updatePreview()
                continue
            }
            do {
                lastPiece = (transcribedUpTo, texts.count)
                // A long silence only gets words made up for it.
                if Self.soundFrames(in: piece[...]) > 0 {
                    let text = try await transcriber.transcribe(piece, language: language, prompt: context)
                    if !text.isEmpty { texts.append(text) }
                }
                transcribedUpTo += piece.count
            } catch {
                failure = error
                return
            }
        }
    }

    /// The audio up to a pause, once enough has built up for a piece.
    private func nextPiece() -> [Float]? {
        guard recorder.sampleCount - transcribedUpTo >= Self.pieceLength else { return nil }
        let pending = recorder.samples(from: transcribedUpTo)
        let force = pending.count >= Self.maxPieceLength
        guard let cut = Self.pause(in: pending, force: force) else { return nil }
        // When hardly anything has been said yet, it waits to go along with whatever is said next.
        guard force || Self.soundFrames(in: pending[..<cut]) >= Self.minSoundFrames else { return nil }
        return Array(pending[..<cut])
    }

    /// Transcribes what's been said since the last piece and reports it after the pieces' text.
    private func updatePreview() async {
        guard let onPreview else { return }
        let pending = recorder.samples(from: transcribedUpTo)
        let end = transcribedUpTo + pending.count
        guard end - previewedUpTo >= Self.previewStep, pending.count >= Self.minPreviewLength else { return }
        // Only when something was said since just before the last preview: there's nothing new to show
        // otherwise, and Whisper tends to make up words for silence.
        let recent = max(previewedUpTo - Self.previewStep / 2 - transcribedUpTo, 0)
        guard Self.soundFrames(in: pending[recent...]) > 0 else { return }
        previewedUpTo = end
        let prompt = context
        let pass = Task { try await transcriber.transcribe(pending, language: language, prompt: prompt, quick: true) }
        previewPass = pass
        defer { previewPass = nil }
        guard let text = try? await pass.value, !stopping else { return }
        onPreview((texts + [text]).filter { !$0.isEmpty }.joined(separator: " "))
    }

    /// How many 0.1 s stretches of `samples` are louder than a quiet room.
    private static func soundFrames(in samples: ArraySlice<Float>) -> Int {
        let frame = sampleRate / 10
        return stride(from: samples.startIndex, to: samples.endIndex, by: frame).filter { start in
            let chunk = samples[start..<min(start + frame, samples.endIndex)]
            return chunk.reduce(0) { $0 + $1 * $1 } / Float(chunk.count) > 0.005 * 0.005
        }.count
    }

    /// Where to end a piece: the middle of the quietest 0.2 s in its last 3 seconds, so no word is cut in two.
    /// Unless `force`d, only when that stretch is clearly quieter than the piece overall, i.e. a real pause.
    static func pause(in samples: [Float], force: Bool) -> Int? {
        let window = sampleRate / 5, step = sampleRate / 50
        let searchFrom = max(0, samples.count - 3 * sampleRate)
        var energyBefore = [Float](repeating: 0, count: samples.count - searchFrom + 1)
        for i in searchFrom..<samples.count {
            energyBefore[i - searchFrom + 1] = energyBefore[i - searchFrom] + samples[i] * samples[i]
        }
        var quietest: (middle: Int, energy: Float)?
        var start = 0
        while start + window < energyBefore.count {
            let energy = energyBefore[start + window] - energyBefore[start]
            if energy < quietest?.energy ?? .infinity { quietest = (searchFrom + start + window / 2, energy) }
            start += step
        }
        guard let quietest else { return nil }
        if force { return quietest.middle }
        let averageWindowEnergy = samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count) * Float(window)
        return quietest.energy < 0.2 * averageWindowEnergy ? quietest.middle : nil
    }
}
