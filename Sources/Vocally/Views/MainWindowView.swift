import SwiftUI
import UniformTypeIdentifiers

struct MainWindowView: View {
    enum Section: String, CaseIterable, Identifiable {
        case dictate = "Dictate"
        case history = "History"
        case models = "Models"
        case settings = "Settings"

        var id: String { rawValue }

        var symbol: String {
            switch self {
            case .dictate: "mic"
            case .history: "clock.arrow.circlepath"
            case .models: "cpu"
            case .settings: "gearshape"
            }
        }
    }

    /// Where the selected section is remembered, so the menu bar panel can open the window on History or Models.
    static let sectionKey = "mainWindowSection"

    @AppStorage(sectionKey) private var section: Section = .dictate

    var body: some View {
        NavigationSplitView {
            List(Section.allCases, selection: $section) { item in
                Label(item.rawValue, systemImage: item.symbol).tag(item)
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190)
            .safeAreaInset(edge: .bottom) { SidebarStatus() }
        } detail: {
            switch section {
            case .dictate: DictateView()
            case .history: HistoryView()
            case .models: ModelsView()
            case .settings: SettingsView().navigationTitle("Settings")
            }
        }
    }
}

/// The current state and model at the foot of the sidebar, visible from every screen.
private struct SidebarStatus: View {
    @EnvironmentObject var controller: DictationController

    var body: some View {
        HStack(spacing: 10) {
            AppGlyph(size: 26)
                .overlay(alignment: .bottomTrailing) {
                    Circle()
                        .fill(controller.phase.tint)
                        .frame(width: 9, height: 9)
                        .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 2))
                        .offset(x: 3, y: 3)
                }
            VStack(alignment: .leading, spacing: 1) {
                Text(controller.phase.shortLabel)
                    .font(.callout.weight(.medium))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(Theme.Spacing.md)
        .accessibilityElement(children: .combine)
    }

    private var detail: String {
        if case .loadingModel(let p) = controller.phase, p > 0, p < 1 {
            return "\(controller.model.name) · \(Int(p * 100))%"
        }
        return controller.model.name
    }
}

// MARK: - Dictate

struct DictateView: View {
    @EnvironmentObject var controller: DictationController
    @EnvironmentObject var history: HistoryStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(MainWindowView.sectionKey) private var section: MainWindowView.Section = .dictate

    private var permissionsMissing: Bool { !controller.micGranted || !controller.accessibilityGranted }

