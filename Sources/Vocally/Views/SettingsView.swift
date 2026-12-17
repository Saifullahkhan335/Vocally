import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var controller: DictationController
    /// Read when the view appears. Not as the initial value: that's worked out every time the view is recreated, and
    /// asking the system each time made Vocally call it several times a second while recording.
    @State private var launchAtLogin = false

    var body: some View {
        Form {
            Section {
                Picker("Global hotkey", selection: $controller.hotkeyID) {
                    ForEach(HotkeyPreset.all) { Text($0.label).tag($0.id) }
                }
                Picker("Behavior", selection: $controller.hotkeyMode) {
                    ForEach(HotkeyMode.allCases) { Text($0.label).tag($0.rawValue) }
                }
                Toggle(isOn: $controller.doubleTapFn) {
                    Text("Double-press fn \(Image(systemName: "globe")) to start, and again to stop")
                }
            } header: {
                Text("Shortcut")
            } footer: {
                footnote("Shortcuts work in every app. If a single fn press also opens the emoji picker or switches your input language, set System Settings → Keyboard → “Press \(Image(systemName: "globe")) key to” → “Do Nothing”.")
            }

            Section {
                Picker("Model", selection: $controller.modelID) {
                    ForEach(WhisperModel.all) { Text("\($0.name) (\($0.size))").tag($0.id) }
                }
                .disabled(controller.phase.isBusy || controller.phase == .recording)
                Picker("Spoken language", selection: $controller.languageID) {
                    ForEach(SpokenLanguage.all) { Text($0.name).tag($0.id) }
                }
            } header: {
                Text("Transcription")
            } footer: {
                footnote("Larger models are more accurate but take longer. A new model downloads the first time you pick it.")
            }

            Section {
                Toggle("Paste into the active app automatically", isOn: $controller.autoPaste)
                Toggle("Restore my clipboard after pasting", isOn: $controller.restoreClipboard)
                    .disabled(!controller.autoPaste)
            } header: {
                Text("Output")
            } footer: {
                footnote("When pasting is off, or Vocally doesn't have Accessibility access, your words are copied to the clipboard instead.")
            }

            Section {
                Toggle("Play start/stop sounds", isOn: $controller.playSounds)
                Toggle("Pause music and videos while I speak", isOn: $controller.pauseMedia)
                Toggle("Show floating indicator while recording", isOn: $controller.showOverlay)
                Toggle("Live preview of my words as I speak", isOn: $controller.livePreview)
                    .disabled(!controller.showOverlay)
            } header: {
                Text("Feedback")
            } footer: {
                footnote("Live preview shows what you're saying above the indicator while you talk. Turn it off to keep the screen clear; your words are still typed out when you stop.")
            }

            Section {
                Toggle("Show the pill at all times", isOn: $controller.alwaysShowPill)
                if controller.alwaysShowPill, controller.pillSnoozed, let until = controller.pillHiddenUntil {
                    HStack {
                        Text("Hidden until \(until.formatted(date: .omitted, time: .shortened))")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Show Now") { controller.unsnoozePill() }
                    }
                }
                Picker("Position", selection: $controller.pillPosition) {
                    ForEach(PillPosition.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("Size", selection: $controller.pillSize) {
                    ForEach(PillSize.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                LabeledContent("Opacity") {
                    HStack {
                        Slider(value: $controller.pillOpacity, in: 0.4...1)
                        Text(controller.pillOpacity, format: .percent.precision(.fractionLength(0)))
                            .monospacedDigit()
                            .frame(width: 40, alignment: .trailing)
                    }
                }
                Toggle("Hide the pill from screen sharing and screenshots", isOn: $controller.hideFromScreenCapture)
            } header: {
                Text("Pill")
            } footer: {
                footnote("When it's always shown, click the pill to start dictating. Drag it to the left or right edge of the screen to move it, or right-click it to hide it for an hour.")
            }
            .disabled(!controller.showOverlay)

            Section("General") {
                Toggle("Launch Vocally at login", isOn: Binding(get: { launchAtLogin }, set: setLaunchAtLogin))
                Toggle("Show Vocally in the Dock", isOn: $controller.showInDock)
                PermissionsList(compact: false)
            }
        }
        .formStyle(.grouped)
        .onAppear { launchAtLogin = SMAppService.mainApp.status == .enabled }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            launchAtLogin = enabled
        } catch {
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }

    private func footnote(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
