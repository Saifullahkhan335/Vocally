import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Puts text into the frontmost app by pasting it, optionally restoring the previous clipboard.
enum TextInserter {
    static var hasAccessibility: Bool { AXIsProcessTrusted() }

    /// Shows the system prompt that sends the user to Privacy & Security → Accessibility.
    static func requestAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    /// Removes Vocally from the Accessibility list. An entry saved for an earlier build stays switched on
    /// in System Settings but no longer applies, so clearing it lets the user grant access afresh.
    static func resetAccessibility() {
        guard let bundleID = Bundle.main.bundleIdentifier else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        process.arguments = ["reset", "Accessibility", bundleID]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return }
        process.waitUntilExit()
    }

    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    static func openMicrophoneSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    static func copy(_ text: String) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(text, forType: .string)
    }

    /// Returns `true` if the text was pasted, `false` if it was only copied to the clipboard.
    @discardableResult
    static func insert(_ text: String, restoreClipboard: Bool, after delay: TimeInterval = 0.08) -> Bool {
        let board = NSPasteboard.general
        let saved = restoreClipboard ? snapshot(board) : []

        copy(text)
        guard hasAccessibility else { return false }

        // Give the pasteboard and the target app a moment to settle before sending ⌘V.
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            postPaste()
        }

        if restoreClipboard, !saved.isEmpty {
            let changeCount = board.changeCount
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                // Leave the clipboard alone if something else changed it in the meantime.
                guard board.changeCount == changeCount else { return }
                board.clearContents()
                board.writeObjects(saved)
            }
        }
        return true
    }

    /// Sends a full ⌘ down, V down, V up, ⌘ up sequence, like a real keypress.
    private static func postPaste() {
        // Flags are set explicitly so a still-held key (e.g. the Option of ⌥Space) can't turn this into ⌥⌘V.
        let source = CGEventSource(stateID: .hidSystemState)
        let cmdKey = CGKeyCode(kVK_Command)
        let vKey = CGKeyCode(kVK_ANSI_V)

        let events: [(CGKeyCode, Bool, CGEventFlags)] = [
            (cmdKey, true, .maskCommand),
            (vKey, true, .maskCommand),
            (vKey, false, .maskCommand),
            (cmdKey, false, []),
        ]
        for (key, isDown, flags) in events {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: isDown) else { continue }
            event.flags = flags
            event.post(tap: .cghidEventTap)
            usleep(2_000)
        }
    }

    private static func snapshot(_ board: NSPasteboard) -> [NSPasteboardItem] {
        (board.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) { copy.setData(data, forType: type) }
            }
            return copy
        }
    }
}