    var body: some View {
        ScrollView {
            VStack(spacing: Theme.Spacing.xl) {
                // What's blocking dictation comes first, above everything else.
                if permissionsMissing {
                    Card(title: "Finish setting up", systemImage: "exclamationmark.shield") {
                        PermissionsList(compact: false)
                    }
                }

                hero

                if history.items.isEmpty {
                    HowToCard()
                } else {
                    WeekStats(items: history.items)

                    Card(title: "Recent", systemImage: "clock.arrow.circlepath",
                         action: ("Show All", { section = .history })) {
                        VStack(spacing: 0) {
                            ForEach(Array(history.items.prefix(3).enumerated()), id: \.element.id) { index, item in
                                if index > 0 { Divider().padding(.horizontal, 9) }
                                RecentRow(item: item)
                            }
                        }
                        .padding(-9)
                    }
                }
            }
            .padding(Theme.Spacing.xl)
            .frame(maxWidth: 600)
            .frame(maxWidth: .infinity)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .navigationTitle("Dictate")
    }

    private var hero: some View {
        VStack(spacing: Theme.Spacing.sm) {
            RecordButton()
                .padding(Theme.Spacing.lg)

            Text(headline)
                .font(.title2.weight(.semibold))
                .multilineTextAlignment(.center)

            detail
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            if let notice = controller.lastNotice, controller.phase != .recording {
                Label(notice, systemImage: "info.circle")
                    .font(.callout)
                    .padding(.horizontal, Theme.Spacing.md)
                    .padding(.vertical, 6)
                    .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
                    .padding(.top, Theme.Spacing.xs)
            }
        }
        .frame(maxWidth: .infinity)
        .animation(reduceMotion ? nil : Theme.Motion.standard, value: controller.phase)
    }

    private var headline: String {
        switch controller.phase {
        case .idle: "Starting…"
        case .loadingModel(let p): p > 0 && p < 1 ? "Downloading \(controller.model.name)…" : "Loading \(controller.model.name)…"
        case .ready: controller.micGranted ? "Ready to dictate" : "Almost ready"
        case .recording: "Listening…"
        case .transcribing: "Transcribing…"
        case .failed: "Something went wrong"
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch controller.phase {
        case .ready:
            if controller.micGranted {
                ShortcutHint()
            } else {
                Text("Allow microphone access above, and you can start dictating.")
            }
        case .recording:
            LiveCaption(live: controller.live, started: controller.recordingStarted)
        case .transcribing:
            Text("Turning your words into text with \(controller.model.name), right here on your Mac.")
        case .loadingModel(let p):
            if p > 0 && p < 1 {
                Text("\(Int(p * 100))% of \(controller.model.size). This download happens only once.")
                    .monospacedDigit()
            } else {
                Text("Preparing the model on your Mac. The first time can take a minute or two.")
            }
        case .failed(let message):
            VStack(spacing: Theme.Spacing.md) {
                Text(message)
                Button("Retry Loading Model") { Task { await controller.loadModel() } }
            }
        case .idle:
            EmptyView()
        }
    }
}

/// While recording in the window: how long so far, the voice level, and the words heard, so you can see it's working.
private struct LiveCaption: View {
    @ObservedObject var live: LiveFeedback
    let started: Date?

    var body: some View {
        VStack(spacing: Theme.Spacing.md) {
            HStack(spacing: Theme.Spacing.sm) {
                Circle()
                    .fill(Theme.recordingTint)
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
                ElapsedTime(since: started)
                    .font(.system(.body, design: .rounded).weight(.semibold))
                    .foregroundStyle(.primary)
                LiveWaveform(live: live)
            }
            Text(live.text.isEmpty ? "Speak naturally. Click the button again when you're done." : live.text)
                .foregroundStyle(live.text.isEmpty ? .secondary : .primary)
                .lineLimit(4)
                .truncationMode(.head)
                .lineSpacing(3)
                .frame(maxWidth: 480)
                .animation(nil, value: live.text)
        }
    }
}

/// Words, average speed and time saved over the last seven days, worked out from the history.
private struct WeekStats: View {
    let items: [Transcript]

    /// A typical typing speed, to compare dictating with.
    private static let typingWPM = 40.0

    var body: some View {
        let weekAgo = Calendar.current.date(byAdding: .day, value: -7, to: .now) ?? .distantPast
        let week = items.filter { $0.date >= weekAgo }
        let words = week.reduce(0) { $0 + Self.words(in: $1.text) }
        let spoken = week.reduce(0) { $0 + $1.duration }
        let timed = items.filter { $0.duration >= 1 }
        let speed = timed.isEmpty ? 0 : Double(timed.reduce(0) { $0 + Self.words(in: $1.text) }) / (timed.reduce(0) { $0 + $1.duration } / 60)
        let saved = max(0, Double(words) / Self.typingWPM * 60 - spoken)

        HStack(spacing: Theme.Spacing.md) {
            StatTile(value: words.formatted(), label: words == 1 ? "word this week" : "words this week",
                     systemImage: "text.word.spacing")
            StatTile(value: speed > 0 ? "\(Int(speed.rounded())) wpm" : "–", label: "average speed",
                     systemImage: "speedometer",
                     help: "Words per minute while you speak, over all your dictations.")
            StatTile(value: Self.duration(saved), label: "saved this week",
                     systemImage: "hourglass",
                     help: "Compared with typing the same words at \(Int(Self.typingWPM)) words per minute.")
        }
    }

    private static func words(in text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).count
    }

    private static func duration(_ seconds: Double) -> String {
        if seconds < 60 { return "\(Int(seconds)) s" }
        if seconds < 3600 { return "\(Int(seconds / 60)) min" }
        return Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }
}

/// The three steps, shown until the first dictation.
private struct HowToCard: View {
    @EnvironmentObject var controller: DictationController

