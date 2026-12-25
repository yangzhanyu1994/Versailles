import Foundation
import Observation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

/// The same flow, store and provider factories back onboarding, settings and live sessions.
@MainActor @Observable
public final class ShellModel {
    let flow: OnboardingFlow
    let parakeet: ParakeetControl
    /// "Acionar pela voz": what Ajustes changed, and why the listening cannot run.
    public let wake = WakeStatusModel()
    /// The final test of the setup, said with the shortcut held.
    public let spokenTest = SpokenTest()
    @ObservationIgnored private var demoPageShown = false
    @ObservationIgnored public var updates: UpdateModel?
    private let permissions: any PermissionsProvider
    private let store: ConfigurationStore
    private let factory: ProviderFactory
    let modelTransport: any HTTPTransport
    let secrets: any SecretStore
    @ObservationIgnored private(set) lazy var chatGPT = ChatGPTSignInModel(
        secretStore: secrets, transport: modelTransport, defaults: defaults,
        onChange: { [weak self] _ in Task { await self?.chatGPTAccountChanged() } }
    )
    @ObservationIgnored private(set) lazy var claudeCode = ClaudeCodeSubscriptionModel(
        consent: ClaudeCodeRiskConsent(defaults: defaults)
    )
    var claudeState: ClaudeCodeSubscriptionModel.State?
    let defaults: UserDefaults
    private let shortcut: GlobalShortcut
    private let runDemo: @MainActor (String) async -> CalculatorDemoResult
    private let onMute: @MainActor (Bool) -> Void
    private let appleSpeechAssets: AppleSpeechAssets
    /// Set once the Apple model for the voice language was seen installed, so the shortcut does not ask the system every time.
    private var appleModelVerified = false
    /// The language the recognizer is asked for (the same one `prewarmVoice` and the invocation use).
    private var voiceLanguage: String { speechLanguage.locale() }
    private(set) var speechLanguage: SpeechLanguage
    var minicpmSettings = MiniCPMRealtimeSettings()
    var minicpmHasKey = false
    var minicpmDiagnostic = ""
    var minicpmTesting = false
    /// Permissions the person asked for, or went to System Settings for, since the app opened.
    private(set) var askedPermissions: Set<Permission> = []
    @ObservationIgnored var systemAudio = SystemAudioTapPermission.shared
    private var isAskingSystemAudio = false
    /// Takes a picture of the screen and throws it away. With Screen Recording allowed, macOS still asks once more at the
    /// first picture: asked for on the page of the permissions, the question comes beside what explains it.
    @ObservationIgnored public var firstPicture: (@Sendable () async -> Void)?
    @ObservationIgnored private var permissionsPageShown = false
    /// Called once, when the setup is over: at launch if it already was.
    @ObservationIgnored public var setupFinished: (@MainActor () -> Void)?
    @ObservationIgnored private let reopen: @MainActor () -> Bool
    private(set) var rows: [PermissionItemState] = []
    private(set) var recommendation: SpeechRecommendation?
    private(set) var descriptor: OnboardingStepDescriptor?
    private(set) var configuration = ProvidersConfiguration()
    private(set) var issues: [ProviderBuildIssue] = []
    private(set) var connectionStatuses: [ProviderID: ProviderConnectionStatus] = [:]
    // Only the runtime's closed codes survive a reload. The detailed report stays in memory.
    private var connectionErrors: [ProviderID: String] = [:]
    private(set) var modelListErrors: [ProviderID: String] = [:]
    public private(set) var state = OnboardingState()
    public private(set) var silent: Bool
    /// What the person chose for "Abaixar o som enquanto você fala"; nil until they do.
    private(set) var lowersSoundChoice: Bool?
    /// The app can hear the Mac's sound, and so take the music out of the microphone. Read again with the permissions.
    private(set) var separatesVoice = false
    /// What the next listening does (`ListeningVolume`).
    var lowersSound: Bool { ListeningVolume.isEnabled(choice: lowersSoundChoice, separatesVoice: separatesVoice) }
    /// "Reduzir ruído" (`VoiceInputSettings`).
    private(set) var reduceNoise: Bool
    /// The person changed "Reduzir ruído", already saved.
    @ObservationIgnored public var reduceNoiseChanged: @MainActor () -> Void = {}
    public private(set) var ready = false
    public private(set) var busy = false
    public var notice: String?
    var shortcutDraft = "Option+Space"
    var shortcutPressed: Bool { shortcut.feedback.pressed }
    var shortcutRegistered: Bool { shortcut.value == state.globalShortcut }
    var canContinue: Bool {
        switch state.currentStep {
        case .welcome: return true
        case .shortcutAndDemo:
            return (state.demoCompleted || state.demoSkipped) && shortcutRegistered && shortcutDraft == state.globalShortcut
        default: return descriptor?.isComplete == true
        }
    }

