import SwiftUI

/// The panel that opens from the menu bar icon: what Vocally is doing and the button to start or stop,
/// quick language and model switches, recent dictations to copy again, and the way to the main window.
struct MenuBarView: View {
    @EnvironmentObject var controller: DictationController
    @EnvironmentObject var history: HistoryStore
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(MainWindowView.sectionKey) private var mainSection: MainWindowView.Section = .dictate

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            HStack(spacing: 10) {
                AppGlyph(size: 26)
                Text("Vocally").font(.headline)
                Spacer(minLength: Theme.Spacing.sm)
                StatusBadge(phase: controller.phase)
            }

            // Missing access stops dictation working, so it comes before the start button.
            if !controller.micGranted || !controller.accessibilityGranted {
                Module(tint: .orange) {
                    Label("Finish setting up", systemImage: "exclamationmark.shield")
                        .font(.subheadline.weight(.semibold))
                    PermissionsList(compact: true)
                }
            }

            DictationModule()

            QuickSettings(manageModels: { openMainWindow(at: .models) })

            QuickToggles()

            RecentDictations(showAll: { openMainWindow(at: .history) })

            Divider()

            HStack(spacing: 2) {
                Button {
                    openMainWindow(at: nil)
                } label: {
                    Label("Open Vocally", systemImage: "macwindow")
                }
                .keyboardShortcut("o")
                .help("Open the Vocally window (⌘O)")
                Spacer()
                Button {
                    openSettings()
                    NSApp.activate(ignoringOtherApps: true)
                } label: {
                    Label("Settings", systemImage: "gearshape").labelStyle(.iconOnly)
                }
                .keyboardShortcut(",")
                .help("Settings (⌘,)")
                Button {
                    controller.restart()
                } label: {
                    Label("Restart Vocally", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                }
                .disabled(controller.isDownloadingModel)
                .help(controller.isDownloadingModel ? "Restart Vocally (available once the model finishes downloading)" : "Restart Vocally")
                Button {
                    NSApp.terminate(nil)
                } label: {
                    Label("Quit Vocally", systemImage: "power").labelStyle(.iconOnly)
                }
                .keyboardShortcut("q")
                .help("Quit Vocally (⌘Q)")
            }
            .buttonStyle(SubtleButtonStyle())
        }
        .padding(14)
        .frame(width: 320)
        .animation(reduceMotion ? nil : Theme.Motion.standard, value: controller.phase)
        .onChange(of: controller.phase) { _, phase in
            AccessibilityNotification.Announcement(phase.shortLabel).post()
        }
    }

    /// Opens the main window, on a given section or wherever it was left.
    private func openMainWindow(at section: MainWindowView.Section?) {
        if let section { mainSection = section }
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}

// MARK: - Dictation

/// The start/stop button, or whatever is happening instead: recording, transcribing, a model download.
private struct DictationModule: View {
    @EnvironmentObject var controller: DictationController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        switch controller.phase {
        case .ready, .failed:
            ready
        case .recording:
            RecordingModule(stop: toggle)
        case .transcribing:
            Module {
                HStack(spacing: 10) {
                    Image(systemName: "waveform")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(Theme.brand)
                        .symbolEffect(.variableColor.iterative, isActive: !reduceMotion)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Transcribing…").font(.body.weight(.semibold))
                        Text("With \(controller.model.name), on this Mac")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        case .loadingModel(let p):
            Module {
                HStack(spacing: 10) {
                    Image(systemName: p > 0 && p < 1 ? "arrow.down.circle" : "cpu")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(Theme.brand)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p > 0 && p < 1 ? "Downloading \(controller.model.name)" : "Preparing \(controller.model.name)…")
                            .font(.body.weight(.semibold))
                        Text(p > 0 && p < 1
                             ? "\(Int(p * 100))% of \(controller.model.size). It downloads only once."
                             : "The first time can take a minute or two.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if p > 0 && p < 1 {
                    ProgressView(value: p)
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
            }
        case .idle:
            Module {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Starting Vocally…").font(.body.weight(.semibold))
                }
            }
        }
    }

    private var ready: some View {
        VStack(spacing: 10) {
            if case .failed(let message) = controller.phase {
                Module(tint: .yellow) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.yellow)
                            .accessibilityHidden(true)
                        Text(message)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button("Retry Loading Model") { Task { await controller.loadModel() } }
                        .controlSize(.small)
                }
            }

            Button(action: toggle) {
                Label("Start Dictation", systemImage: "mic.fill")
            }
            .buttonStyle(FilledButtonStyle())
            .keyboardShortcut(.defaultAction)
            .help("Start dictating (Return)")

            ShortcutHint()
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)