    var body: some View {
        Card(title: "How to dictate", systemImage: "lightbulb") {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                Step(number: 1) { Text("Click into any text field, in any app.") }
                Step(number: 2) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 5) {
                            Text(controller.mode == .holdToTalk ? "Hold" : "Press")
                            ShortcutKeys(label: controller.hotkey.label)
                            Text(controller.mode == .holdToTalk ? "and speak, then let go." : "and speak, then press it again.")
                        }
                        if controller.doubleTapFn {
                            HStack(spacing: 5) {
                                Text("Or double-press")
                                FnKey()
                                Text("to start, and again to stop.")
                            }
                            .foregroundStyle(.secondary)
                        }
                    }
                }
                Step(number: 3) {
                    Text("Vocally transcribes on your Mac and pastes the text for you. Your audio never leaves your Mac.")
                }
            }
        }
    }
}

/// The big start/stop button. While recording, a halo follows your voice; while a model downloads, a ring fills up.
private struct RecordButton: View {
    @EnvironmentObject var controller: DictationController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    private let size: CGFloat = 112
    private var recording: Bool { controller.phase == .recording }
    private var busy: Bool { controller.phase.isBusy }

    var body: some View {
        Button {
            controller.toggleRecording(from: .window)
        } label: {
            ZStack {
                if recording {
                    VoiceHalo(live: controller.live)
                }
                Circle()
                    .fill(recording ? Theme.recording : Theme.brand)
                    .overlay(Circle().fill(.white.opacity(hovering && !busy ? 0.12 : 0)))
                    .shadow(color: (recording ? Theme.recordingTint : Theme.brandTint).opacity(busy ? 0 : 0.3), radius: 12, y: 5)
                glyph
            }
            .frame(width: size, height: size)
            .overlay { progressRing }
            .contentShape(Circle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .disabled(busy)
        .onHover { hovering = $0 }
        .animation(Theme.Motion.quick, value: hovering)
        .accessibilityLabel(recording ? "Stop dictation" : "Start dictation")
        .help(recording ? "Stop and transcribe (⌘R)" : "Start dictating (⌘R)")
    }

    private var glyph: some View {
        Image(systemName: symbol)
            .font(.system(size: 40, weight: .semibold))
            .foregroundStyle(.white)
            .contentTransition(.symbolEffect(.replace))
            // While downloading, the ring shows progress, so the arrow stays still.
            .symbolEffect(.variableColor.iterative, isActive: busy && symbol != "arrow.down" && !reduceMotion)
            .accessibilityHidden(true)
    }

    private var symbol: String {
        switch controller.phase {
        case .recording: "stop.fill"
        case .transcribing: "waveform"
        case .loadingModel(let p): p > 0 && p < 1 ? "arrow.down" : "ellipsis"
        default: "mic.fill"
        }
    }

    @ViewBuilder
    private var progressRing: some View {
        if case .loadingModel(let p) = controller.phase, p > 0, p < 1 {
            ZStack {
                Circle().stroke(.quaternary, lineWidth: 4)
                Circle()
                    .trim(from: 0, to: p)
                    .stroke(Theme.brand, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(Theme.Motion.standard, value: p)
            }
            .padding(-10)
            .accessibilityHidden(true)
        }
    }
}

/// The halo behind the record button, growing with your voice. It follows the input level on its own, so the rest of
/// the window isn't redrawn ten times a second.
private struct VoiceHalo: View {
    @ObservedObject var live: LiveFeedback
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Circle()
            .fill(Theme.recordingTint.opacity(0.18))
            .scaleEffect(reduceMotion ? 1.18 : 1.08 + CGFloat(min(live.level, 1)) * 0.3)
            .animation(.easeOut(duration: 0.1), value: live.level)
    }
}

/// Shrinks a little while pressed; a render-only effect, so nothing around it moves.
private struct PressScaleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .animation(Theme.Motion.quick, value: configuration.isPressed)
    }
}