    static let presets = ProvidersConfiguration.defaults.providers + [
        ConfiguredProvider.doubaoASR(), .doubaoTTS(), .openAISpeechToText(enabled: true), .openAITextToSpeech(enabled: true)
    ]

    var remainingPresets: [ConfiguredProvider] {
        Self.presets.filter { entry in !configuration.providers.contains { $0.id == entry.id } }
    }

    public init(permissions: any PermissionsProvider, hardware: any HardwareProfileProvider,
                secrets: any SecretStore, transport: any HTTPTransport,
                factories: PlatformProviderFactories, shortcut: GlobalShortcut,
                store: ConfigurationStore = .init(), progress: OnboardingStateStore? = .init(),
                defaults: UserDefaults = .standard, parakeetManager: ParakeetModelManager = .init(),
                appleSpeechAssets: AppleSpeechAssets = .system,
                reopen: (@MainActor () -> Bool)? = nil,
                runDemo: @escaping @MainActor (String) async -> CalculatorDemoResult,
                onMute: @escaping @MainActor (Bool) -> Void) {
        parakeet = ParakeetControl(service: .using(parakeetManager), defaults: defaults)
        self.reopen = reopen ?? { AppReopening.reopen() }
        self.permissions = permissions
        self.secrets = secrets
        modelTransport = transport
        self.shortcut = shortcut
        self.store = store
        self.defaults = defaults
        claudeState = ClaudeCodeRiskConsent(defaults: defaults).isAccepted ? nil : .riskNotAccepted
        self.runDemo = runDemo
        self.onMute = onMute
        self.appleSpeechAssets = appleSpeechAssets
        // Not `bool(forKey:)`: whoever never chose hears no spoken replies.
        silent = defaults.object(forKey: "Versailles.silent") as? Bool ?? true
        lowersSoundChoice = ListeningVolume.choice(in: defaults)
        reduceNoise = VoiceInputSettings.load(from: defaults).reduceNoise
        speechLanguage = .current(in: defaults)
        factory = ProviderFactory(secretStore: secrets, transport: transport, platformFactories: factories,
                                  claudeCodeConsent: ClaudeCodeRiskConsent(defaults: defaults))
        flow = OnboardingFlow(permissions: permissions, hardware: hardware, secretStore: secrets,
            configurationStore: store, transport: transport, platformFactories: factories, stateStore: progress,
            parakeetModelProvider: parakeet.service,
            parakeetModelDirectory: parakeetManager.modelDirectory)
        spokenTest.succeeded = { [weak self] in await self?.demoWasSpoken() }
    }

    public func load() async {
        guard !busy else {
            ShortcutTrace.log("load skipped: busy", level: .warning)
            return
        }
        busy = true
        defer { busy = false }
        do {
            configuration = try store.loadIfPresent() ?? .defaults
            _ = try await flow.restoreIfPresent()
            // The system language, never the one a past launch saved.
            await flow.setLocale(.system())
            if configuration.providers.contains(where: { $0.type == .chatGPTSubscription }) {
                await chatGPT.load()
            }
            connectionErrors.removeAll()
            modelListErrors.removeAll()
            await refreshConnectionStatuses()
            recommendation = await flow.evaluateSpeechRecommendation()
            await refreshMiniCPM()
            await refreshPermissions()
            shortcutDraft = state.globalShortcut
            parakeet.refreshVoiceResidency()
            ready = true
            notice = nil
            ShortcutTrace.log("load: step=\(state.currentStep.rawValue) shortcut=\(state.globalShortcut)")
            if state.currentStep.order >= OnboardingStep.shortcutAndDemo.order {
                do { try shortcut.register(state.globalShortcut) }
                catch {
                    ShortcutTrace.log("load: shortcut not registered: \(ShortcutTrace.describe(error))", level: .error)
                    notice = ShortcutHelp.notRegistered(state.globalShortcut, error: error)
                }
            } else {
                ShortcutTrace.log("load: shortcut not registered: onboarding before the shortcut step", level: .warning)
            }
            if state.currentStep.order >= OnboardingStep.providers.order { await inspectProviders() }
        } catch {
            ShortcutTrace.log("load failed: \(ShortcutTrace.describe(error))", level: .error)
            ready = false
            await FailureReportingModel.shared.recordSettingsFailure(code: "settings.load")
            notice = appText("Não foi possível ler os ajustes. Confira os arquivos de configuração e tente novamente.", "Couldn't read the settings. Check the configuration files and try again.", chinese: "无法读取设置，请检查配置文件后重试。")
        }
    }

    /// The voice of an agent test run, in place of the chosen one. Only here: the flow, which is what gets saved, keeps
    /// the person's.
    @ObservationIgnored public var voiceForThisRun: SpeechEngineOption?