            if let notice = controller.lastNotice {
                Label(notice, systemImage: "info.circle")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func toggle() {
        controller.toggleRecording(from: .menuBar)
        // Close the panel and hand focus back to the app being dictated into.
        NSApp.deactivate()
    }
}

/// While recording: how long, a waveform of your voice, the words heard so far, and the stop button.
private struct RecordingModule: View {
    @EnvironmentObject var controller: DictationController
    let stop: () -> Void

    var body: some View {
        Module(tint: Theme.recordingTint, spacing: 10) {
            HStack(spacing: Theme.Spacing.sm) {
                Circle()
                    .fill(Theme.recordingTint)
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
                ElapsedTime(since: controller.recordingStarted)
                    .font(.system(.body, design: .rounded).weight(.semibold))
                Spacer(minLength: Theme.Spacing.sm)
                LiveWaveform(live: controller.live)
            }

            HeardWords(live: controller.live)

            Button(action: stop) {
                Label("Stop & Paste", systemImage: "stop.fill")
            }
            .buttonStyle(FilledButtonStyle(recording: true))
            .keyboardShortcut(.defaultAction)
            .help("Stop, transcribe and paste (Return)")
        }
    }
}

/// Minutes and seconds since a moment, ticking once a second.
struct ElapsedTime: View {
    let since: Date?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let seconds = max(0, Int(context.date.timeIntervalSince(since ?? context.date)))
            Text(Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond)))
                .monospacedDigit()
                .accessibilityLabel("Recording for \(seconds) seconds")
        }
    }
}

/// The words heard so far, or a prompt to start talking.
private struct HeardWords: View {
    @ObservedObject var live: LiveFeedback

    var body: some View {
        Text(live.text.isEmpty ? "Listening… speak naturally." : live.text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(2)
            .truncationMode(.head)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The last few seconds of input level as bars, newest on the right.
struct LiveWaveform: View {
    @ObservedObject var live: LiveFeedback
    var tint: Color = Theme.recordingTint
    @State private var samples = Array(repeating: Float(0), count: 30)

    var body: some View {
        HStack(spacing: 2) {
            ForEach(samples.indices, id: \.self) { i in
                Capsule()
                    .fill(tint.opacity(0.35 + 0.65 * Double(i) / Double(samples.count - 1)))
                    .frame(width: 2.5, height: 3 + 19 * CGFloat(min(1, samples[i] * 1.5)))
            }
        }
        .frame(height: 22)
        .onChange(of: live.level) { _, new in
            samples.removeFirst()
            samples.append(new)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Quick settings

/// Spoken language and model, switchable without opening Settings.
private struct QuickSettings: View {
    @EnvironmentObject var controller: DictationController
    let manageModels: () -> Void

    /// Only models already on this Mac, so a quick switch never starts a large download.
    private var models: [WhisperModel] {
        WhisperModel.all.filter { controller.downloadedModels.contains($0.id) || $0.id == controller.modelID }
    }

    private var language: String {
        SpokenLanguage.all.first { $0.id == controller.languageID }?.name ?? "Auto-detect"
    }

    var body: some View {
        HStack(spacing: Theme.Spacing.sm) {
            QuickMenu(title: "Language", value: language, systemImage: "globe") {
                Picker("Spoken language", selection: $controller.languageID) {
                    ForEach(SpokenLanguage.all) { Text($0.name).tag($0.id) }
                }
                .pickerStyle(.inline)
            }
            .help("Language you speak")

            QuickMenu(title: "Model", value: controller.model.name, systemImage: "cpu") {
                Picker("Model", selection: $controller.modelID) {
                    ForEach(models) { Text($0.name).tag($0.id) }
                }
                .pickerStyle(.inline)
                Divider()
                Button("Manage Models…", action: manageModels)
            }
            .disabled(controller.phase.isBusy || controller.phase == .recording)
            .help("Speech model; more are under Manage Models")
        }
    }
}

/// A small labelled menu button: what it sets above, the current choice below.
private struct QuickMenu<Items: View>: View {
    let title: String
    let value: String
    let systemImage: String
    @ViewBuilder var items: Items
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
        Menu {
            items
        } label: {
            HStack(spacing: Theme.Spacing.sm) {
                Image(systemName: systemImage)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.subheadline).foregroundStyle(.secondary)
                    Text(value).font(.callout.weight(.medium)).lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity)
            .background(.primary.opacity(hovering && isEnabled ? 0.09 : 0.05),
                        in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous).strokeBorder(.primary.opacity(0.08)))
            .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .opacity(isEnabled ? 1 : 0.5)
        .onHover { hovering = $0 }
        .animation(Theme.Motion.quick, value: hovering)
        .accessibilityLabel(title)
        .accessibilityValue(value)
    }
}

/// One-click switches for the settings people change most, like Control Center's buttons.
private struct QuickToggles: View {
    @EnvironmentObject var controller: DictationController

    var body: some View {
        HStack(spacing: Theme.Spacing.sm) {
            Toggle("Auto-paste", systemImage: "doc.on.clipboard", isOn: $controller.autoPaste)
                .help("Paste into the active app when you stop. When off, your words are only copied.")
            Toggle("Sounds", systemImage: "speaker.wave.2.fill", isOn: $controller.playSounds)
                .help("Play a sound when dictation starts and stops")
            Toggle("Pause media", systemImage: "pause.fill", isOn: $controller.pauseMedia)
                .help("Pause music and videos while you speak")
        }
        .toggleStyle(QuickToggleStyle())
    }
}

/// A small tile with a round icon that fills with the brand colour when on. The words say what it does and
/// "On"/"Off" is read out, so the state never depends on the colour alone.
private struct QuickToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        QuickToggle(configuration: configuration)
    }

    private struct QuickToggle: View {
        let configuration: Configuration
        @State private var hovering = false

        var body: some View {
            Button {
                configuration.isOn.toggle()
            } label: {
                VStack(spacing: 5) {
                    configuration.label
                        .labelStyle(.iconOnly)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(configuration.isOn ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
                        .frame(width: 28, height: 28)
                        .background(configuration.isOn ? AnyShapeStyle(Theme.brand) : AnyShapeStyle(.primary.opacity(0.08)),
                                    in: Circle())
                    configuration.label
                        .labelStyle(.titleOnly)
                        .font(.caption)
                        .foregroundStyle(configuration.isOn ? .primary : .secondary)
                        .lineLimit(1)
                }
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity)
                .background(.primary.opacity(hovering ? 0.09 : 0.05),
                            in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous).strokeBorder(.primary.opacity(0.08)))
                .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
            }
            .buttonStyle(PressDimButtonStyle())
            .onHover { hovering = $0 }
            .animation(Theme.Motion.quick, value: hovering)
            .animation(Theme.Motion.quick, value: configuration.isOn)
            .accessibilityRepresentation {
                Toggle(isOn: configuration.$isOn) { configuration.label }
            }
        }
    }
}

// MARK: - Recent

/// The last few dictations; clicking one copies it.
private struct RecentDictations: View {
    @EnvironmentObject var history: HistoryStore
    let showAll: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("Recent")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if !history.items.isEmpty {
                    Button("Show All", action: showAll)
                        .buttonStyle(.link)
                        .font(.subheadline)
                }
            }