/// A numbered step in the brand colours.
private struct Step<Content: View>: View {
    let number: Int
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.md) {
            Text("\(number)")
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(Theme.brand, in: Circle())
                .accessibilityLabel("Step \(number)")
            content
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// "Hold ⌥ Space to talk, or double-press fn", with the keys drawn as key caps. Wraps onto two lines when narrow.
struct ShortcutHint: View {
    @EnvironmentObject var controller: DictationController
    /// Always put the Fn shortcut on its own line, for narrow places like the menu bar panel.
    var stacked = false

    var body: some View {
        Group {
            if stacked {
                twoLines
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 5) {
                        hotkey(comma: controller.doubleTapFn)
                        if controller.doubleTapFn { fn }
                    }
                    twoLines
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private var twoLines: some View {
        VStack(spacing: 6) {
            HStack(spacing: 5) { hotkey(comma: false) }
            if controller.doubleTapFn {
                HStack(spacing: 5) { fn }
            }
        }
    }

    @ViewBuilder
    private func hotkey(comma: Bool) -> some View {
        Text(controller.mode == .holdToTalk ? "Hold" : "Press").fixedSize()
        ShortcutKeys(label: controller.hotkey.label)
        Text((controller.mode == .holdToTalk ? "to talk" : "to start and stop") + (comma ? "," : "")).fixedSize()
    }

    @ViewBuilder
    private var fn: some View {
        Text("or double-press").fixedSize()
        FnKey()
    }
}

struct PermissionsList: View {
    @EnvironmentObject var controller: DictationController
    var compact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? Theme.Spacing.sm : Theme.Spacing.md) {
            row(title: "Microphone",
                detail: "Required to hear you.",
                granted: controller.micGranted,
                action: controller.requestMicrophone)
            row(title: "Accessibility",
                detail: "Lets Vocally paste into other apps. Without it, text is copied to the clipboard.",
                granted: controller.accessibilityGranted,
                action: controller.requestAccessibility)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func row(title: String, detail: String, granted: Bool, action: @escaping () -> Void) -> some View {
        if !(compact && granted) {
            HStack(alignment: compact ? .center : .firstTextBaseline, spacing: 10) {
                Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(granted ? .green : .orange)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.callout.weight(.medium))
                    if !compact {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: Theme.Spacing.sm)
                if granted {
                    Text("Allowed").font(.caption).foregroundStyle(.secondary)
                } else {
                    Button("Grant", action: action)
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                        .accessibilityLabel("Grant \(title) access")
                }
            }
        }
    }
}

// MARK: - History

struct HistoryView: View {
    @EnvironmentObject var history: HistoryStore
    @State private var search = ""
    @State private var selection = Set<UUID>()
    @State private var confirmingClear = false

    private var filtered: [Transcript] {
        search.isEmpty ? history.items : history.items.filter { $0.text.localizedCaseInsensitiveContains(search) }
    }

    /// The transcripts grouped by day, newest first.
    private var days: [(day: Date, items: [Transcript])] {
        var groups: [(day: Date, items: [Transcript])] = []
        for item in filtered {
            let day = Calendar.current.startOfDay(for: item.date)
            if groups.last?.day == day {
                groups[groups.count - 1].items.append(item)
            } else {
                groups.append((day, [item]))
            }
        }
        return groups
    }

    var body: some View {
        Group {
            if history.items.isEmpty {
                ContentUnavailableView("No dictations yet",
                                       systemImage: "waveform",
                                       description: Text("Everything you dictate shows up here, so you can copy it again later."))
            } else if filtered.isEmpty {
                ContentUnavailableView.search(text: search)
            } else {
                List(selection: $selection) {
                    ForEach(days, id: \.day) { group in
                        SwiftUI.Section(Self.title(for: group.day)) {
                            ForEach(group.items) { item in
                                HistoryRow(item: item, expanded: selection.contains(item.id), highlight: search)
                            }
                        }
                    }
                }
                .contextMenu(forSelectionType: UUID.self) { ids in
                    if !ids.isEmpty {
                        Button("Copy") { copy(ids) }
                        Divider()
                        Button("Delete", role: .destructive) { delete(ids) }
                    }
                } primaryAction: { ids in
                    copy(ids)
                }
                .onDeleteCommand { delete(selection) }
            }
        }
        .searchable(text: $search, prompt: "Search dictations")
        .navigationTitle("History")
        .navigationSubtitle(subtitle)
        .toolbar {
            Button {
                export(selection.isEmpty ? filtered : filtered.filter { selection.contains($0.id) })
            } label: { Label("Export", systemImage: "square.and.arrow.up") }
            .help(selection.isEmpty ? "Save these dictations as a text file" : "Save the selected dictations as a text file")
            .disabled(filtered.isEmpty)

            Button {
                copy(selection)
            } label: { Label("Copy", systemImage: "doc.on.doc") }
            .help("Copy the selected dictations")
            .disabled(selection.isEmpty)

            Button(role: .destructive) {
                confirmingClear = true
            } label: { Label("Clear All", systemImage: "trash") }
            .help("Delete all dictations")
            .disabled(history.items.isEmpty)
        }
        .confirmationDialog("Delete all \(history.items.count) dictations?", isPresented: $confirmingClear) {
            Button("Delete All", role: .destructive) {
                history.clear()
                selection.removeAll()
            }
        } message: {
            Text("This can't be undone.")
        }
    }

    private var subtitle: String {
        guard !history.items.isEmpty else { return "" }
        let count = history.items.count
        let words = history.items.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count }
        return (count == 1 ? "1 dictation" : "\(count.formatted()) dictations") + " · " + (words == 1 ? "1 word" : "\(words.formatted()) words")
    }

    /// Saves dictations as plain text, oldest first, each under its date and time.
    private func export(_ items: [Transcript]) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "Vocally Dictations.txt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let text = items.reversed().map { item in
            item.date.formatted(date: .abbreviated, time: .shortened) + "\n" + item.text
        }.joined(separator: "\n\n") + "\n"
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func copy(_ ids: Set<UUID>) {
        let text = filtered.filter { ids.contains($0.id) }.map(\.text).joined(separator: "\n\n")
        if !text.isEmpty { TextInserter.copy(text) }
    }

    private func delete(_ ids: Set<UUID>) {
        history.delete(ids)
        selection.subtract(ids)
    }

    private static func title(for day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        let style = Date.FormatStyle().weekday(.wide).month(.wide).day()
        return day.formatted(calendar.isDate(day, equalTo: .now, toGranularity: .year) ? style : style.year())
    }
}

