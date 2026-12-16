import Foundation
import os
import WhisperKit

private let log = Logger(subsystem: "com.saifullahkhan.vocally", category: "transcription")

/// Owns the local Whisper model: downloading, loading and transcribing.
actor Transcriber {
    private var whisper: WhisperKit?
    private(set) var loadedModelID: String?
    private var requestedModelID: String?

    nonisolated static func localFolder(for modelID: String) -> URL {
        AppPaths.models
            .appendingPathComponent("models/argmaxinc/whisperkit-coreml", isDirectory: true)
            .appendingPathComponent(modelID, isDirectory: true)
    }

    /// True only when every part's weights are on disk: an interrupted download leaves the folders behind
    /// without them, and such a model fails to load until the download is finished.
    nonisolated static func isDownloaded(_ modelID: String) -> Bool {
        let folder = localFolder(for: modelID)
        return ["AudioEncoder", "MelSpectrogram", "TextDecoder"].allSatisfy { part in
            let weights = folder.appendingPathComponent("\(part).mlmodelc/weights/weight.bin")
            return FileManager.default.fileExists(atPath: weights.path)
        }
    }

    nonisolated static func deleteModel(_ modelID: String) throws {
        try FileManager.default.removeItem(at: localFolder(for: modelID))
    }

    /// Downloads the model if needed, then loads it into memory.
    func load(modelID: String, onProgress: @escaping @Sendable (Double) -> Void) async throws {
        if loadedModelID == modelID, whisper != nil { return }
        whisper = nil
        loadedModelID = nil
        requestedModelID = modelID

        let folder: URL
        if Self.isDownloaded(modelID) {
            folder = Self.localFolder(for: modelID)
        } else {
            folder = try await WhisperKit.download(variant: modelID, downloadBase: AppPaths.models) { progress in
                onProgress(progress.fractionCompleted)
            }
        }

        let config = WhisperKitConfig(
            modelFolder: folder.path,
            tokenizerFolder: AppPaths.models,
            verbose: false,
            logLevel: .error,
            prewarm: false,
            load: true,
            download: false
        )
        let loaded = try await WhisperKit(config)
        // A newer load may have started while this one was suspended; don't let a stale model win.
        guard requestedModelID == modelID else { throw CancellationError() }
        whisper = loaded
        loadedModelID = modelID
    }

    /// Transcribes `samples`. `prompt` is what was said just before, if anything: Whisper reads the end of it as
    /// context, so the text carries on in the same style, with punctuation and capitals, instead of starting over.
    /// A `quick` pass takes Whisper's first try, for a preview that's replaced moments later anyway.
    func transcribe(_ samples: [Float], language: String?, prompt: String = "", quick: Bool = false) async throws -> String {
        guard let whisper else { throw TranscriberError.notLoaded }
        var options = DecodingOptions(
            task: .transcribe,
            language: language,
            temperature: 0,
            usePrefillPrompt: language != nil,
            detectLanguage: language == nil,
            skipSpecialTokens: true,
            withoutTimestamps: true
        )
        // When a result looks unlikely, Whisper decodes it again at higher temperatures. Previews kept doing that
        // two or three times, taking twice as long and leaving the words on screen further behind.
        if quick { options.temperatureFallbackCount = 0 }
        if !prompt.isEmpty, let tokenizer = whisper.tokenizer {
            let tokens = tokenizer.encode(text: " " + prompt.suffix(200)).filter { $0 < tokenizer.specialTokens.specialTokenBegin }
            // Whisper only reads a prompt when its starting tokens are filled in up front. Each prompt token
            // costs a decoder step, and the last dozen or so words are enough to carry the style over.
            options.usePrefillPrompt = true
            options.promptTokens = Array(tokens.suffix(16))
        }
        let results = try await whisper.transcribe(audioArray: samples, decodeOptions: options)
        if let timings = results.first?.timings {
            log.notice("""
            \(Double(samples.count) / 16_000, format: .fixed(precision: 1)) s of audio took \(timings.fullPipeline, format: .fixed(precision: 2)) s: \
            encoding \(timings.encoding, format: .fixed(precision: 2)) s, decoding \(timings.decodingLoop, format: .fixed(precision: 2)) s \
            at \(timings.tokensPerSecond, format: .fixed(precision: 0)) tokens/s, \(Int(timings.totalDecodingFallbacks)) retries
            """)
        }
        let text = results.map(\.text).joined(separator: " ")
        return Self.clean(text)
    }

    /// Strips Whisper's notes about sounds, such as "[BLANK_AUDIO]" or "(upbeat music)", and collapses whitespace.
    /// Other text in brackets was dictated, as in "(see above)", and stays.
    static func clean(_ text: String) -> String {
        var out = text.replacingOccurrences(of: soundNote, with: "", options: .regularExpression)
        out = out.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A note Whisper writes in place of a sound: an all-caps tag in square brackets ("[BLANK_AUDIO]"), or up to four
    /// words in brackets of either kind, one of them a sound ("(laughs)", "[Music]", "(birds chirping)").
    private static let soundNote: String = {
        let sounds = [
            "music", "musical", "humming", "hums", "whistling", "applause", "clapping", "cheering",
            "laugh", "laughs", "laughing", "laughter", "chuckle", "chuckles", "chuckling", "giggles", "giggling",
            "sigh", "sighs", "sighing", "cough", "coughs", "coughing", "sneeze", "sneezes", "sniffs", "sniffing",
            "breathing", "breathes", "exhales", "inhales", "gasps", "groans", "clears throat", "silence",
            "inaudible", "unintelligible", "indistinct", "mumbling", "mumbles", "noise", "noises", "static",
            "beep", "beeps", "beeping", "typing", "clicking", "keyboard", "chirping", "barking", "thunder",
            "footsteps", "knocking", "ringing", "whooshing", "whoosh", "rustling",
        ].joined(separator: "|")
        let word = #"[\p{L}'-]+"#
        let note = #"(?i:\b(?:\#(sounds))\b)"#
        let words = #"(?:\#(word) ){0,3}\#(word)"#
        let tag = #"\[[A-Z_ ]+\]"#
        let bracketed = #"[(\[] ?(?=\#(words) ?[)\]])(?=[^)\]]*\#(note))\#(words) ?[)\]]"#
        return "\(tag)|\(bracketed)"
    }()
}

enum TranscriberError: LocalizedError {
    case notLoaded

    var errorDescription: String? {
        "The speech model isn't loaded yet."
    }
}
