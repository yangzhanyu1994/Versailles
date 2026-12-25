import SwiftUI
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

@MainActor @Observable
final class ProviderSelection {
    var group: ProviderFunctionGroup = .decision
    var editing: ProviderID?
    var custom: NewProvider?
    var isEditing: Bool { editing != nil || custom != nil }
    /// The tab the new provider's form was opened in; another tab closes it.
    private(set) var customGroup: ProviderFunctionGroup = .text

    func add(_ kind: NewProvider) {
        // A service that decides and writes opens where the person is.
        customGroup = kind.sharedKeyService == nil ? .text : group == .voice ? .decision : group
        group = customGroup
        editing = nil
        custom = kind
    }

    func open(_ entry: ConfiguredProvider) {
        group = entry.functionGroup
        editing = entry.id
        custom = nil
    }
}

private enum ProviderListSpace: Hashable {
    case list
}

/// Pure reorder geometry and hysteresis math, isolated from SwiftUI view state so
/// dragging never feeds layout measurements back into gesture translation.
enum ProviderReorderMath {
    static let rowHeight: CGFloat = 65
    static let dividerHeight: CGFloat = 1
    static let rowPitch: CGFloat = rowHeight + dividerHeight
    static let hysteresisFraction: CGFloat = 0.08
    static let maxOvershoot: CGFloat = 14

    /// Clamps vertical drag translation to the list bounds with subtle macOS rubber-band resistance.
    static func clampedTranslation(
        _ rawY: CGFloat,
        sourceIndex: Int,
        count: Int,
        rowPitch: CGFloat = Self.rowPitch
    ) -> CGFloat {
        guard count > 1, rowPitch > 0 else { return 0 }
        let clampedSource = min(max(sourceIndex, 0), count - 1)
        let minY = -CGFloat(clampedSource) * rowPitch
        let maxY = CGFloat(count - 1 - clampedSource) * rowPitch
        if rawY < minY {
            return minY - rubberBand(minY - rawY, limit: maxOvershoot)
        }
        if rawY > maxY {
            return maxY + rubberBand(rawY - maxY, limit: maxOvershoot)
        }
        return rawY
    }

    static func rubberBand(_ distance: CGFloat, limit: CGFloat) -> CGFloat {
        guard distance > 0, limit > 0 else { return 0 }
        let scaled = distance * 0.45
        return (scaled * limit) / (scaled + limit)
    }

    /// Computes the next target slot with midpoint hysteresis to avoid jitter near row boundaries.
    static func targetIndex(
        from currentTarget: Int,
        sourceIndex: Int,
        translationY: CGFloat,
        count: Int,
        rowPitch: CGFloat = Self.rowPitch
    ) -> Int {
        guard count > 1, rowPitch > 0 else { return 0 }
        var next = min(max(currentTarget, 0), count - 1)
        let projected = CGFloat(sourceIndex) + translationY / rowPitch
        let threshold = 0.5 + hysteresisFraction
        while next > 0 && projected <= CGFloat(next) - threshold {
            next -= 1
        }
        while next < count - 1 && projected >= CGFloat(next) + threshold {
            next += 1
        }
        return next
    }

    /// Vertical displacement for a sibling row so space opens smoothly around the dragged item.
    static func siblingOffset(
        rowIndex: Int,
        sourceIndex: Int,
        targetIndex: Int,
        rowPitch: CGFloat = Self.rowPitch
    ) -> CGFloat {
        if sourceIndex < targetIndex {
            return (rowIndex > sourceIndex && rowIndex <= targetIndex) ? -rowPitch : 0
        }
        if targetIndex < sourceIndex {
            return (rowIndex >= targetIndex && rowIndex < sourceIndex) ? rowPitch : 0
        }
        return 0
    }

    /// Final resting offset of the dragged row relative to its original slot before commit.
    static func settledOffset(
        sourceIndex: Int,
        targetIndex: Int,
        rowPitch: CGFloat = Self.rowPitch
    ) -> CGFloat {
        CGFloat(targetIndex - sourceIndex) * rowPitch
    }

    /// Live visual slot index for a row during drag or settle.
    static func visualIndex(
        rowIndex: Int,
        sourceIndex: Int,
        targetIndex: Int
    ) -> Int {
        if rowIndex == sourceIndex { return targetIndex }
        if sourceIndex < targetIndex && rowIndex > sourceIndex && rowIndex <= targetIndex {
            return rowIndex - 1
        }
        if targetIndex < sourceIndex && rowIndex >= targetIndex && rowIndex < sourceIndex {
            return rowIndex + 1
        }
        return rowIndex
    }
}

/// Coordinates drag-to-reorder and keyboard reordering with stable view identity and zero-jump drop settle.
@MainActor @Observable
final class ProviderReorderCoordinator {
    enum Phase: Equatable {
        case dragging
        case settling
    }

    struct Session: Equatable {
        let group: ProviderFunctionGroup
        let snapshotOrder: [ProviderID]
        let draggedID: ProviderID
        let sourceIndex: Int
        var targetIndex: Int
        var draggedOffsetY: CGFloat
        var phase: Phase
        /// Deterministic per-row interpolation overrides for offscreen verification; nil during live SwiftUI interaction.
        var overrideSiblingOffsets: [ProviderID: CGFloat]? = nil
        var overrideLiftProgress: Double? = nil
    }