    private func update() async {
        var current = await flow.currentState()
        if let voiceForThisRun {
            current.selectedSpeechEngine = voiceForThisRun
            current.skippedSteps.remove(.voice)
        }
        state = current
        descriptor = await flow.currentDescriptor()
        checkSeparation()
        followSpokenTest()
        takeFirstPicture()
        if state.currentStep == .completed, let finished = setupFinished {
            setupFinished = nil
            finished()
        }
    }

    public func refreshPermissions() async {
        rows = await flow.refreshPermissions()
        await update()
    }

    /// The page of the permissions came or went, in the setup.
    func permissionsPageChanged(shown: Bool) {
        permissionsPageShown = shown
        takeFirstPicture()
    }

    /// Once per launch, and nobody waits for it: macOS may answer only after the person does.
    private func takeFirstPicture() {
        guard permissionsPageShown, state.currentStep == .permissions,
              state.permissionStatuses[.screenRecording] == .granted, let picture = firstPicture else { return }
        firstPicture = nil
        Task.detached(priority: .utility) { await picture() }
    }

    public func hasAccess(voice: Bool) async -> Bool {
        await missingPermission(voice: voice) == nil
    }

    /// The first permission that is off, in the order the person is asked for them, or nil when all needed are on.
    public func missingPermission(voice: Bool) async -> Permission? {
        await refreshPermissions()
        let needed: [Permission] = [.accessibility, .inputMonitoring]
            + (voice ? [.microphone] : [])
            + (voice && state.selectedSpeechEngine == .appleSpeech ? [.speechRecognition] : [])
        return needed.first { state.permissionStatuses[$0] != .granted }
    }

    /// macOS may apply these two only to a new process, so they can read as off after being turned on.
    var mayNeedReopening: Bool {
        askedPermissions.contains { Self.requestMayShowNoPrompt($0) && state.permissionStatuses[$0] != .granted }
    }

    func reopenApp() async {
        try? await flow.persist()
        guard !reopen() else { return }
        notice = appText("Não foi possível reabrir. Saia do Versailles pelo menu e abra de novo.",
                         "Could not reopen. Quit Versailles from its menu and open it again.")
    }

    func openSettings(for permission: Permission) async {
        askedPermissions.insert(permission)
        await flow.openSystemSettings(for: permission)
    }

    /// What to offer about the sound of the Mac alone; nil when Screen Recording already gives it, or before macOS 14.2.
    var systemAudioOffer: SystemAudioOffer? {
        guard systemAudio.isSupported, state.permissionStatuses[.screenRecording] != .granted else { return nil }
        if isAskingSystemAudio { return .asking }
        return systemAudio.wasAsked ? .asked : .offered
    }

    /// The person clicked "Permitir": the only place that makes macOS ask for the sound of the Mac. Not under `busy`:
    /// it lasts as long as the question may.
    func allowSystemAudio() async {
        guard systemAudioOffer == .offered else { return }
        isAskingSystemAudio = true
        defer {
            isAskingSystemAudio = false
            checkSeparation()
        }
        guard await !systemAudio.ask() else { return }
        notice = appText("Não foi possível pedir agora. Tente de novo.", "Couldn't ask right now. Try again.", chinese: "暂时无法请求，请重试。")
    }

    func request(_ permission: Permission) async {
        askedPermissions.insert(permission)
        let result = await permissions.request(permission)
        await refreshPermissions()
        // When macOS already holds an answer for this app (for example after the signature changed), these two
        // requests show no prompt and the button looks dead: send the person to the right pane instead.
        // Only the Settings URL is opened; the privacy database is never touched.
        guard Self.requestMayShowNoPrompt(permission), result != .granted,
              state.permissionStatuses[permission] != .granted else { return }
        await permissions.openSystemSettings(for: permission)
        notice = Self.silentRequestNotice(preferredLanguages: Locale.preferredLanguages)
    }

    /// Screen recording and Input Monitoring requests are silent when macOS keeps a stored answer.
    static func requestMayShowNoPrompt(_ permission: Permission) -> Bool {
        permission == .screenRecording || permission == .inputMonitoring
    }

    /// Short line shown when a request came back without granting, in the system language.
    static func silentRequestNotice(preferredLanguages: [String]) -> String {
        appText("Ligue o Versailles na lista e reabra o app. Se ele já estiver ligado, remova-o com − e adicione de novo com +.",
                "Turn on Versailles in the list, then reopen the app. If it is already on, remove it with − and add it again with +.",
                preferredLanguages: preferredLanguages)
    }

