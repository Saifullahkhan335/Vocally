import SwiftUI

struct MenuBarView: View {
    @EnvironmentObject var controller: DictationController
    @EnvironmentObject var history: HistoryStore
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    private var recording: Bool { controller.phase == .recording }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            HStack(spacing: 10) {
                AppGlyph(size: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Vocally").font(.headline)
                    Text(controller.model.name).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: Theme.Spacing.sm)
                StatusBadge(phase: controller.phase)
            }

            status

            Button {
                controller.toggleRecording(from: .menuBar)
                // Close the popover and hand focus back to the app being dictated into.
                NSApp.deactivate()
            } label: {
                Label(buttonTitle, systemImage: recording ? "stop.fill" : "mic.fill")
            }
            .buttonStyle(FilledButtonStyle(recording: recording))
            .disabled(controller.phase.isBusy)

            if controller.phase == .ready {
                ShortcutHint()
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
            }

            if let notice = controller.lastNotice {
                Label(notice, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !controller.micGranted || !controller.accessibilityGranted {
                PermissionsList(compact: true)
                    .padding(Theme.Spacing.sm)
                    .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
            }

            if let recent = history.items.first {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Last dictation").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        Spacer()
                        Text(recent.date.formatted(date: Calendar.current.isDateInToday(recent.date) ? .omitted : .abbreviated,
                                                   time: .shortened))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text(recent.text)
                        .font(.callout)
                        .lineLimit(4)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    CopyButton(text: recent.text)
                        .buttonStyle(.link)
                        .font(.caption)
                }
            }

            Divider()

            HStack(spacing: 2) {
                Button {
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                } label: {
                    Label("Open Vocally", systemImage: "macwindow")
                }
                Spacer()
                Button {
                    openSettings()
                    NSApp.activate(ignoringOtherApps: true)
                } label: {
                    Label("Settings", systemImage: "gearshape").labelStyle(.iconOnly)
                }
                .help("Settings")
                Button {
                    NSApp.terminate(nil)
                } label: {
                    Label("Quit Vocally", systemImage: "power").labelStyle(.iconOnly)
                }
                .help("Quit Vocally")
            }
            .buttonStyle(SubtleButtonStyle())
        }
        .padding(Theme.Spacing.lg)
        .frame(width: 300)
    }

    private var buttonTitle: String {
        switch controller.phase {
        case .recording: "Stop & Paste"
        case .transcribing: "Transcribing…"
        default: "Start Dictation"
        }
    }

    @ViewBuilder
    private var status: some View {
        switch controller.phase {
        case .loadingModel(let p):
            VStack(alignment: .leading, spacing: 6) {
                if p > 0 && p < 1 {
                    ProgressView(value: p)
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
                Text(controller.statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        case .failed(let message):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.yellow)
                    .accessibilityHidden(true)
                Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
        default:
            EmptyView()
        }
    }
}