    static let settleDuration: Duration = .milliseconds(260)
    static let siblingSpring: Animation = .spring(response: 0.28, dampingFraction: 0.82)
    static let liftSpring: Animation = .spring(response: 0.22, dampingFraction: 0.84)
    static let settleSpring: Animation = .spring(response: 0.24, dampingFraction: 0.86)

    private(set) var session: Session?
    private(set) var generation: UInt64 = 0
    private(set) var animatingKeyboardMove = false
    private var settleTask: Task<Void, Never>?
    private var keyboardAnimationResetTask: Task<Void, Never>?
    private var pendingPersistTask: Task<Bool, Never>?

    var isInteractive: Bool { session != nil }

    func displayedEntries(for section: ProviderGroupSection) -> [ProviderOrderEntry] {
        guard let session, session.group == section.group else { return section.entries }
        let byID = Dictionary(uniqueKeysWithValues: section.entries.map { ($0.provider.id, $0) })
        let ordered = session.snapshotOrder.compactMap { byID[$0] }
        return ordered.count == section.entries.count ? ordered : section.entries
    }

    func offsetY(for id: ProviderID, at rowIndex: Int) -> CGFloat {
        guard let session else { return 0 }
        if session.draggedID == id { return session.draggedOffsetY }
        if let override = session.overrideSiblingOffsets?[id] { return override }
        return ProviderReorderMath.siblingOffset(
            rowIndex: rowIndex,
            sourceIndex: session.sourceIndex,
            targetIndex: session.targetIndex
        )
    }

    func liftProgress(for id: ProviderID) -> Double {
        guard let session, session.draggedID == id else { return 0 }
        if let override = session.overrideLiftProgress { return override }
        return session.phase == .dragging ? 1 : 0
    }

    func isDragged(_ id: ProviderID) -> Bool {
        session?.draggedID == id
    }

    func isDragging(_ id: ProviderID) -> Bool {
        session?.draggedID == id && session?.phase == .dragging
    }

    func visualIndex(for id: ProviderID, at rowIndex: Int) -> Int {
        guard let session else { return rowIndex }
        return ProviderReorderMath.visualIndex(
            rowIndex: rowIndex,
            sourceIndex: session.sourceIndex,
            targetIndex: session.targetIndex
        )
    }

    /// Updates or starts a drag session using translation measured in the fixed list coordinate space.
    func updateDrag(
        providerID: ProviderID,
        in section: ProviderGroupSection,
        translationY: CGFloat,
        reducedMotion: Bool
    ) {
        guard section.entries.count > 1 else { return }
        if var active = session {
            guard active.phase == .dragging, active.draggedID == providerID, active.group == section.group else {
                return
            }
            let clamped = ProviderReorderMath.clampedTranslation(
                translationY,
                sourceIndex: active.sourceIndex,
                count: active.snapshotOrder.count
            )
            let nextTarget = ProviderReorderMath.targetIndex(
                from: active.targetIndex,
                sourceIndex: active.sourceIndex,
                translationY: clamped,
                count: active.snapshotOrder.count
            )
            // Keep the dragged row locked 1:1 to the pointer without spring lag.
            active.draggedOffsetY = clamped
            if nextTarget == active.targetIndex {
                session = active
            } else {
                // Animate only the targetIndex shift so sibling rows open space smoothly.
                session?.draggedOffsetY = clamped
                withAnimation(reducedMotion ? nil : Self.siblingSpring) {
                    session?.targetIndex = nextTarget
                }
            }
            return
        }

        guard let sourceIndex = section.entries.firstIndex(where: { $0.provider.id == providerID }) else { return }
        settleTask?.cancel()
        settleTask = nil
        generation &+= 1
        let order = section.entries.map(\.provider.id)
        let clamped = ProviderReorderMath.clampedTranslation(
            translationY,
            sourceIndex: sourceIndex,
            count: order.count
        )
        let nextTarget = ProviderReorderMath.targetIndex(
            from: sourceIndex,
            sourceIndex: sourceIndex,
            translationY: clamped,
            count: order.count
        )
        session = Session(
            group: section.group,
            snapshotOrder: order,
            draggedID: providerID,
            sourceIndex: sourceIndex,
            targetIndex: nextTarget,
            draggedOffsetY: clamped,
            phase: .dragging
        )
    }

    /// Transitions the active drag into a smooth settle glide and commits the reorder without visual jump.
    func endDrag(
        providerID: ProviderID,
        model: ShellModel,
        reducedMotion: Bool
    ) {
        guard let active = session, active.phase == .dragging, active.draggedID == providerID else { return }
        generation &+= 1
        let settleGen = generation
        let destinationOffset = ProviderReorderMath.settledOffset(
            sourceIndex: active.sourceIndex,
            targetIndex: active.targetIndex
        )
        let moved = active.targetIndex != active.sourceIndex
        let targetIndex = active.targetIndex

        withAnimation(reducedMotion ? nil : Self.settleSpring) {
            session?.phase = .settling
            session?.draggedOffsetY = destinationOffset
        }

        let saveTask: Task<Bool, Never>? = moved ? enqueuePersistMove(providerID: providerID, to: targetIndex, model: model) : nil
        settleTask?.cancel()
        settleTask = Task { @MainActor [weak self] in
            if !reducedMotion {
                try? await Task.sleep(for: Self.settleDuration)
            }
            let succeeded = await saveTask?.value ?? true
            guard !Task.isCancelled, let self, self.generation == settleGen else { return }
            self.finishSettle(succeeded: succeeded, reducedMotion: reducedMotion)
        }
    }