    func perform(_ work: @escaping @MainActor () async throws -> Void) {
        guard ready, !busy else { return }
        busy = true
        notice = nil
        Task {
            defer { busy = false }
            do {
                try await work()
                try await flow.persist()
            } catch is GlobalShortcut.ShortcutError {
                notice = appText("Atalho inválido ou em uso. Tente outra combinação.", "Shortcut invalid or already in use. Try another combination.", chinese: "快捷键无效或已被占用，请换一个组合键。")
            } catch let error as UnsuitableModel {
                notice = error.message
            } catch {
                await FailureReportingModel.shared.recordSettingsFailure(code: "settings.save")
                notice = appText("Não foi possível salvar. Confira os dados, as permissões e o acesso às Chaves.", "Couldn't save. Check the details, the permissions, and access to the keychain.", chinese: "无法保存，请检查填写的内容、权限和钥匙串访问设置。")
            }
            await update()
        }
    }

    func next(skip: Bool = false) async throws {
        if skip {
            if state.currentStep == .shortcutAndDemo {
                try await skipDemo()
            } else {
                try await flow.skipCurrentStep()
            }
        } else {
            guard canContinue else { throw VersaillesError.invalidInput("incomplete step") }
            if state.currentStep == .welcome { await flow.acknowledgeWelcome() }
            try await flow.advance()
        }
        await update()
        if state.currentStep == .providers { await inspectProviders() }
        if state.currentStep == .shortcutAndDemo {
            do { try shortcut.register(state.globalShortcut) }
            catch { notice = ShortcutHelp.notRegistered(state.globalShortcut, error: error) }
        }
    }

    func back() async throws {
        guard state.currentStep.order > 0 else { return }
        try await flow.goTo(step: OnboardingStep.allOrdered[state.currentStep.order - 1])
        await update()
    }

    public func refreshSpeechRecommendation() async {
        recommendation = await flow.evaluateSpeechRecommendation()
    }

    func choose(_ option: SpeechEngineOption) async throws {
        if option == .parakeetLocal {
            do { try await parakeet.prepare() }
            catch is CancellationError {
                notice = appText("Preparação cancelada. O modelo continua neste Mac.", "Preparation canceled. The model is still on this Mac.", chinese: "准备已取消，模型仍保存在这台 Mac 上。")
                return
            } catch ParakeetControl.PreparationError.timedOut {
                notice = appText("A preparação passou de um minuto. Tente de novo ou escolha outra voz.", "Preparation took more than a minute. Try again or choose another voice.", chinese: "准备时间超过一分钟，请重试或选择其他语音引擎。")
                return
            } catch {
                notice = appText("Não foi possível preparar o Parakeet Ultra. Confira o modelo e tente novamente.", "Couldn't prepare Parakeet Ultra. Check the model and try again.", chinese: "无法准备 Parakeet Ultra，请检查模型后重试。")
                return
            }
        }
        try await flow.selectSpeechEngine(option)
        appleModelVerified = false
        await refreshSpeechRecommendation()
        await update()
        if option == .appleSpeech { await prepareAppleModel() }
    }

    /// The person just picked the Apple voice: if the model for the language is not installed, asks the system
    /// to download it the normal way. The choice stays either way; the notice says what happened.
    private func prepareAppleModel() async {
        let language = voiceLanguage
        switch await appleSpeechAssets.readiness(language) {
        case .needsDownload:
            notice = appText("Baixando o modelo da Apple para \(language)…", "Downloading Apple's model for \(language)…", chinese: "正在下载 \(language) 的 Apple 语音模型…")
            do {
                let result = try await appleSpeechAssets.install(language)
                appleModelVerified = result == .ready
                notice = result == .ready || result == .unknown
                    ? appText("Modelo da Apple para \(language) pronto.", "Apple's model for \(language) is ready.", chinese: "\(language) 的 Apple 语音模型已就绪。")
                    : VoiceProblem.appleModelDownloadFailed(language).message()
            } catch {
                notice = VoiceProblem.appleModelDownloadFailed(language).message()
            }
            ShortcutTrace.log("voice provider selected=apple-speech available=\(appleModelVerified) reason=model-download")
        case .ready:
            appleModelVerified = true
        case .languageUnsupported:
            notice = VoiceProblem.appleLanguageUnsupported(language).message()
        case .requiresNewerMacOS:
            notice = VoiceProblem.appleRequiresNewerMacOS.message()
        case .unknown:
            break
        }
    }

    /// Saved at once; the next request, answer and call by voice use it.
    func setSpeechLanguage(_ language: SpeechLanguage) async {
        let before = voiceLanguage
        speechLanguage = language
        defaults.set(language.rawValue, forKey: SpeechLanguage.defaultsKey)
        guard voiceLanguage != before else { return }
        appleModelVerified = false
        if state.selectedSpeechEngine == .appleSpeech, !state.skippedSteps.contains(.voice) { await prepareAppleModel() }
        wake.speechLanguageChanged()
    }

    func mute(_ enabled: Bool) {
        silent = enabled
        defaults.set(enabled, forKey: "Versailles.silent")
        onMute(enabled)
    }

