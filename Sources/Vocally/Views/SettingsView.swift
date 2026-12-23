import ServiceManagement
import SwiftUI

/// The pages of Settings: tabs in the Settings window, a segmented control in the main window.
enum SettingsPage: String, CaseIterable, Identifiable {
    case general, dictation, pill

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .dictation: "Dictation"
        case .pill: "Pill"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .dictation: "mic"
        case .pill: "capsule"
        }
    }

    /// Remembered, so both places open where you left off.
    static let storageKey = "settingsPage"
}

/// Settings inside the main window, with the pages in a segmented control in the toolbar.
struct SettingsView: View {
    @AppStorage(SettingsPage.storageKey) private var page: SettingsPage = .general

    var body: some View {
        SettingsPageView(page: page)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("Settings page", selection: $page) {
                        ForEach(SettingsPage.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
            }
    }
}

/// The Settings window (⌘,), with the pages as toolbar tabs like other Mac apps.
struct SettingsWindow: View {
    @AppStorage(SettingsPage.storageKey) private var page: SettingsPage = .general

    var body: some View {
        TabView(selection: $page) {
            ForEach(SettingsPage.allCases) { item in
                SettingsPageView(page: item)
                    .tabItem { Label(item.title, systemImage: item.symbol) }
                    .tag(item)
            }
        }
        .frame(width: 540, height: 560)
    }
}

struct SettingsPageView: View {
    let page: SettingsPage