    /// Handles interrupted drags (e.g. window resigned key or gesture cancelled by the system).
    func cancelIfStillDragging(generation expected: UInt64, reducedMotion: Bool) {
        guard let active = session, active.phase == .dragging, generation == expected else { return }
        generation &+= 1
        let settleGen = generation
        withAnimation(reducedMotion ? nil : Self.settleSpring) {
            session?.phase = .settling
            session?.targetIndex = active.sourceIndex
            session?.draggedOffsetY = 0
        }
        settleTask?.cancel()
        settleTask = Task { @MainActor [weak self] in
            if !reducedMotion {
                try? await Task.sleep(for: Self.settleDuration)
            }
            guard !Task.isCancelled, let self, self.generation == settleGen else { return }
            self.finishSettle(succeeded: true, reducedMotion: reducedMotion)
        }
    }

    /// Moves a provider via keyboard arrows or VoiceOver actions with a spring transition.
    func moveAccessible(
        providerID: ProviderID,
        name: String,
        from currentIndex: Int,
        distance: Int,
        count: Int,
        model: ShellModel,
        reducedMotion: Bool
    ) {
        guard session == nil else { return }
        let target = min(count - 1, max(0, currentIndex + distance))
        guard target != currentIndex else { return }
        animatingKeyboardMove = !reducedMotion
        keyboardAnimationResetTask?.cancel()
        _ = enqueuePersistMove(providerID: providerID, to: target, model: model)
        AccessibilityNotification.Announcement(appText("\(name), posição \(target + 1) de \(count)", "\(name), position \(target + 1) of \(count)", chinese: "\(name)，第 \(target + 1) 项，共 \(count) 项")).post()
        keyboardAnimationResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(360))
            guard !Task.isCancelled else { return }
            self?.animatingKeyboardMove = false
        }
    }

    /// Clears visual drag state on tab switch, editor open or view disappear without cancelling in-flight saves.
    func resetVisualState() {
        settleTask?.cancel()
        settleTask = nil
        keyboardAnimationResetTask?.cancel()
        keyboardAnimationResetTask = nil
        generation &+= 1
        animatingKeyboardMove = false
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            session = nil
        }
    }

    /// Directly applies a deterministic frame state for offscreen verification rendering.
    func applySimulatedSession(_ simulated: Session?) {
        session = simulated
    }

    private func finishSettle(succeeded: Bool, reducedMotion: Bool) {
        settleTask = nil
        if succeeded {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                session = nil
            }
        } else {
            withAnimation(reducedMotion ? nil : Self.siblingSpring) {
                session = nil
            }
        }
    }

    /// Persists provider ordering serially without toggling `model.busy` so controls never flash disabled.
    private func enqueuePersistMove(
        providerID: ProviderID,
        to targetIndex: Int,
        model: ShellModel
    ) -> Task<Bool, Never> {
        let previous = pendingPersistTask
        let task = Task<Bool, Never> { @MainActor in
            _ = await previous?.value
            guard model.ready, !model.busy else { return false }
            model.notice = nil
            do {
                try await model.moveProvider(providerID, to: targetIndex)
                try await model.flow.persist()
                return true
            } catch {
                model.notice = appText("Não foi possível salvar. Confira os dados, as permissões e o acesso às Chaves.", "Couldn't save. Check the details, the permissions, and access to the keychain.", chinese: "无法保存，请检查填写的内容、权限和钥匙串访问设置。")
                return false
            }
        }
        pendingPersistTask = task
        return task
    }
}

private extension ProviderGroupSection {
    var localizedTitle: String {
        if SpokenMessages.isPortuguese() { return title }
        switch group {
        case .decision: return "Decision"
        case .text: return "Text"
        case .voice: return "Voice"
        }
    }

    var localizedExplanation: String {
        if SpokenMessages.isPortuguese() { return explanation }
        switch group {
        case .decision: return "Understands your request, looks at the screen and decides what to do next."
        case .text: return "Generates text for multi-step requests, such as writing and replying."
        case .voice: return "Converts speech to text and text to speech."
        }
    }
}

struct ProviderList: View {
    let model: ShellModel
    @Bindable var selection: ProviderSelection
    let onboarding: Bool
    @State private var reorder: ProviderReorderCoordinator
    @State private var adding = false
    private let refreshClaude: @MainActor () async -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced

    init(
        model: ShellModel,
        selection: ProviderSelection,
        onboarding: Bool,
        reorder: ProviderReorderCoordinator = ProviderReorderCoordinator(),
        refreshClaude: (@MainActor () async -> Void)? = nil
    ) {
        self.model = model
        self.selection = selection
        self.onboarding = onboarding
        _reorder = State(initialValue: reorder)
        self.refreshClaude = refreshClaude ?? model.refreshClaudeState
    }

    private var checkClaude: Bool {
        selection.group == .text && model.claudeEntry?.enabled == true && model.claudeState != .riskNotAccepted
    }

    private var sections: [ProviderGroupSection] { model.providerSections }