    /// The same two ways in as the capture's (`SystemAudioReference.Driver.live`): Screen Recording, or the tap.
    func checkSeparation() {
        separatesVoice = state.permissionStatuses[.screenRecording] == .granted || systemAudio.mayCapture
    }

    func setLowersSound(_ enabled: Bool) {
        lowersSoundChoice = enabled
        defaults.set(enabled, forKey: ListeningVolume.enabledKey)
    }

    func setReduceNoise(_ enabled: Bool) {
        reduceNoise = enabled
        VoiceInputSettings(reduceNoise: enabled).save(to: defaults)
        reduceNoiseChanged()
    }

    /// The shortcut recorder holds the hot key while it listens, so ⌥Espaço does not start a session.
    func suspendShortcut() { shortcut.suspend() }
    func resumeShortcut() throws { try shortcut.resume() }

    func applyShortcut() async throws {
        let prior = shortcut.value
        shortcutDraft = GlobalShortcut.spelling(shortcutDraft)
        try shortcut.register(shortcutDraft)
        do {
            try await flow.setGlobalShortcut(shortcutDraft)
            try await flow.persist()
        } catch {
            if let prior { try? shortcut.register(prior) } else { shortcut.unregister() }
            try? await flow.setGlobalShortcut(state.globalShortcut)
            throw error
        }
        await update()
        notice = appText("Atalho ativo.", "Shortcut on.", chinese: "快捷键已启用。")
    }

    func testDemo() async throws {
        guard shortcutRegistered, shortcutDraft == state.globalShortcut else {
            notice = DemoFailurePresentation.missingShortcut
            return
        }
        guard await hasAccess(voice: false) else {
            notice = DemoFailurePresentation.missingPermissions
            return
        }
        let result = await runDemo(flow.demoCommand())
        if let message = DemoFailurePresentation.message(for: result) {
            notice = message
            return
        }
        try await flow.markDemoCompleted()
        await update()
        notice = appText("A Calculadora foi aberta pelo Versailles.", "Versailles opened Calculator.", chinese: "Versailles 已打开计算器。")
    }

    /// The person chose a voice and gave it the microphone: the final test can be spoken.
    var canTestBySpeaking: Bool {
        guard let voice = state.selectedSpeechEngine, !state.skippedSteps.contains(.voice),
              state.permissionStatuses[.microphone] == .granted else { return false }
        return voice != .appleSpeech || state.permissionStatuses[.speechRecognition] == .granted
    }

    func demoPageChanged(shown: Bool) {
        demoPageShown = shown
        followSpokenTest()
    }

    /// The spoken test has the shortcut only while its page is on screen, whatever takes the person out of it.
    private func followSpokenTest() {
        guard demoPageShown, state.currentStep == .shortcutAndDemo, canTestBySpeaking, shortcutRegistered else {
            spokenTest.end()
            return
        }
        spokenTest.begin { [weak self] in await self?.prepareVoiceForTest() }
    }

    private func prepareVoiceForTest() async -> String? {
        do {
            let speech = try await voiceProviders().0
            await (speech as? any SpeechPrewarming)?.prepareForListening(locale: voiceLanguage)
            return nil
        } catch {
            return VoiceProblem.describing(error).message()
        }
    }

    private func demoWasSpoken() async {
        guard state.currentStep == .shortcutAndDemo else { return }
        do {
            try await flow.markDemoCompleted()
            try await flow.persist()
        } catch {
            notice = appText("Não foi possível salvar. Tente de novo.", "Couldn't save. Try again.", chinese: "无法保存，请重试。")
        }
        await update()
    }

    func skipDemo() async throws {
        guard shortcutRegistered, shortcutDraft == state.globalShortcut else {
            throw VersaillesError.invalidInput("shortcut is not registered")
        }
        try await flow.skipDemo()
        await update()
        notice = appText("Teste pulado. Você pode refazê-lo em Ajustes, na aba Atalho.", "Test skipped. You can run it again in Settings, on the Shortcut tab.", chinese: "已跳过测试。你可以在“设置”的“快捷键”中重新测试。")
    }

    private func chatGPTAccountChanged() async {
        let id = ChatGPTSubscriptionGenerator.Configuration.defaultID
        await flow.invalidateConnectionStatus(for: id)
        connectionErrors[id] = nil
        modelListErrors[id] = nil
        await refreshConnectionStatuses()
        await inspectProviders()
        do { try await flow.persist() }
        catch { notice = appText("Não foi possível atualizar o estado da conexão do ChatGPT.", "Couldn't update the ChatGPT connection status.", chinese: "无法更新 ChatGPT 连接状态。") }
    }

