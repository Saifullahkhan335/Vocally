import Carbon.HIToolbox
import Foundation

/// A Whisper model variant hosted in `argmaxinc/whisperkit-coreml`.
struct WhisperModel: Identifiable, Hashable {
    let id: String
    let name: String
    let size: String
    let detail: String

    static let all: [WhisperModel] = [
        .init(id: "openai_whisper-tiny", name: "Tiny", size: "~75 MB", detail: "Fastest, lowest accuracy"),
        .init(id: "openai_whisper-base", name: "Base", size: "~145 MB", detail: "Fast, good for short dictation"),
        .init(id: "openai_whisper-base.en", name: "Base (English)", size: "~145 MB", detail: "English only, a bit more accurate"),
        .init(id: "openai_whisper-small_216MB", name: "Small", size: "~216 MB", detail: "Balanced speed and accuracy"),
        .init(id: "openai_whisper-small.en_217MB", name: "Small (English)", size: "~217 MB", detail: "English only, balanced"),
        .init(id: "openai_whisper-large-v3-v20240930_turbo_632MB", name: "Large v3 Turbo", size: "~632 MB", detail: "Best accuracy, needs M1 or newer"),
    ]

    static let defaultID = "openai_whisper-base"

    static func named(_ id: String) -> WhisperModel {
        all.first { $0.id == id } ?? all[1]
    }
}

/// How the global hotkey drives recording.
enum HotkeyMode: String, CaseIterable, Identifiable {
    case holdToTalk
    case toggle

    var id: String { rawValue }

    var label: String {
        switch self {
        case .holdToTalk: "Hold to talk"
        case .toggle: "Press to start / stop"
        }
    }
}

/// A selectable global shortcut.
struct HotkeyPreset: Identifiable, Hashable {
    let id: String
    let label: String
    let keyCode: UInt32
    let modifiers: UInt32

    static let all: [HotkeyPreset] = [
        .init(id: "opt-space", label: "⌥ Space", keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey)),
        .init(id: "ctrl-opt-space", label: "⌃⌥ Space", keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey)),
        .init(id: "cmd-shift-space", label: "⌘⇧ Space", keyCode: UInt32(kVK_Space), modifiers: UInt32(cmdKey | shiftKey)),
        .init(id: "ctrl-opt-d", label: "⌃⌥ D", keyCode: UInt32(kVK_ANSI_D), modifiers: UInt32(controlKey | optionKey)),
        .init(id: "f5", label: "F5", keyCode: UInt32(kVK_F5), modifiers: 0),
    ]

    static let defaultID = "opt-space"

    static func named(_ id: String) -> HotkeyPreset {
        all.first { $0.id == id } ?? all[0]
    }
}

/// Spoken languages offered in Settings. `nil` code means auto-detect.
struct SpokenLanguage: Identifiable, Hashable {
    let code: String?
    let name: String
    var id: String { code ?? "auto" }

    static let all: [SpokenLanguage] = [
        .init(code: nil, name: "Auto-detect"),
        .init(code: "en", name: "English"),
        .init(code: "ur", name: "Urdu"),
        .init(code: "hi", name: "Hindi"),
        .init(code: "ar", name: "Arabic"),
        .init(code: "es", name: "Spanish"),
        .init(code: "fr", name: "French"),
        .init(code: "de", name: "German"),
        .init(code: "it", name: "Italian"),
        .init(code: "pt", name: "Portuguese"),
        .init(code: "tr", name: "Turkish"),
        .init(code: "zh", name: "Chinese"),
        .init(code: "ja", name: "Japanese"),
        .init(code: "ko", name: "Korean"),
    ]
}

enum PrefKey {
    static let model = "modelID"
    static let hotkey = "hotkeyID"
    static let hotkeyMode = "hotkeyMode"
    static let doubleTapFn = "doubleTapFn"
    static let language = "languageCode"
    static let autoPaste = "autoPaste"
    static let restoreClipboard = "restoreClipboard"
    static let playSounds = "playSounds"
    static let pauseMedia = "pauseMedia"
    static let showOverlay = "showOverlay"
    static let livePreview = "livePreview"
    static let alwaysShowPill = "alwaysShowPill"
    static let pillPosition = "pillPosition"
    static let pillSize = "pillSize"
    static let pillOpacity = "pillOpacity"
    static let pillHiddenUntil = "pillHiddenUntil"
    static let hideFromCapture = "hideFromScreenCapture"
    static let showInDock = "showInDock"
}

/// Where along the bottom of the screen the pill sits. Dragging it to an edge picks one.
enum PillPosition: String, CaseIterable, Identifiable {
    case left, center, right

    var id: String { rawValue }
    var label: String {
        switch self {
        case .left: "Left"
        case .center: "Center"
        case .right: "Right"
        }
    }
}

enum PillSize: String, CaseIterable, Identifiable {
    case small, medium, large

    var id: String { rawValue }
    var label: String {
        switch self {
        case .small: "Small"
        case .medium: "Medium"
        case .large: "Large"
        }
    }
    var scale: CGFloat {
        switch self {
        case .small: 0.85
        case .medium: 1
        case .large: 1.2
        }
    }
}

enum AppPaths {
    static var support: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = base.appendingPathComponent("Vocally", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static var models: URL { support.appendingPathComponent("Models", isDirectory: true) }
    static var history: URL { support.appendingPathComponent("history.json") }
}