private struct HistoryRow: View {
    let item: Transcript
    /// Selected, the whole text shows instead of the first three lines.
    var expanded = false
    /// The search, marked in the text like Find does.
    var highlight = ""
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Spacing.md) {
            VStack(alignment: .leading, spacing: 4) {
                Text(highlighted)
                    .lineLimit(expanded ? nil : 3)
                    .lineSpacing(2)
                    .textSelection(.enabled)
                Text(details)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Spacer(minLength: 0)
            CopyButton(text: item.text)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .opacity(hovering || expanded ? 1 : 0)
        }
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    private var highlighted: AttributedString {
        var text = AttributedString(item.text)
        let query = highlight.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return text }
        var searchRange = text.startIndex..<text.endIndex
        while let found = text[searchRange].range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) {
            text[found].backgroundColor = Color(nsColor: .findHighlightColor)
            text[found].foregroundColor = .black
            searchRange = found.upperBound..<text.endIndex
        }
        return text
    }

    private var details: String {
        let words = item.text.split(whereSeparator: \.isWhitespace).count
        return [item.date.formatted(date: .omitted, time: .shortened),
                item.duration.formatted(.number.precision(.fractionLength(1))) + " s",
                words == 1 ? "1 word" : "\(words) words",
                WhisperModel.named(item.modelID).name].joined(separator: " · ")
    }
}

// MARK: - Models

struct ModelsView: View {
    @EnvironmentObject var controller: DictationController
    @State private var pendingDelete: WhisperModel?