    var body: some View {
        let pt = SpokenMessages.isPortuguese()
        let addTitle = pt ? "Adicionar provedor" : "Add provider"
        HStack {
            SetupTabs(options: sections.map { ($0.group, $0.localizedTitle) }, selection: $selection.group)
            Spacer()
            Button { adding = true } label: {
                DobraIcon(systemName: "plus").font(.system(size: 17)).frame(height: 36)
            }.accessibilityLabel(addTitle).help(addTitle).fixedSize().popover(isPresented: $adding) {
                NewProviderMenu(model: model, selection: selection) { adding = false }
            }
        }
        .task(id: checkClaude) {
            if checkClaude { await refreshClaude() }
        }
        .onChange(of: selection.group) { _, new in
            reorder.resetVisualState()
            if new != selection.customGroup { selection.custom = nil }
            if let editing = selection.editing, !sections.contains(where: {
                $0.group == new && $0.entries.contains(where: { $0.provider.id == editing })
            }) { selection.editing = nil }
        }
        .onChange(of: selection.isEditing) { _, editing in
            if editing { reorder.resetVisualState() }
        }
        .onDisappear { reorder.resetVisualState() }
        if let section = sections.first(where: { $0.group == selection.group }) {
            // The form of a service covers two tabs and needs the room to show its button.
            if selection.custom?.sharedKeyService == nil {
                Text(section.localizedExplanation).font(.callout).foregroundStyle(Color.setupSecondary)
            }
            DecisionKeyNote(model: model, selection: selection)
            if selection.group == .voice, model.minicpmSettings.enabled {
                Text(appText("O MiniCPM-o 5.5 em tempo real está em uso. Os provedores de voz abaixo não conduzem essa conversa.",
                             "MiniCPM-o 5.5 realtime is in use. The voice providers below do not run that conversation.",
                             chinese: "MiniCPM-o 5.5 全双工当前使用中。下面的语音服务商不会用于这次实时对话。"))
                    .font(.callout)
                    .foregroundStyle(Color.setupSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.state.currentStep == .completed && selection.group == .decision {
                Toggle(appText("Usar só o modo local, sem internet", "Use only local mode, no internet", chinese: "仅使用本地模式，不联网"), isOn: Binding(
                    get: { model.state.fastPathOnlyMode },
                    set: { local in model.perform { try await model.flow.setFastPathOnlyMode(local) } }
                )).disabled(model.state.fastPathOnlyMode && !model.state.configuredDecisionKeyPresent)
                Text(appText("Comandos simples, como abrir um app ou rolar a página, funcionam. Pedidos que precisam de um modelo, não. A transcrição e a voz são escolhidas à parte.",
                             "Simple commands, like opening an app or scrolling the page, work. Requests that need a model don't. Transcription and voice are chosen separately."))
                    .font(.caption).foregroundStyle(Color.setupSecondary).fixedSize(horizontal: false, vertical: true)
            }
            if let custom = selection.custom {
                NewProviderEditor(model: model, kind: custom) { id in
                    selection.custom = nil
                    selection.editing = id
                }.id(custom)
            } else if let editing = selection.editing, let entry = section.entries.first(where: { $0.provider.id == editing }) {
                if entry.provider.type == .claudeCodeSubscription {
                    ClaudeCodeEditor(model: model, entry: entry.provider) { _ in selection.editing = nil }
                } else {
                    ProviderEditor(model: model, draft: ProviderDraft(entry.provider)) {
                        selection.editing = nil
                    }.id(entry.provider)
                }
            } else {
                let entries = reorder.displayedEntries(for: section)
                VStack(spacing: 0) {
                    ForEach(Array(entries.enumerated()), id: \.element.provider.id) { index, item in
                        ProviderRow(
                            model: model,
                            section: section,
                            item: item,
                            rowIndex: index,
                            count: entries.count,
                            reorder: reorder
                        ) {
                            selection.open(item.provider)
                        }
                    }
                }
                .coordinateSpace(.named(ProviderListSpace.list))
                .animation(
                    reorder.session == nil && reorder.animatingKeyboardMove && !reduced
                        ? ProviderReorderCoordinator.siblingSpring
                        : nil,
                    value: entries.map(\.provider.id)
                )
                if section.entries.count > 1 {
                    Text(pt ? "Arraste pela alça ou use as setas para ordenar as reservas."
                         : "Drag the handle or use the arrow keys to reorder backups.")
                        .font(.caption).foregroundStyle(Color.setupSecondary)
                }
            }
            if !onboarding {
                Text(pt ? "Provedores de decisão e geração podem receber seu comando, textos e imagens da tela."
                     : "Decision and text providers may receive your command, text and images from your screen.")
                    .font(.callout).foregroundStyle(Color.setupSecondary)
            }
        }
    }
}

/// What the "+" offers.
struct NewProviderMenu: View {
    let model: ShellModel
    let selection: ProviderSelection
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(model.newProviderChoices, id: \.self) { kind in
                Button(kind.title) {
                    close()
                    selection.add(kind)
                }
            }
            ForEach(model.remainingPresets, id: \.id) { entry in
                Button(entry.displayName ?? entry.type.defaultDisplayName) {
                    close()
                    model.perform {
                        try await model.save(entry)
                        selection.open(entry)
                    }
                }
            }
        }.padding().buttonStyle(SetupButtonStyle())
    }
}

