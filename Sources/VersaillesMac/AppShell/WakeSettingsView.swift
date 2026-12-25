import SwiftUI
import VersaillesRuntime

/// Drafts stay local until Return or focus loss. Invalid edits keep the last saved phrase.
struct WakeSettingsEditor {
    struct Row: Identifiable {
        let id = UUID()
        var text: String
        var saved: String?

        init(_ phrase: String?) {
            text = phrase ?? ""
            saved = phrase
        }
    }

    private let store: UserDefaults
    let preferredLanguages: [String]
    private(set) var rows: [Row]
    var seconds: String
    var settings: WakeSettings {
        didSet {
            if settings != oldValue { settings.save(to: store) }
        }
    }

    init(store: UserDefaults = .standard, preferredLanguages: [String] = Locale.preferredLanguages) {
        self.store = store
        self.preferredLanguages = preferredLanguages
        settings = WakeSettings.load(from: store, preferredLanguages: preferredLanguages)
        seconds = String(settings.followUpSeconds)
        rows = settings.phrases.map(Row.init)
    }

    func problem(for id: UUID) -> WakePhraseProblem? {
        guard let row = rows.first(where: { $0.id == id }) else { return nil }
        let others = rows.filter { $0.id != id }.compactMap(\.saved)
        return WakeSettings.problem(with: row.text, in: others)
    }

    mutating func edit(_ id: UUID, text: String) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[index].text = text
    }

    mutating func commitPhrases() {
        // Renaming or removing a phrase can also resolve a duplicate in another row.
        while let index = rows.firstIndex(where: { $0.text != $0.saved && problem(for: $0.id) == nil }),
              let cleaned = WakeSettings.sanitized([rows[index].text]).first {
            rows[index].text = cleaned
            rows[index].saved = cleaned
        }
        settings.setPhrases(rows.compactMap(\.saved))
    }

    mutating func add() -> UUID? {
        guard rows.count < WakeSettings.maximumPhrases else { return nil }
        let row = Row(nil)
        rows.append(row)
        return row.id
    }

    mutating func remove(_ id: UUID) {
        rows.removeAll { $0.id == id }
        commitPhrases()
    }

    /// One more way the name is written, from the test. It is a phrase like the others, there to be removed.
    mutating func accept(_ form: String) {
        guard let id = add() else { return }
        edit(id, text: form)
        commitPhrases()
    }

    mutating func restore() {
        settings.setPhrases(WakeSettings.suggestedPhrases(preferredLanguages: preferredLanguages))
        rows = settings.phrases.map(Row.init)
    }

    mutating func commitSeconds() {
        if let value = Int(seconds.trimmingCharacters(in: .whitespacesAndNewlines)) {
            settings.setFollowUpSeconds(value)
        }
        seconds = String(settings.followUpSeconds)
    }
}

struct WakeSettingsView: View {
    private typealias Copy = WakeSettingsText
    private enum Field: Hashable {
        case phrase(UUID)
        case seconds
    }

    @State private var editor: WakeSettingsEditor
    private let status: WakeStatusModel?
    @FocusState private var focus: Field?
    private var languages: [String] { editor.preferredLanguages }