    func availableModels(_ entry: ConfiguredProvider, key: Secret?) async -> [String] {
        guard ready, !busy, !Task.isCancelled else { return [] }
        busy = true
        defer { busy = false }
        notice = nil
        modelListErrors[entry.id] = nil
        let result = await fetchModelList(entry, key: key)
        guard !Task.isCancelled else { return [] }
        switch result {
        case .loaded(let models) where !models.isEmpty:
            if entry.type == .chatGPTSubscription { return models.map(\.id) }
            return Array(Set(models.map(\.id))).sorted()
        case .unavailable(let report):
            notice = report.messagePtBR
        default:
            notice = appText("Lista indisponível. Digite o modelo.", "List unavailable. Enter the model.", chinese: "无法获取列表，请手动输入模型 ID。")
        }
        if configuration.providers.contains(where: { $0.id == entry.id }) {
            modelListErrors[entry.id] = notice
        }
        return []
    }

    func connectionError(for id: ProviderID) -> String? {
        if let message = connectionErrors[id] { return message }
        guard let status = connectionStatuses[id], status.state == .failed else { return nil }
        guard let entry = configuration.providers.first(where: { $0.id == id }) else { return status.detailPtBR }
        return status.detailPtBR(for: entry)
    }

    func refreshConnectionStatuses(afterSaving savedID: ProviderID? = nil) async {
        if configuration.providers.contains(where: { $0.type == .chatGPTSubscription }) {
            await chatGPT.load()
        }
        let updated = await flow.connectionStatuses(in: configuration)
        connectionErrors = connectionErrors.filter { id, _ in
            guard let status = updated[id], status == connectionStatuses[id] else { return false }
            // A local probe can fail before any connection record exists.
            return id != savedID || status.state == .failed
        }
        connectionStatuses = updated
    }

    func presentConnectionReport(_ report: ProviderConnectionReport?) async {
        await refreshConnectionStatuses()
        notice = report?.messagePtBR ?? appText("Provedor indisponível.", "Provider unavailable.", chinese: "服务商不可用。")
        guard let report, report.failure != .cancelled, report.failure != .noFreeEndpoint else { return }
        modelListErrors[report.providerID] = nil
        connectionErrors[report.providerID] = report.isSuccess ? nil : report.messagePtBR
    }

    private func inspectProviders() async {
        issues = await factory.build(configuration: configuration).issues
        _ = await flow.refreshDecisionKeyStatus(configuration: configuration)
        await update()
        // A saved key that cannot be read is never shown as a missing key: say why.
        if !state.configuredDecisionKeyPresent, let problem = await flow.decisionKeyReadProblem() {
            notice = problem.messagePtBR
        }
    }

    func moveProvider(_ id: ProviderID, to index: Int) async throws {
        let proposed = orderedProviders(moving: id, to: index)
        try await flow.saveProvidersConfiguration(proposed)
        configuration = proposed
        await refreshConnectionStatuses()
        await inspectProviders()
    }

    /// Drops the provider from the saved list. Its Keychain key stays, and a built-in
    /// preset can be added again from the "+" menu.
    func removeProvider(_ id: ProviderID) async throws {
        var proposed = configuration
        guard proposed.remove(providerID: id) else { return }
        try await flow.saveProvidersConfiguration(proposed)
        configuration = proposed
        connectionErrors[id] = nil
        modelListErrors[id] = nil
        await refreshConnectionStatuses()
        await inspectProviders()
    }

    func save(_ entry: ConfiguredProvider, key: Secret? = nil) async throws {
        // A subscription's reference holds the whole session, never an API key.
        try await save([entry], key: entry.type == .chatGPTSubscription || entry.type == .claudeCodeSubscription ? nil : key)
    }

    /// Saves entries that share one key, together.
    func save(_ entries: [ConfiguredProvider], key: Secret?) async throws {
        var proposed = configuration
        for entry in try await fitted(entries, key: key) {
            if let index = proposed.providers.firstIndex(where: { $0.id == entry.id && $0.effectiveKind == entry.effectiveKind }) {
                proposed.providers[index] = entry
            } else {
                proposed.providers.append(entry)
            }
        }
        if let key, key.reveal().trimmingCharacters(in: .whitespacesAndNewlines).count < OnboardingFlow.minimumAPIKeyLength {
            throw VersaillesError.invalidInput("key too short")
        }
        try await flow.saveProvidersConfiguration(proposed)
        configuration = proposed
        if let key {
            // Entries turned on again may each have a reference of their own.
            do { for ref in Set(entries.compactMap(\.secretRef)) { try await flow.saveAPIKey(key.reveal(), for: ref) } }
            catch {
                // The configuration may already have invalidated an earlier test.
                for entry in entries { await refreshConnectionStatuses(afterSaving: entry.id) }
                throw error
            }
        }
        for entry in entries {
            await refreshConnectionStatuses(afterSaving: entry.id)
            modelListErrors[entry.id] = nil
        }
        await inspectProviders()
        notice = appText("Ajustes do provedor salvos.", "Provider settings saved.", chinese: "已保存服务商设置。")
    }