/// Presentation-only labels for a provider row. Does not change which provider runs.
enum ProviderRowLabels {
    static func enabledLabel(_ enabled: Bool) -> String {
        enabled
            ? appText("Ativado", "Enabled", chinese: "已启用")
            : appText("Desativado", "Disabled", chinese: "已停用")
    }

    static func activeLabel() -> String {
        appText("Em uso", "In use", chinese: "当前使用中")
    }

    static func roleLabel(index: Int) -> String {
        index == 0
            ? appText("Principal", "Primary", chinese: "主用")
            : appText("Reserva \(index)", "Backup \(index)", chinese: "备用 \(index)")
    }
}

private struct ProviderStatePill: View {
    let enabled: Bool
    let active: Bool

    var body: some View {
        HStack(spacing: 4) {
            Text(ProviderRowLabels.enabledLabel(enabled))
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background((enabled ? Color.green : Color.secondary).opacity(0.16), in: Capsule())
            if active {
                Text(ProviderRowLabels.activeLabel())
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.setupAccent.opacity(0.18), in: Capsule())
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct ProviderBadge: View {
    let model: ShellModel
    let entry: ConfiguredProvider
    @Environment(\.colorScheme) private var scheme

    private var status: ProviderConnectionStatus {
        model.connectionStatuses[entry.id] ?? ProviderConnectionStatus(providerID: entry.id, state: .keySaved)
    }

    private var placeholder: String? {
        if entry.type == .claudeCodeSubscription {
            let pt = SpokenMessages.isPortuguese()
            guard entry.enabled else { return pt ? "Desativado" : "Disabled" }
            return ClaudeCodeLabels.status(model.claudeState, portuguese: pt)
        }
        guard entry.enabled else { return appText("Desativado", "Disabled", chinese: "已停用") }
        let subscription = entry.type == .chatGPTSubscription
        if subscription, model.chatGPT.phase == .waiting { return appText("Aguardando login…", "Waiting for sign-in…", chinese: "等待登录…") }
        if let issue = model.issues.first(where: { $0.providerID == entry.id }) {
            if let problem = issue.secretAccessProblem { return problem.shortLabelPtBR }
            guard issue.kind == .missingSecret else { return appText("Indisponível", "Unavailable", chinese: "不可用") }
            return subscription ? appText("Entre com o ChatGPT", "Sign In with ChatGPT", chinese: "使用 ChatGPT 登录") : appText("Falta a chave", "Key missing", chinese: "缺少密钥")
        }
        if subscription && !model.chatGPT.isConnected {
            return model.chatGPT.phase == .loading ? appText("Verificando conta…", "Checking account…", chinese: "正在检查账户…") : appText("Entre com o ChatGPT", "Sign In with ChatGPT", chinese: "使用 ChatGPT 登录")
        }
        return status.state == .keySaved && entry.secretRef == nil ? appText("Ainda não testado", "Not tested yet", chinese: "尚未测试") : nil
    }

    /// Why this provider's saved key could not be read, if that is what blocks it.
    private var keyProblem: SecretAccessProblem? {
        guard entry.enabled else { return nil }
        return model.issues.first(where: { $0.providerID == entry.id })?.secretAccessProblem
    }

    var label: String {
        if let placeholder { return placeholder }
        let account: ChatGPTAccountState
        if entry.type == .chatGPTSubscription, case let .connected(email) = model.chatGPT.phase {
            account = .connected(email: email)
        } else if entry.type == .chatGPTSubscription, case let .signedOut(lastEmail) = model.chatGPT.phase {
            account = .signedOut(lastEmail: lastEmail)
        } else {
            account = .signedOut(lastEmail: nil)
        }
        return status.labelPtBR(for: entry, account: account)
    }

    var body: some View {
        let subscription = entry.type == .chatGPTSubscription
        Group {
            if let placeholder {
                Text(placeholder).foregroundStyle(entry.enabled ? Color.primary : .setupSecondary)
                    .help(keyProblem?.messagePtBR ?? placeholder)
            } else {
                let detail = status.detailPtBR(for: entry)
                badge(status).help(subscription ? [label, detail].compactMap { $0 }.joined(separator: "\n") : detail ?? label)
            }
        }
        .font(.callout.weight(.medium))
        .lineLimit(1)
        .truncationMode(.middle)
        .fixedSize(horizontal: !subscription, vertical: true)
        .privacySensitive(subscription)
    }

    @ViewBuilder private func badge(_ status: ProviderConnectionStatus) -> some View {
        switch status.state {
        case .keySaved:
            Label(label, systemImage: entry.type == .chatGPTSubscription ? "person.crop.circle" : "key.fill").labelStyle(DobraLabel())
                .foregroundStyle(Color(dobra: scheme == .dark ? 0xa9edff : 0x15468c))
        case .verified:
            Label(label, systemImage: "checkmark.circle.fill").labelStyle(DobraLabel())
                .foregroundStyle(Color(dobra: scheme == .dark ? 0x63e4a4 : 0x087542))
        case .failed:
            Label(label, systemImage: "exclamationmark.triangle.fill").labelStyle(DobraLabel())
                .foregroundStyle(Color(dobra: scheme == .dark ? 0xffb469 : 0xb24b00))
        }
    }
}

private struct ProviderRow: View {
    let model: ShellModel
    let section: ProviderGroupSection
    let item: ProviderOrderEntry
    let rowIndex: Int
    let count: Int
    let reorder: ProviderReorderCoordinator
    let edit: () -> Void
    @GestureState private var gestureActive = false
    @State private var handleHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorScheme) private var scheme

    private var providerName: String {
        let entry = item.provider
        return entry.type == .claudeCodeSubscription ? NewProvider.claudeCode.title
            : entry.displayName ?? entry.type.defaultDisplayName
    }

    private func move(_ distance: Int) {
        let name = providerName
        reorder.moveAccessible(
            providerID: item.provider.id,
            name: name,
            from: item.indexInGroup,
            distance: distance,
            count: count,
            model: model,
            reducedMotion: reduced
        )
    }

    var body: some View {
        let entry = item.provider
        let name = providerName
        let claude = entry.type == .claudeCodeSubscription
        let configure = appText("Configurar", "Configure", chinese: "配置")
        let modelName = claude ? ClaudeCodeLabels.model(entry.model) : entry.model
        let unavailable = ProviderRowPresentation.unavailableIDs(
            issues: model.issues,
            chatGPTConnected: model.chatGPT.isConnected,
            chatGPTPending: model.chatGPT.phase == .waiting || model.chatGPT.phase == .loading,
            claudeCodeReady: model.claudeState == .ready,
            providers: section.entries.map(\.provider)
        )
        let active = ProviderRowPresentation.isActive(
            entry, in: section, minicpmVoiceActive: model.minicpmSettings.enabled, unavailableIDs: unavailable)
        let listingError = model.modelListErrors[entry.id]
        let connectionError = entry.enabled ? model.connectionError(for: entry.id) : nil
        let voiceIssue = section.group == .voice && model.issues.contains { $0.providerID == entry.id }
        let showBadge = section.group != .voice || voiceIssue
        let showAccountBelow = entry.type == .chatGPTSubscription && listingError == nil && connectionError == nil
        let offsetY = reorder.offsetY(for: entry.id, at: rowIndex)
        let lift = reorder.liftProgress(for: entry.id)
        let isDragged = reorder.isDragged(entry.id)
        let isDragging = reorder.isDragging(entry.id)
        let visualIndex = reorder.visualIndex(for: entry.id, at: rowIndex)
        let cardShape = RoundedRectangle(cornerRadius: 14, style: .continuous)

        VStack(spacing: 0) {
            HStack(spacing: 12) {
                if count > 1 {
                    dragHandle(name: name, visualIndex: visualIndex, isDragging: isDragging)
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(name).font(.headline).lineLimit(1).help(name)
                                ProviderStatePill(enabled: entry.enabled, active: active)
                            }
                            Text(ProviderRowLabels.roleLabel(index: visualIndex) + " · " + modelName)
                                .font(.callout).foregroundStyle(Color.setupSecondary).lineLimit(1)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        if !showAccountBelow, showBadge {
                            ProviderBadge(model: model, entry: entry)
                                .frame(maxWidth: entry.type == .chatGPTSubscription ? 135 : nil, alignment: .trailing)
                        }
                        Button(configure, action: edit).fixedSize().accessibilityLabel(configure + " " + name)
                    }
                    if showAccountBelow {
                        ProviderBadge(model: model, entry: entry)
                    } else if let error = listingError {
                        SetupWarning(message: error, compact: true)
                    } else if let error = connectionError {
                        Text(verbatim: error).font(.caption).lineLimit(1).help(error)
                    }
                }
            }
            .frame(height: ProviderReorderMath.rowHeight)
            .opacity(entry.enabled ? 1 : 0.55)
            Divider()
                .opacity(max(0, 1 - lift))
        }
        .padding(.horizontal, 8)
        .background {
            if isDragged {
                liftedSurface(shape: cardShape)
                    .opacity(lift)
            }
        }
        .padding(.horizontal, -8)
        .scaleEffect(reduced ? 1 : 1 + 0.015 * lift)
        .shadow(
            color: .black.opacity((scheme == .dark ? 0.42 : 0.16) * lift),
            radius: 16 * lift,
            y: 8 * lift
        )
        .shadow(
            color: .black.opacity((scheme == .dark ? 0.22 : 0.08) * lift),
            radius: 3 * lift,
            y: 1 * lift
        )
        .animation(
            isDragged && !reduced ? ProviderReorderCoordinator.liftSpring : nil,
            value: lift
        )
        .offset(y: offsetY)
        .zIndex(isDragging ? 10 : (isDragged ? 5 : 0))
        .onChange(of: gestureActive) { wasActive, isActive in
            guard wasActive, !isActive else { return }
            let gen = reorder.generation
            Task { @MainActor in
                await Task.yield()
                reorder.cancelIfStillDragging(generation: gen, reducedMotion: reduced)
            }
        }
    }

