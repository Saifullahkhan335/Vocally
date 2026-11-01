import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Puts text into an app by pasting it, optionally restoring the previous clipboard.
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

    /// Returns `true` if the text is being pasted into `app`, `false` if it was only copied to the clipboard.
    /// If `app` isn't frontmost by the time of the paste, nothing is pasted: `missed` is called and the text
    /// stays on the clipboard.
    @discardableResult
    static func insert(_ text: String, into app: NSRunningApplication, restoreClipboard: Bool,
                       after delay: TimeInterval = 0.08, missed: @escaping @MainActor () -> Void) -> Bool {
        let board = NSPasteboard.general
        let saved = restoreClipboard ? snapshot(board) : []

        copy(text)
        guard hasAccessibility else { return false }
        let changeCount = board.changeCount

        // Give the pasteboard and the target app a moment to settle before sending ⌘V.
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            // Never paste into another app, e.g. when the one dictation started in couldn't be brought back.
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else {
                return MainActor.assumeIsolated { missed() }
            }
            postPaste()
            guard !saved.isEmpty else { return }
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

/// The app and window that had keyboard focus when dictation started. The transcript goes back there, even if the
/// user clicked into another app or window meanwhile, e.g. on another screen. Finding the window needs
/// Accessibility access; without it only the app is brought back.
final class PasteTarget {
    let app: NSRunningApplication
    /// Looked up in the background, because a busy app can take a while to answer and the pill shouldn't wait for it.
    /// Only used on the main thread.
    private var window: AXUIElement?

    /// A busy or hung app mustn't hold dictation up for long.
    private static let timeout: Float = 0.25

    init(app: NSRunningApplication) {
        self.app = app
        DispatchQueue.global(qos: .userInitiated).async { [weak self, app] in
            let window = Self.focusedWindow(of: Self.element(for: app))
            if let window { AXUIElementSetMessagingTimeout(window, Self.timeout) }
            DispatchQueue.main.async { self?.window = window }
        }
    }

    /// Brings the app, and the window dictation started in, back to the front if the user moved away from them.
    /// Returns whether anything changed, in which case the app needs a moment before it takes the paste.
    func bringBack() -> Bool {
        let element = Self.element(for: app)
        var changed = false
        // Another window of the same app, e.g. one on the other screen: make the original one main and raise it.
        if let window, let current = Self.focusedWindow(of: element), !CFEqual(current, window) {
            AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            changed = true
        }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != app.processIdentifier {
            app.activate()
            // Recent macOS may ignore activation requests from an app in the background, so also ask through
            // Accessibility.
            AXUIElementSetAttributeValue(element, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            changed = true
        }
        return changed
    }

    private static func element(for app: NSRunningApplication) -> AXUIElement {
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, timeout)
        return element
    }

    private static func focusedWindow(of app: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }
}