    var body: some View {
        Form {
            switch page {
            case .general: GeneralSettings()
            case .dictation: DictationSettings()
            case .pill: PillSettings()
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - General

private struct GeneralSettings: View {
    @EnvironmentObject var controller: DictationController
    /// Read when the view appears. Not as the initial value: that's worked out every time the view is recreated, and
    /// asking the system each time made Vocally call it several times a second while recording.
    @State private var launchAtLogin = false

    private var permissionsMissing: Bool { !controller.micGranted || !controller.accessibilityGranted }

    var body: some View {
        // Missing access stops dictation working, so it goes first; once granted, it moves to the bottom.
        if permissionsMissing { permissions }

        Section {
            Toggle(isOn: Binding(get: { launchAtLogin }, set: setLaunchAtLogin)) {
                SettingLabel("Launch Vocally at login", symbol: "power", color: .gray)
            }
            Toggle(isOn: $controller.showInDock) {
                SettingLabel("Show Vocally in the Dock", symbol: "dock.rectangle", color: .gray)
            }
        } header: {
            Text("Startup")
        }
        .onAppear { launchAtLogin = SMAppService.mainApp.status == .enabled }

        Section {
            Toggle(isOn: $controller.autoPaste) {
                SettingLabel("Paste into the active app", symbol: "doc.on.clipboard", color: .blue)
            }
            Toggle(isOn: $controller.restoreClipboard) {
                SettingLabel("Restore my clipboard after pasting", symbol: "arrow.uturn.backward", color: .blue)
            }
            .disabled(!controller.autoPaste)
        } header: {
            Text("Output")
        } footer: {
            SettingsFootnote("When pasting is off, or Vocally doesn't have Accessibility access, your words are copied to the clipboard instead.")
        }

        Section {
            Toggle(isOn: $controller.playSounds) {
                SettingLabel("Play start and stop sounds", symbol: "speaker.wave.2.fill", color: .pink)
            }
            Toggle(isOn: $controller.pauseMedia) {
                SettingLabel("Pause music and videos while I speak", symbol: "pause.fill", color: .pink)
            }
        } header: {
            Text("Sound")
        }

        if !permissionsMissing { permissions }
    }

    private var permissions: some View {
        Section {
            PermissionsList(compact: false)
        } header: {
            Text("Permissions")
        } footer: {
            if permissionsMissing {
                SettingsFootnote("macOS asks you to switch Vocally on in System Settings → Privacy & Security. After an update you may need to switch it on again.")
            }
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            launchAtLogin = enabled
        } catch {
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}

// MARK: - Dictation

private struct DictationSettings: View {
    @EnvironmentObject var controller: DictationController

    var body: some View {
        Section {
            Picker(selection: $controller.hotkeyID) {
                ForEach(HotkeyPreset.all) { Text($0.label).tag($0.id) }
            } label: {
                SettingLabel("Shortcut", symbol: "command", color: .indigo)
            }
            Picker(selection: $controller.hotkeyMode) {
                ForEach(HotkeyMode.allCases) { Text($0.label).tag($0.rawValue) }
            } label: {
                SettingLabel("Behavior", symbol: "hand.tap.fill", color: .indigo)
            }
            Toggle(isOn: $controller.doubleTapFn) {
                SettingLabel(Text("Double-press fn \(Image(systemName: "globe")) to start and stop"), symbol: "globe", color: .indigo)
            }
        } header: {
            Text("Shortcut")
        } footer: {
            SettingsFootnote("Shortcuts work in every app. If a single fn press also opens the emoji picker or switches your input language, set System Settings → Keyboard → “Press \(Image(systemName: "globe")) key to” → “Do Nothing”.")
        }

        Section {
            Picker(selection: $controller.modelID) {
                ForEach(WhisperModel.all) { model in
                    Text(controller.downloadedModels.contains(model.id) || model.id == controller.modelID
                         ? model.name : "\(model.name) (\(model.size) download)")
                        .tag(model.id)
                }
            } label: {
                SettingLabel("Model", symbol: "cpu", color: .purple)
            }
            .disabled(controller.phase.isBusy || controller.phase == .recording)
            Picker(selection: $controller.languageID) {
                ForEach(SpokenLanguage.all) { Text($0.name).tag($0.id) }
            } label: {
                SettingLabel("Spoken language", symbol: "character.bubble.fill", color: .purple)
            }
        } header: {
            Text("Transcription")
        } footer: {
            SettingsFootnote("Larger models are more accurate but slower. Everything runs on your Mac; a new model downloads once, the first time you pick it.")
        }
    }
}

// MARK: - Pill

private struct PillSettings: View {
    @EnvironmentObject var controller: DictationController

    var body: some View {
        Section {
            Toggle(isOn: $controller.showOverlay) {
                SettingLabel("Show the pill while dictating", symbol: "capsule.fill", color: .orange)
            }
            Toggle(isOn: $controller.livePreview) {
                SettingLabel("Live preview of my words", symbol: "text.bubble.fill", color: .orange)
            }
            .disabled(!controller.showOverlay)
            Toggle(isOn: $controller.alwaysShowPill) {
                SettingLabel("Keep the pill on screen", symbol: "pin.fill", color: .orange)
            }
            .disabled(!controller.showOverlay)
            if controller.showOverlay, controller.alwaysShowPill, controller.pillSnoozed, let until = controller.pillHiddenUntil {
                LabeledContent {
                    Button("Show Now") { controller.unsnoozePill() }
                } label: {
                    SettingLabel("Hidden until \(until.formatted(date: .omitted, time: .shortened))", symbol: "moon.fill", color: .gray)
                }
            }
        } header: {
            Text("Floating pill")
        } footer: {
            SettingsFootnote(controller.showOverlay
                ? "Live preview shows what you're saying above the pill. When the pill stays on screen, click it to start dictating or right-click it to hide it for an hour."
                : "With the pill off, the menu bar icon still shows when Vocally is listening.")
        }

        Section {
            Picker(selection: $controller.pillPosition) {
                ForEach(PillPosition.presets) { Text($0.label).tag($0) }
                // Only there once the pill has been dragged somewhere.
                if controller.pillPosition == .custom { Text(PillPosition.custom.label).tag(PillPosition.custom) }
            } label: {
                SettingLabel("Position", symbol: "arrow.left.and.right", color: .teal)
            }
            .pickerStyle(.segmented)
            Picker(selection: $controller.pillSize) {
                ForEach(PillSize.allCases) { Text($0.label).tag($0) }
            } label: {
                SettingLabel("Size", symbol: "textformat.size", color: .teal)
            }
            .pickerStyle(.segmented)
            LabeledContent {
                HStack {
                    Slider(value: $controller.pillOpacity, in: 0.4...1)
                    Text(controller.pillOpacity, format: .percent.precision(.fractionLength(0)))
                        .monospacedDigit()
                        .frame(width: 40, alignment: .trailing)
                }
            } label: {
                SettingLabel("Opacity", symbol: "circle.lefthalf.filled", color: .teal)
            }
        } header: {
            Text("Appearance")
        } footer: {
            SettingsFootnote("Drag the pill anywhere on the screen and it stays there. Pick Left, Center or Right to put it back at the bottom.")
        }
        .disabled(!controller.showOverlay)

        Section {
            Toggle(isOn: $controller.hideFromScreenCapture) {
                SettingLabel("Hide from screen sharing and screenshots", symbol: "eye.slash.fill", color: .gray)
            }
        } header: {
            Text("Privacy")
        }
        .disabled(!controller.showOverlay)
    }
}

// MARK: - Pieces

/// A settings row title with a small coloured icon in front, like System Settings.
struct SettingLabel: View {
    let title: Text
    let symbol: String
    let color: Color

    init(_ title: String, symbol: String, color: Color) {
        self.init(Text(title), symbol: symbol, color: color)
    }

    init(_ title: Text, symbol: String, color: Color) {
        self.title = title
        self.symbol = symbol
        self.color = color
    }

    var body: some View {
        Label {
            title
        } icon: {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(color.gradient, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .accessibilityHidden(true)
        }
    }
}

private struct SettingsFootnote: View {
    let text: LocalizedStringKey

    init(_ text: LocalizedStringKey) { self.text = text }

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