    @ViewBuilder
    private func dragHandle(name: String, visualIndex: Int, isDragging: Bool) -> some View {
        let grip = VStack(spacing: 3) {
            ForEach(0..<3, id: \.self) { _ in
                HStack(spacing: 3) { Circle().frame(width: 3); Circle().frame(width: 3) }
                    .frame(height: 3)
            }
        }
        .foregroundStyle(isDragging ? Color.setupAccent : .secondary.opacity(handleHovered ? 0.95 : 0.65))
        .frame(width: 30, height: 44)
        .contentShape(Rectangle())
        .onHover { handleHovered = $0 }
        .highPriorityGesture(
            DragGesture(minimumDistance: 3, coordinateSpace: .named(ProviderListSpace.list))
                .updating($gestureActive) { _, state, _ in state = true }
                .onChanged { value in
                    reorder.updateDrag(
                        providerID: item.provider.id,
                        in: section,
                        translationY: value.translation.height,
                        reducedMotion: reduced
                    )
                }
                .onEnded { _ in
                    reorder.endDrag(
                        providerID: item.provider.id,
                        model: model,
                        reducedMotion: reduced
                    )
                }
        )
        .focusable()
        .onKeyPress(.upArrow) { move(-1); return .handled }
        .onKeyPress(.downArrow) { move(1); return .handled }
        .accessibilityLabel(appText("Ordenar ", "Reorder ", chinese: "调整顺序 ") + name)
        .accessibilityValue(appText("Posição \(visualIndex + 1) de \(count)", "Position \(visualIndex + 1) of \(count)", chinese: "第 \(visualIndex + 1) 项，共 \(count) 项"))
        .accessibilityAdjustableAction { direction in move(direction == .increment ? 1 : -1) }
        .accessibilityAction(named: appText("Mover para cima", "Move Up", chinese: "上移")) {
            if visualIndex > 0 { move(-1) }
        }
        .accessibilityAction(named: appText("Mover para baixo", "Move Down", chinese: "下移")) {
            if visualIndex < count - 1 { move(1) }
        }

        if #available(macOS 15, *) {
            grip.pointerStyle(isDragging ? .grabActive : .grabIdle)
        } else {
            grip
        }
    }

    @ViewBuilder
    private func liftedSurface(shape: RoundedRectangle) -> some View {
        let tint = scheme == .dark
            ? Color(dobra: 0x222328).opacity(0.72)
            : Color(dobra: 0xfbf9f5).opacity(0.80)
        let stroke = LinearGradient(
            colors: [.white.opacity(scheme == .dark ? 0.28 : 0.72), .primary.opacity(0.10)],
            startPoint: .top,
            endPoint: .bottom
        )
        if opaque {
            shape.fill(Color(nsColor: .controlBackgroundColor))
                .overlay(shape.strokeBorder(stroke, lineWidth: 1))
        } else if #available(macOS 26, *) {
            shape.fill(tint)
                .background(Color.clear.glassEffect(.regular, in: shape))
                .overlay(shape.strokeBorder(stroke, lineWidth: 1))
        } else {
            shape.fill(.regularMaterial)
                .overlay(shape.strokeBorder(stroke, lineWidth: 1))
        }
    }
}