    init(editor: WakeSettingsEditor = WakeSettingsEditor(), status: WakeStatusModel? = nil) {
        self.status = status
        _editor = State(initialValue: editor)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(Copy.title(preferredLanguages: languages), systemImage: "waveform")
                .labelStyle(DobraLabel()).font(.headline).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle(Copy.toggle(preferredLanguages: languages), isOn: $editor.settings.isEnabled)
                        .font(.headline)
                    detail(Copy.explanation(preferredLanguages: languages))
                    if editor.settings.isEnabled, let status { trouble(status) }
                }
                Divider()
                phrases
                tolerance
                if let status {
                    Divider()
                    WakeTestView(status: status, settings: editor.settings, preferredLanguages: languages) { editor.accept($0) }
                }
                Divider()
                followUp
            }
            .dobraSurface()
        }
        .onChange(of: focus) { previous, _ in finish(previous) }
        .onChange(of: editor.settings) { _, settings in status?.settingsChanged(settings) }
        .onAppear { status?.refresh() }
        .onDisappear {
            finish(focus)
            status?.isTesting = false
        }
    }

    /// The model on its way, why it did not come, or whatever else keeps the listening from running: one of them.
    @ViewBuilder private func trouble(_ status: WakeStatusModel) -> some View {
        if let progress = status.downloadProgress {
            VStack(alignment: .leading, spacing: 5) {
                Text(Copy.downloading(progress, preferredLanguages: languages)).font(.callout).monospacedDigit()
                SetupBar(value: progress)
            }
            .accessibilityElement(children: .combine)
        } else if let problem = status.downloadProblem {
            SetupWarning(message: Copy.downloadProblem(problem, preferredLanguages: languages))
            Button(Copy.tryAgain(preferredLanguages: languages)) { status.tryAgain() }
        } else if let reason = status.unavailability {
            SetupWarning(message: Copy.unavailable(reason, preferredLanguages: languages))
        }
    }

    private func finish(_ field: Field?) {
        switch field {
        case .phrase: editor.commitPhrases()
        case .seconds: editor.commitSeconds()
        case nil: break
        }
    }

    private func detail(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.primary.opacity(0.76))
            .fixedSize(horizontal: false, vertical: true)
    }

    private var phrases: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(Copy.phrasesTitle(preferredLanguages: languages)).font(.headline)
                Spacer()
                Button {
                    if let id = editor.add() { focus = .phrase(id) }
                } label: {
                    Label(Copy.addPhrase(preferredLanguages: languages), systemImage: "plus")
                }
                .disabled(editor.rows.count >= WakeSettings.maximumPhrases)
                Button(Copy.restoreSuggested(preferredLanguages: languages)) {
                    focus = nil
                    editor.restore()
                }
            }
            detail(Copy.phrasesHint(preferredLanguages: languages))
            ForEach(editor.rows) { row in phraseRow(row) }
        }
    }

    private func phraseRow(_ row: WakeSettingsEditor.Row) -> some View {
        let error = editor.problem(for: row.id).map { Copy.problem($0, preferredLanguages: languages) }
        let remove = appText("Remover frase", "Remove phrase", chinese: "移除短语", preferredLanguages: languages)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                TextField(Copy.phrasesTitle(preferredLanguages: languages), text: Binding(
                    get: { editor.rows.first { $0.id == row.id }?.text ?? "" },
                    set: { editor.edit(row.id, text: $0) }
                ))
                .focused($focus, equals: .phrase(row.id))
                .onSubmit { editor.commitPhrases() }
                .accessibilityHint(Text(error ?? ""))
                Button {
                    editor.remove(row.id)
                } label: {
                    Image(systemName: "minus.circle").font(.system(size: 16))
                        .foregroundStyle(.secondary).frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(remove)
                .accessibilityLabel("\(remove) \(row.text)")
            }
            if let error { SetupWarning(message: error) }
        }
    }

    private var tolerance: some View {
        let title = Copy.sensitivityTitle(preferredLanguages: languages)
        let options = WakeSensitivity.allCases.map { ($0, Copy.sensitivity($0, preferredLanguages: languages)) }
        return ViewThatFits(in: .horizontal) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                SetupTabs(options: options, selection: $editor.settings.sensitivity).fixedSize()
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                SetupTabs(options: options, selection: $editor.settings.sensitivity)
            }
        }
    }

    private var followUp: some View {
        let title = Copy.followUpSeconds(preferredLanguages: languages)
        let range = WakeSettings.followUpSecondsRange
        return VStack(alignment: .leading, spacing: 6) {
            Toggle(Copy.followUpToggle(preferredLanguages: languages), isOn: $editor.settings.followUpEnabled)
                .font(.headline)
            detail(Copy.followUpExplanation(seconds: editor.settings.followUpSeconds, preferredLanguages: languages))
            HStack(spacing: 8) {
                Text(title)
                TextField(title, text: $editor.seconds)
                    .multilineTextAlignment(.center).monospacedDigit().frame(width: 66)
                    .focused($focus, equals: .seconds)
                    .onSubmit { editor.commitSeconds() }
                detail("\(range.lowerBound)–\(range.upperBound)")
            }
            .disabled(!editor.settings.followUpEnabled)
            .opacity(editor.settings.followUpEnabled ? 1 : 0.5)
        }
    }
}
