# Vocally

Private, offline voice dictation for macOS. Hold a shortcut, speak, let go, and your words are typed into whatever app you're using. Speech recognition runs locally with [WhisperKit](https://github.com/argmaxinc/WhisperKit) (OpenAI Whisper on the Apple Neural Engine). No audio ever leaves your Mac.

- **Menu bar icon** with status, a start/stop button and your last dictation
- **Main window** with a Dictate screen, searchable History, Model manager and Settings
- **Global hotkey** (default **⌥ Space**), hold-to-talk or press-to-toggle
- **Double-press Fn (🌐)** to start dictating, and double-press again to stop (Settings → Shortcut). If a single Fn press also opens the emoji picker or switches language, set System Settings → Keyboard → "Press 🌐 key to" → "Do Nothing"
- **Cancel** a dictation with **Esc** or the ✕ on the floating pill — nothing is pasted, and it also stops a transcription that is already running
- **Move** the floating pill by dragging it anywhere on the screen; it stays there. Settings → Pill puts it back at the bottom left, center or right
- **Auto-paste** back into the app and window you started in, even if you click somewhere else (say, on another screen) while speaking, restoring your previous clipboard afterwards
- Floating "Listening…" indicator that shows your words as you speak (Settings → Feedback), on whichever screen your pointer is on, start/stop sounds, launch at login
- Choice of Whisper models from Tiny (fastest) to Large v3 Turbo (most accurate)

## Requirements

- Apple Silicon Mac, macOS 14 Sonoma or later
- Xcode 15+ (for building)
- Internet once, to download the speech model the first time you pick one

## Install

```sh
make install      # builds, moves the app to /Applications and launches
```

Other targets:

| Command        | What it does                                  |
| -------------- | --------------------------------------------- |
| `make app`     | Build `dist/Vocally.app`                      |
| `make dmg`     | Build `dist/Vocally.dmg` (drag-to-Applications)|
| `make run`     | Build and launch from `dist/` without installing |
| `make clean`   | Remove build output                           |

## Install on another Mac

Run `make dmg` and copy `dist/Vocally.dmg` to the other Mac (Apple Silicon, macOS 14 or later). Each Mac downloads its own speech model.

1. Open the DMG and drag **Vocally** onto **Applications**.
2. Open Vocally from Applications. macOS says *"Vocally.app" Not Opened* because the app isn't notarized by Apple (that needs a paid Apple Developer ID). Click **Done**.
3. Open System Settings → Privacy & Security, scroll down to *"Vocally.app" was blocked to protect your Mac*, click **Open Anyway** and enter your password, then click **Open Anyway** again.

From then on Vocally opens normally. Instead of steps 2–3 you can run `xattr -dr com.apple.quarantine /Applications/Vocally.app` in Terminal. Each new build you copy over needs this once more.

## First launch

1. **Microphone**: allow it when macOS asks.
2. **Accessibility**: click *Grant* in Vocally, then turn on **Vocally** under System Settings → Privacy & Security → Accessibility. Vocally needs this to paste for you. Without it, transcripts are copied to the clipboard instead.
3. Wait for the model download to finish (shown in the menu bar and window). The Base model is ~145 MB.

Then click into any text field, hold **⌥ Space**, speak, and release.

> **Rebuilding and Accessibility:** builds are ad-hoc signed unless an Apple Development / Developer ID certificate is in your keychain. With ad-hoc signing, macOS treats each rebuild as a new app: Vocally can still look switched on under Accessibility while macOS ignores it. Vocally handles this itself: when it starts without Accessibility access it clears the outdated entry and asks again, so you just switch it back on, and it restarts itself to pick up the change. Set `VOCALLY_SIGN_IDENTITY` to choose a specific certificate.

## Where things live

- Models: `~/Library/Application Support/Vocally/Models`
- History: `~/Library/Application Support/Vocally/history.json`

## Project layout

```
Sources/Vocally/
  App/VocallyApp.swift          App entry: main window, menu bar extra, settings scene
  Core/DictationController.swift  App state; ties everything together
  Core/AudioRecorder.swift      Mic capture → 16 kHz mono Float32
  Core/Transcriber.swift        WhisperKit download / load / transcribe
  Core/HotkeyManager.swift      Global shortcut via Carbon (press + release)
  Core/TextInserter.swift       Clipboard + ⌘V paste into the frontmost app
  Core/HistoryStore.swift       Persisted transcript history
  Core/Preferences.swift        Models, hotkeys, languages, paths
  Views/                        SwiftUI views and the floating overlay
  Views/Theme.swift             Brand colours, spacing, motion and shared UI pieces
Resources/                      Info.plist, entitlements
scripts/build-app.sh            Builds, bundles, signs, optionally makes a DMG
scripts/make-icon.swift         Renders the app icon
```

Open `Package.swift` in Xcode to edit and debug.
