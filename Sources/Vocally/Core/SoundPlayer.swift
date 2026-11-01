import AVFoundation

/// Plays the start, stop and cancel sounds without holding anything up. Getting a sound going can take over half a
/// second while a Bluetooth headset switches between its microphone and music modes; on the main thread that froze
/// the pill and delayed the transcription, so the sounds have a queue of their own.
final class SoundPlayer: @unchecked Sendable {
    enum Sound: String {
        case start = "Tink"
        case stop = "Pop"
        case cancel = "Funk"
    }

    private let queue = DispatchQueue(label: "com.saifullahkhan.vocally.sounds", qos: .userInitiated)
    /// Loaded the first time each sound plays; only used on `queue`.
    private var players: [Sound: AVAudioPlayer] = [:]

    func play(_ sound: Sound) {
        queue.async { [self] in
            if players[sound] == nil {
                players[sound] = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: "/System/Library/Sounds/\(sound.rawValue).aiff"))
            }
            guard let player = players[sound] else { return }
            player.currentTime = 0
            player.play()
        }
    }
}