    var body: some View {
        Form {
            SwiftUI.Section {
                ForEach(WhisperModel.all) { model in
                    ModelRow(model: model, onDelete: { pendingDelete = model })
                }
            } footer: {
                Text("Models run entirely on your Mac. Each one downloads once from Hugging Face, the first time you use it.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Models")
        .confirmationDialog("Delete the downloaded \(pendingDelete?.name ?? "") model?",
                            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            presenting: pendingDelete) { model in
            Button("Delete", role: .destructive) { controller.deleteModel(model.id) }
        } message: { model in
            Text("This frees \(model.size) of disk space. You can download it again at any time.")
        }
    }
}

private struct ModelRow: View {
    @EnvironmentObject var controller: DictationController
    let model: WhisperModel
    let onDelete: () -> Void

    /// Relative speed and accuracy, out of 5.
    private static let ratings: [String: (speed: Int, accuracy: Int)] = [
        "openai_whisper-tiny": (5, 1),
        "openai_whisper-base": (4, 2),
        "openai_whisper-base.en": (4, 3),
        "openai_whisper-small_216MB": (3, 3),
        "openai_whisper-small.en_217MB": (3, 4),
        "openai_whisper-large-v3-v20240930_turbo_632MB": (2, 5),
    ]

    private var inUse: Bool { controller.modelID == model.id }
    private var downloaded: Bool { controller.downloadedModels.contains(model.id) }
    private var locked: Bool { controller.phase.isBusy || controller.phase == .recording }

    var body: some View {
        HStack(spacing: Theme.Spacing.md) {
            // A radio button: a downloaded model can be picked right here; others first need the Download button.
            Button {
                if !inUse { controller.modelID = model.id }
            } label: {
                Image(systemName: inUse ? "checkmark.circle.fill" : downloaded ? "circle" : "circle.dashed")
                    .font(.title3)
                    .foregroundStyle(inUse ? AnyShapeStyle(Theme.brand) : downloaded ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // The one in use stays at full colour; it just has nothing to do.
            .disabled(!inUse && (!downloaded || locked))
            .help(inUse ? "\(model.name) is in use" : downloaded ? "Use \(model.name)" : "Download \(model.name) first")
            .accessibilityLabel(inUse ? "\(model.name), in use" : "Use \(model.name)")

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(model.name).font(.body.weight(.semibold))
                    if inUse {
                        Text("In use")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Theme.brand, in: Capsule())
                    } else if downloaded {
                        Text("Downloaded")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                    }
                }
                Text(model.detail).font(.callout).foregroundStyle(.secondary)
                if let rating = Self.ratings[model.id] {
                    HStack(spacing: Theme.Spacing.lg) {
                        Meter(title: "Speed", value: rating.speed)
                        Meter(title: "Accuracy", value: rating.accuracy)
                        Text(model.size).font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.top, 2)
                }
            }

            Spacer(minLength: Theme.Spacing.sm)
            trailing
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var trailing: some View {
        if inUse, case .loadingModel(let p) = controller.phase {
            if p > 0 && p < 1 {
                VStack(alignment: .trailing, spacing: 4) {
                    ProgressView(value: p).frame(width: 100)
                    Text("\(Int(p * 100))%").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            } else {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Loading").font(.caption).foregroundStyle(.secondary)
                }
            }
        } else if !inUse {
            HStack(spacing: Theme.Spacing.sm) {
                if downloaded {
                    Button(action: onDelete) {
                        Label("Delete Download", systemImage: "trash")
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Delete the downloaded model to free \(model.size)")
                    Button("Use") { controller.modelID = model.id }
                        .help("Switch to \(model.name)")
                } else {
                    Button {
                        controller.modelID = model.id
                    } label: {
                        Label("Download", systemImage: "arrow.down.circle")
                    }
                    .help("Download \(model.size) and switch to \(model.name)")
                }
            }
            .disabled(locked)
        }
    }
}

/// A five-step bar, e.g. "Speed ▮▮▮▯▯".
private struct Meter: View {
    let title: String
    let value: Int

    var body: some View {
        HStack(spacing: 5) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 2) {
                ForEach(0..<5, id: \.self) { i in
                    Capsule()
                        .fill(i < value ? AnyShapeStyle(Theme.brand) : AnyShapeStyle(.quaternary))
                        .frame(width: 10, height: 4)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title): \(value) out of 5")
    }
}