    func test(_ entry: ConfiguredProvider) async {
        let result = await flow.testConnection(configuration: .init(providers: [entry]))
        await refreshConnectionStatuses()
        switch result {
        case .passed:
            notice = appText("Provedor pronto na verificação local. A API não foi consultada.", "Provider ready in the local check. The API wasn't contacted.", chinese: "本机检查通过，尚未调用 API。")
            if connectionStatuses[entry.id]?.state != .failed { connectionErrors[entry.id] = nil }
        default:
            notice = appText("Provedor indisponível. Confira a chave e se ele está ativo.", "Provider unavailable. Check the key and whether it's turned on.", chinese: "服务商不可用，请检查密钥并确认已启用该服务。")
            connectionErrors[entry.id] = notice
        }
    }

    public func routingServices(applications: (any FastPathApplicationResolving)? = nil) async -> RoutingServices {
        guard state.currentStep == .completed, !state.fastPathOnlyMode, state.configuredDecisionKeyPresent else {
            var local = RoutingServices(registry: ProviderRegistry(), applications: applications)
            if state.fastPathOnlyMode, state.configuredDecisionKeyPresent { local.missingDecision = .localMode }
            return local
        }
        let entries = configuration.providers.filter { $0.effectiveKind == .decision || $0.effectiveKind == .generator }
        return RoutingServices(registry: await factory.build(configuration: .init(providers: entries)).registry,
                               applications: applications)
    }

    /// After launch (and so after an app update): refills the Core ML compiled cache if needed.
    public func warmSpeechCacheIfNeeded() async { await parakeet.warmCompiledCacheIfNeeded() }

    /// Starts getting the chosen recognizer ready (model load, assets). Called the moment the
    /// shortcut is pressed so it overlaps with permission checks and the person speaking.
    public func prewarmVoice() async {
        guard let providers = try? await resolveVoiceProviders(),
              let speech = providers.0 as? any SpeechPrewarming, !Task.isCancelled else { return }
        await speech.prepareForListening(locale: voiceLanguage)
    }

    /// The press that prepared the recognizer did not become speech (a tap that types, or a microphone that is not
    /// there): Parakeet gives back what that press loaded, now instead of after its idle time, and stops that
    /// press's preparation. A model loaded before the press stays. Fixed words only in the log.
    public func voiceNotNeeded(reason: String) async {
        guard state.selectedSpeechEngine == .parakeetLocal, !state.skippedSteps.contains(.voice) else { return }
        let outcome = await parakeet.service.listeningNotNeeded()
        ShortcutTrace.log("voice model not needed reason=\(reason) action=\(outcome.rawValue)")
    }

    /// The speech providers for the voice the person chose, which is the source of truth: choosing Apple uses
    /// Apple Speech whatever `enabled` says in `providers.json`. Never falls back to cloud transcription when
    /// the person chose local speech. A voice that cannot be used throws a ``VoiceProblem`` that names why.
    public func voiceProviders() async throws -> (any SpeechToTextProvider, (any TextToSpeechProvider)?) {
        let selected = state.selectedSpeechEngine.map(\.rawValue) ?? "none"
        do {
            let providers = try await resolveVoiceProviders()
            ShortcutTrace.log("voice provider selected=\(providers.0.id.rawValue) available=true reason=ok")
            return providers
        } catch {
            let problem = VoiceProblem.describing(error)
            ShortcutTrace.log("voice provider selected=\(selected) available=false reason=\(problem.logReason)",
                              level: .warning)
            throw problem
        }
    }

    private func resolveVoiceProviders() async throws -> (any SpeechToTextProvider, (any TextToSpeechProvider)?) {
        guard let selected = state.selectedSpeechEngine, !state.skippedSteps.contains(.voice) else {
            throw VoiceProblem.noVoiceChosen
        }
        var entries = configuration.providers.filter {
            if $0.effectiveKind == .speechToText {
                if selected == .cloudBYOK { return $0.type == .doubaoASR || $0.type == .openAISpeech }
                return selected == .appleSpeech && $0.type == .apple
            }
            return $0.effectiveKind == .textToSpeech
        }
        if selected == .appleSpeech {
            try await requireAppleModel()
            // The choice decides, not a switch kept in a file: turn the entry on here, in memory only.
            if let index = entries.firstIndex(where: { $0.type == .apple && $0.effectiveKind == .speechToText }) {
                entries[index].enabled = true
            } else {
                entries.append(.appleSpeech())
            }
        }
        let build = await factory.build(configuration: .init(providers: entries))
        let registry = build.registry
        if selected == .parakeetLocal {
            guard let provider = await parakeet.service.readyProvider() else {
                throw VoiceProblem.parakeetNotReady
            }
            await registry.register(provider, priority: 100)
        }
        guard let speech = await registry.speechToTextProvider() else {
            throw cloudProblem(for: selected, entries: entries, build: build)
        }
        return (speech, await registry.textToSpeechProvider())
    }