private struct ProviderEditor: View {
    let model: ShellModel
    @State var draft: ProviderDraft
    let done: () -> Void

    var body: some View {
        @Bindable var fields = draft
        let entry = draft.entry
        let canConnect = entry.type != .chatGPTSubscription || model.chatGPT.isConnected
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button(action: done) { Label(appText("Lista", "List", chinese: "列表"), systemImage: "arrow.left").labelStyle(DobraLabel()) }
                Text(entry.displayName ?? entry.type.defaultDisplayName).font(.headline)
                Spacer()
                ProviderStatePill(enabled: entry.enabled, active: false)
                Toggle(appText("Ativo", "Enabled", chinese: "已启用"), isOn: Binding(
                    get: { draft.entry.enabled },
                    set: { draft.persistEnabled($0, model: model) }
                )).disabled(model.busy)
            }
            if fields.key.isEmpty && entry == fields.original {
                if entry.type != .chatGPTSubscription,
                   entry.functionGroup != .voice || model.issues.contains(where: { $0.providerID == entry.id }) {
                    ProviderBadge(model: model, entry: entry)
                }
                if entry.enabled, let error = model.connectionError(for: entry.id) {
                    Text(verbatim: error).font(.callout).fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            if entry.type == .chatGPTSubscription {
                ChatGPTSignInControl(model: model.chatGPT)
            } else {
                if let url = entry.baseURL {
                    Text(verbatim: url.absoluteString).font(.caption).foregroundStyle(Color.setupSecondary)
                }
                if entry.secretRef != nil {
                    SecureField(appText("Nova chave de API", "New API key", chinese: "新 API 密钥"), text: $fields.key).privacySensitive()
                        .onSubmit { submit(.save) }
                    Text(appText("A chave fica nas Chaves do macOS. Deixe em branco para manter a atual.", "The key is kept in the macOS keychain. Leave this blank to keep the current one.", chinese: "密钥保存在 macOS 钥匙串中。留空可保留当前密钥。"))
                        .font(.caption).foregroundStyle(Color.setupSecondary)
                    ProviderKeyLink(entry: entry)
                    GeminiKeyNotes(model: model, entry: entry)
                    if fields.key.isEmpty { SharedKeyNotes(model: model, entry: fields.original) }
                }
            }
            if let plan = entry.openCodePlan {
                OpenCodePlanField(plan: plan) { draft.entry = draft.entry.paid(by: $0) }
            }
            if entry.type == .doubaoASR {
                Text(appText("Use a chave do novo console de voz e escolha o recurso contratado. Ative para enviar áudio à Doubao. Pode haver cobrança.",
                             "Use the new voice console API key and your subscribed resource. Enabling sends audio to Doubao. Charges may apply.",
                             chinese: "填写新版豆包语音控制台的 API 密钥，选择已开通的资源 ID。启用云端识别后，语音将发送给豆包，可能产生费用。"))
                    .font(.caption)
            }
            if fields.entry.isModelBestPreset { ModelBestPicker(name: $fields.entry.model) }
            if fields.entry.isDeepSeekPreset { DeepSeekPicker(name: $fields.entry.model, effort: $fields.entry.deepSeekEffort) }
            if entry.type == .doubaoTTS {
                Text(verbatim: DoubaoTTS.resource)
                TextField(appText("ID da voz", "Voice ID", chinese: "音色 ID"), text: Binding(
                    get: { draft.entry.options["voice"] ?? "" },
                    set: { draft.entry.options["voice"] = $0 }
                ))
                Text(appText("A Doubao recebe o texto lido. Pode haver cobrança.",
                             "Text read aloud is sent to Doubao. Charges may apply.",
                             chinese: "启用后，朗读的文字将发送到豆包，可能产生费用。请使用新版语音控制台的 API 密钥和已开通的 2.0 音色。"))
                    .font(.caption)
            } else {
                ProviderModelField(model: model, name: $fields.entry.model, canList: entry.type != .apple && (entry.type != .jev || entry.sharedKeyService != nil),
                                   discoveryKey: entry.isDeepSeekPreset || entry.isModelBestPreset ? fields.key : "",
                                   listingEnabled: canConnect, providerID: entry.id) {
                    (fields.entry, draft.draftKey)
                }
            }
            HStack {
                Button(appText("Salvar", "Save", chinese: "保存")) { submit(.save) }.buttonStyle(SetupButtonStyle(prominent: true))
                if entry.type != .doubaoASR && entry.type != .doubaoTTS {
                    Button(entry.needsPaidTest ? appText("Testar localmente", "Test Locally", chinese: "在本机测试") : OnboardingStrings.testConnectionLabel(locale: model.state.locale)) {
                        submit(.test)
                    }.disabled(!entry.enabled || !canConnect)
                    if changed { Text(testSaves).font(.caption) }
                }
            }
            if entry.needsPaidTest {
                realCall(entry)
            }
            Button(appText("Remover", "Remove", chinese: "移除")) {
                model.perform {
                    try await model.removeProvider(entry.id)
                    done()
                }
            }
            .disabled(model.busy)
        }.dobraSurface().onDisappear { draft.key = "" }
    }