            if history.items.isEmpty {
                Module {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "text.bubble")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("No dictations yet").font(.callout.weight(.medium))
                            Text("What you dictate shows up here, ready to copy again.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(history.items.prefix(3).enumerated()), id: \.element.id) { index, item in
                        if index > 0 { Divider().padding(.horizontal, 8) }
                        RecentRow(item: item)
                    }
                }
                .padding(3)
                .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: Theme.Radius.md + 1, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md + 1, style: .continuous).strokeBorder(.primary.opacity(0.08)))
            }
        }
    }
}

struct RecentRow: View {
    let item: Transcript
    @State private var hovering = false
    @State private var copiedAt: Date?

    var body: some View {
        Button {
            TextInserter.copy(item.text)
            withAnimation(Theme.Motion.quick) { copiedAt = .now }
        } label: {
            HStack(alignment: .top, spacing: Theme.Spacing.sm) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.text)
                        .font(.callout)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    if copiedAt != nil {
                        Text("Copied to the clipboard")
                            .font(.subheadline.weight(.medium))
                    } else {
                        TimelineView(.everyMinute) { _ in
                            Text(details)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: copiedAt == nil ? "doc.on.doc" : "checkmark.circle.fill")
                    .foregroundStyle(copiedAt == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.green))
                    .opacity(hovering || copiedAt != nil ? 1 : 0)
                    .contentTransition(.symbolEffect(.replace))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(.primary.opacity(hovering ? 0.07 : 0), in: RoundedRectangle(cornerRadius: Theme.Radius.md - 2, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressDimButtonStyle())
        .onHover { hovering = $0 }
        .animation(Theme.Motion.quick, value: hovering)
        .help(item.text)
        .accessibilityLabel(item.text)
        .accessibilityHint("Copies this dictation to the clipboard")
        .task(id: copiedAt) {
            guard copiedAt != nil else { return }
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            withAnimation(Theme.Motion.quick) { copiedAt = nil }
        }
    }

    private var details: String {
        let words = item.text.split(whereSeparator: \.isWhitespace).count
        let when = item.date.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))
        return "\(when) · " + (words == 1 ? "1 word" : "\(words) words")
    }
}

/// Dims a little while pressed, for rows whose highlight is drawn by the row itself.
struct PressDimButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(Theme.Motion.quick, value: configuration.isPressed)
    }
}