    private func requireAppleModel() async throws {
        guard !appleModelVerified else { return }
        let language = voiceLanguage
        switch await appleSpeechAssets.readiness(language) {
        case .ready: appleModelVerified = true
        case .unknown: break
        case .needsDownload: throw VoiceProblem.appleModelNotDownloaded(language)
        case .languageUnsupported: throw VoiceProblem.appleLanguageUnsupported(language)
        case .requiresNewerMacOS: throw VoiceProblem.appleRequiresNewerMacOS
        }
    }

    /// Why no speech provider came out of the build: the key, the switch, or nothing more specific.
    private func cloudProblem(for selected: SpeechEngineOption, entries: [ConfiguredProvider],
                              build: ProviderBuildResult) -> VoiceProblem {
        let speechEntries = entries.filter { $0.effectiveKind == .speechToText }
        let name = speechEntries.first?.displayName ?? "OpenAI Speech-to-Text"
        guard selected == .cloudBYOK else { return .preparationFailed }
        if speechEntries.isEmpty { return .providerKeyMissing(name) }
        if build.issues.contains(where: { $0.kind == .missingSecret }) { return .providerKeyMissing(name) }
        if speechEntries.allSatisfy({ !$0.enabled }) { return .providerDisabled(name) }
        return .preparationFailed
    }

    /// MiniCPM-o 5.5 settings saved for this model, for the app target that cannot see `defaults`.
    public func loadedMiniCPMSettings() -> MiniCPMRealtimeSettings {
        MiniCPMRealtimeSettings.load(from: defaults)
    }

    func refreshMiniCPM() async {
        minicpmSettings = MiniCPMRealtimeSettings.load(from: defaults)
        minicpmDiagnostic = MiniCPMRealtimeSettings.loadDiagnostic(from: defaults)
        minicpmHasKey = ((try? await secrets.secret(for: MiniCPMRealtimeSettings.secretRef)) != nil)
    }

    func saveMiniCPM(_ settings: MiniCPMRealtimeSettings, key: String) async {
        do {
            _ = try settings.validatedEndpoint()
            settings.save(to: defaults)
            let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                try await secrets.setSecret(Secret(trimmed), for: MiniCPMRealtimeSettings.secretRef)
            }
            await refreshMiniCPM()
            notice = appText("Ajustes do MiniCPM-o 5.5 salvos.", "MiniCPM-o 5.5 settings saved.", chinese: "已保存 MiniCPM-o 5.5 设置。")
        } catch {
            notice = appText("Não foi possível salvar o MiniCPM-o 5.5. Confira o endereço.",
                             "Couldn't save MiniCPM-o 5.5. Check the endpoint.",
                             chinese: "无法保存 MiniCPM-o 5.5，请检查服务地址。")
        }
    }

    func testMiniCPM() async {
        minicpmTesting = true
        defer { minicpmTesting = false }
        do {
            guard let key = try await secrets.secret(for: MiniCPMRealtimeSettings.secretRef) else {
                minicpmDiagnostic = appText("Falta a chave da API.", "The API key is missing.", chinese: "缺少 API 密钥。")
                MiniCPMRealtimeSettings.saveDiagnostic(minicpmDiagnostic, to: defaults)
                return
            }
            let settings = MiniCPMRealtimeSettings.load(from: defaults)
            let configuration = MiniCPMRealtimeConfiguration(
                endpoint: settings.endpoint,
                mode: settings.mode,
                apiKey: key,
                systemPrompt: "Fixture connection check.",
                generateAudio: false,
                maxSliceNums: settings.maxSliceNums
            )
            let result = await MiniCPMRealtimeProbe.test(configuration: configuration)
            minicpmDiagnostic = result.ok
                ? appText("Conectado. Sessão \(result.sessionID).", "Connected. Session \(result.sessionID).",
                          chinese: "已连接。会话 \(result.sessionID)。")
                : appText("Falha na conexão: \(result.message)", "Connection failed: \(result.message)",
                          chinese: "连接失败：\(result.message)")
            MiniCPMRealtimeSettings.saveDiagnostic(minicpmDiagnostic, to: defaults)
        } catch {
            minicpmDiagnostic = appText("Falha na conexão.", "Connection failed.", chinese: "连接失败。")
            MiniCPMRealtimeSettings.saveDiagnostic(minicpmDiagnostic, to: defaults)
        }
    }

    func clearMiniCPMKey() async {
        try? await secrets.removeSecret(for: MiniCPMRealtimeSettings.secretRef)
        await refreshMiniCPM()
    }
}