    private var changed: Bool { !draft.key.isEmpty || draft.original != draft.entry }
    private var testSaves: String { appText("O teste salva as alterações.", "Testing saves your changes.", chinese: "测试会保存你的更改。") }

    private func realCall(_ entry: ConfiguredProvider) -> some View {
        Button(ProviderConnectionTester.realCallActionTitlePtBR()) { submit(.paidJev) }.disabled(!entry.enabled)
    }

    private func submit(_ operation: ProviderDraft.Operation) {
        draft.submit(operation, model: model, done: done)
    }
}

@MainActor @Observable
final class ProviderDraft {
    enum Operation { case save, test, paidJev }

    var original: ConfiguredProvider
    var entry: ConfiguredProvider
    var key = ""

    init(_ entry: ConfiguredProvider) {
        original = entry
        self.entry = entry
    }

    var draftKey: Secret? {
        entry.type == .chatGPTSubscription || key.isEmpty ? nil : Secret(key)
    }

    /// Saves only the enabled flag so leaving with List keeps the toggle, without
    /// writing an unsaved key or other draft fields.
    func persistEnabled(_ enabled: Bool, model: ShellModel) {
        guard model.ready, !model.busy else { return }
        let previous = entry.enabled
        entry.enabled = enabled
        var saved = original
        saved.enabled = enabled
        model.perform { [self] in
            do {
                try await model.save(saved)
                original.enabled = enabled
            } catch {
                entry.enabled = previous
                throw error
            }
        }
    }

    func submit(_ operation: Operation, model: ShellModel, done: @escaping () -> Void) {
        guard model.ready, !model.busy else { return }
        let secret = draftKey
        if secret != nil && key.trimmingCharacters(in: .whitespacesAndNewlines).count < OnboardingFlow.minimumAPIKeyLength {
            model.notice = appText("A chave é curta demais. Confira e tente novamente.", "The key is too short. Check it and try again.", chinese: "密钥过短，请检查后重试。")
            return
        }
        let typed = key
        key = ""
        let entry = self.entry
        let changed = entry != original
        // A new key may be of an account that pays another way, unless the person has just chosen one.
        let asksPlan = secret != nil && entry.openCodePlan != nil && entry.openCodePlan == original.openCodePlan
        model.perform { [self] in
            var saved = entry
            if let secret, asksPlan {
                let entries = await model.following(secret, in: entry)
                saved = entries[0]
                self.entry = saved
                do { try await model.save(entries, key: secret) } catch let error as UnsuitableModel {
                    key = typed
                    throw error
                }
            } else if operation == .save || secret != nil || changed { try await model.save(entry, key: secret) }
            switch operation {
            case .save: done()
            case .test: await model.checkProvider(saved)
            case .paidJev: await model.checkJevWithRealCall(saved)
            }
        }
    }
}
