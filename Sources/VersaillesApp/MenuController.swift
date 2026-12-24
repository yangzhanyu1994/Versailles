import AppKit
import Darwin
import VersaillesCore
import VersaillesMac
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

@MainActor
final class MenuController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let reports = FailureReportWindow(endpoint: FailureReportWindow.configuredEndpoint())
    private let idleDemo = CommandLine.arguments.contains("--demo-idle")
    private var once: Bool { idleDemo || CommandLine.arguments.contains("--demo") }
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let activate = NSMenuItem(title: appText("Ativar demonstração", "Start Demo", chinese: "开始演示"), action: #selector(toggle), keyEquivalent: "")
    private let listen = NSMenuItem(title: appText("Ativar escuta", "Start Listening", chinese: "开始聆听"), action: #selector(toggleListening), keyEquivalent: "")
    /// Calling by voice is on and cannot work: what is missing. The click shows it in Ajustes.
    private let notListening = NSMenuItem(title: "", action: #selector(voiceSettings), keyEquivalent: "")
    private let notListeningLine = NSMenuItem.separator()
    /// Only in an ordinary start: tests and demonstrations look for nothing.
    private var updates: UpdateModel?
    private let update = NSMenuItem(title: UpdateText().look, action: #selector(updateItem), keyEquivalent: "")
    private let updated = NSMenuItem(title: "", action: #selector(whatChanged), keyEquivalent: "")
    private var appOverride: AppComposition?
    private lazy var defaultApp = AppComposition(stateChanged: { [weak self] state in
        self?.updateIcon(state)
    }, activated: { [weak self] in self?.toggleListening() })
    private var app: AppComposition { appOverride ?? defaultApp }
    private var overlay: NotchOverlay { app.overlay }
    private var demo: Task<Void, Never>?
    private let agentTest: AgentTestOptions.Parsed
    /// The app that was in front when the test mode started (see `AgentTestFrontApplication`).
    private let agentTestFront: AgentTestFrontApplication?
    private var agentTestRunner: AgentTestRunner?
    /// Agent test mode with `--agent-test-audio`: the recording in the microphone's place.
    private var recording: AgentTestAudioInput?
    private var testing: Bool { agentTest != .disabled }
    /// Opened from outside Applications: only the alert runs, and nothing of the app is made.
    private var mustMove = false
    private var automatic: Bool { testing || once || CommandLine.arguments.contains("--demo-fastpath") }

    init(agentTest: AgentTestOptions.Parsed = .disabled, agentTestFront: AgentTestFrontApplication? = nil) {
        self.agentTest = agentTest
        self.agentTestFront = agentTestFront
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if !testing, AppLocation.mustMove() {
            mustMove = true
            AppLocation.askToMove()
            NSApp.terminate(nil)
            return
        }
        // Before anything touches `app`: with a recording, no app instance may hold the real microphone.
        if case let .enabled(options) = agentTest, let audio = options.audio {
            do {
                recording = AgentTestAudioInput(recording: try AgentTestWAV.load(audio.file))
            } catch {
                AgentTestRunner.reportError("\(error)", options: options)
                return
            }
            appOverride = AppComposition(
                stateChanged: { [weak self] state in self?.updateIcon(state) },
                activated: {}, recording: recording)
        }
        Task { await app.startInstalledApplications() }
        Task(priority: .utility) { await app.warmSpeechCacheIfNeeded() }
        let menu = NSMenu()
        notListening.target = self
        notListening.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
        for item in [notListening, notListeningLine] {
            item.isHidden = true
            menu.addItem(item)
        }
        listen.target = self
        activate.target = self
        menu.addItem(listen)
        menu.addItem(withTitle: appText("Digitar comando…", "Type a Command…", chinese: "输入指令…"), action: #selector(typeCommand), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: appText("Ajustes…", "Settings…", chinese: "设置…"), action: #selector(preferences), keyEquivalent: ",").target = self
        menu.addItem(withTitle: FailureReportStrings.reportAction() + "…",
                     action: #selector(reportFailure), keyEquivalent: "").target = self
        menu.addItem(activate)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Versailles \(AppVersion.current)", action: nil, keyEquivalent: "")
        updated.target = self
        updated.isHidden = true
        menu.addItem(updated)
        update.target = self
        menu.addItem(update)
        menu.delegate = self
        menu.addItem(.separator())
        menu.addItem(withTitle: appText("Sair do Versailles", "Quit Versailles", chinese: "退出 Versailles"), action: #selector(NSApplication.terminate(_:)),
                     keyEquivalent: "q")
        item.menu = menu
        installEditingMenu()
        app.stopRequested = { [weak self] in
            guard let self else { return }
            if demo != nil { stop() } else { app.stop() }
        }
        app.retryRequested = { [weak self] in
            guard let self else { return }
            if demo != nil { start() } else { toggleListening() }
        }
        updateIcon(.idle)
        if case let .enabled(options) = agentTest {
            // Same path as "Type a Command…" (`run(.text)`), minus the dialog and the onboarding gate.
            var paidTransport: PaidCallLimitedTransport?
            if options.loadKeys {
                do {
                    let keyEnv = try AgentTestKeys.loadEnvironment(
                        from: AgentTestKeys.defaultFileURL,
                        expectedOwnerID: UInt64(getuid()))
                    let overlay = EnvironmentSecretStore(environment: keyEnv)
                    let secrets = LayeredSecretStore(overlay: overlay, base: KeychainSecretStore())
                    let limited = PaidCallLimitedTransport(
                        base: URLSessionTransport(),
                        limit: PaidCallLimitedTransport.defaultLimit,
                        onLimitExceeded: { [weak self] in
                            Task { @MainActor in self?.app.stop() }
                        })
                    paidTransport = limited
                    appOverride = AppComposition(
                        stateChanged: { [weak self] state in self?.updateIcon(state) },
                        activated: { [weak self] in self?.toggleListening() },
                        secrets: secrets,
                        transport: limited,
                        usesTestKeys: true,
                        recording: recording)
                } catch {
                    AgentTestRunner.reportError("keys file: \(error)", options: options)
                    return
                }
            }
            let runner = AgentTestRunner(options: options, app: app, paidCallTransport: paidTransport,
                                         front: agentTestFront, recording: recording)
            agentTestRunner = runner
            Task { await runner.run() }
        } else if case let .invalid(message) = agentTest {
            if !AgentTestRunner.reportInvalid(message, arguments: CommandLine.arguments) { NSApp.terminate(nil) }
        } else if once {
            let agent = Bundle.main.object(forInfoDictionaryKey: "LSUIElement") as? Bool
            print("Dobra accessory=\(NSApp.activationPolicy() == .accessory) LSUIElement=\(agent == true)")
            start()
        } else if automatic {
            Task {
                let success = await app.run(.calculator("abre a Calculadora"))
                print("Dobra FastPath calculator=\(success)")
                NSApp.terminate(nil)
            }
        } else {
            app.recoverVolume()
            let updates = UpdateModel.live()
            self.updates = updates
            app.model.updates = updates
            updates.isFree = { [weak self] in self?.demo == nil && self?.app.isFree == true }
            updates.announce = { [weak self] in self?.announce($0) ?? false }
            updates.changed = { [weak self] in self?.showUpdate() }
            app.becameFree = { [weak updates] in updates?.settled() }
            app.acceptsVoiceCalls = { [weak self] in self?.demo == nil }
            Task {
                ShortcutTrace.log("launch: loading settings")
                await app.model.load()
                ShortcutTrace.log("launch: configured=\(configured) registered=\(app.shortcut.value != nil) "
                    + "modifiers=\(app.shortcut.isObservingModifiers)")
                app.startWake()
                updates.start()
                let replay = ProcessInfo.processInfo.environment["VERSAILLES_REPLAY_ONBOARDING"] == "1"
                if !configured || replay {
                    app.setup.show(animate: replay || (app.model.ready && app.model.state.currentStep == .welcome))
                }
                else if app.model.notice != nil { app.settings.show() }
            }
        }
    }

    private func installEditingMenu() {
        let main = NSMenu()
        main.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = NSMenu(title: "Versailles")
        let edit = NSMenu(title: appText("Editar", "Edit", chinese: "编辑"))
        edit.addItem(withTitle: appText("Recortar", "Cut", chinese: "剪切"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: appText("Copiar", "Copy", chinese: "复制"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: appText("Colar", "Paste", chinese: "粘贴"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: appText("Selecionar tudo", "Select All", chinese: "全选"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        main.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = edit
        NSApp.mainMenu = main
    }

    private var configured: Bool { app.model.ready && app.model.state.currentStep == .completed }

    func applicationDidBecomeActive(_ notification: Notification) {
        guard !mustMove, !automatic, app.model.ready else { return }
        app.shortcut.revalidate()
        app.refreshWake()
        Task { await app.model.refreshPermissions() }
    }

    /// The app lives in the menu bar: opening it again from Applications shows its window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !mustMove, !automatic, demo == nil else { return false }
        show(ReopenedApp.window(ready: app.model.ready, loading: app.model.busy, step: app.model.state.currentStep))
        return false
    }

    /// A new version that is ready goes in now, when nothing is going on any more.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let updates, updates.installsOnLeaving else { return .terminateNow }
        app.stop()
        Task {
            let leaves = await updates.install()
            sender.reply(toApplicationShouldTerminate: leaves)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard !mustMove else { return }
        app.giveVolumeBack()
        app.shortcut.unregister()
        demo?.cancel()
        app.stopWake()
        app.stop()
    }

    @objc private func reportFailure() { reports.show() }

    @objc private func preferences() {
        guard demo == nil else { return }
        show(configured ? .settings : .setup)
    }

    @objc private func voiceSettings() {
        guard demo == nil else { return }
        guard configured else { return show(.setup) }
        app.setup.window.close()
        app.settings.showWake()
    }

    private func show(_ window: ReopenedApp) {
        switch window {
        case .settings:
            app.setup.window.close()
            app.settings.show()
        case .setup: app.setup.show()
        case .nothing: break
        }
    }

    // MARK: Updates

    @objc private func updateItem() {
        guard let updates else { return }
        switch updates.phase {
        case .ready: updates.restart()
        case let .available(version): updates.openChanges(of: version)
        default:
            if configured, demo == nil {
                app.setup.window.close()
                app.settings.showGeneral()
            }
            updates.check()
        }
    }

    @objc private func whatChanged() {
        guard let version = updated.representedObject as? AppVersionNumber else { return }
        updates?.openChanges(of: version)
    }

    private func showUpdate() {
        guard let updates else { return }
        let text = UpdateText()
        switch updates.phase {
        case let .ready(version): update.title = updates.restartsWhenFree ? text.restartsSoon : text.restart(version)
        case let .available(version): update.title = text.available(version)
        default: update.title = text.look
        }
    }

    /// Not over what the person is typing.
    private func announce(_ text: String) -> Bool {
        guard configured, CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) > 5
        else { return false }
        return overlay.showNotice(UpdateText().noticeTitle, text)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        showUpdate()
        let wake = app.model.wake
        let missing = wake.unavailability ?? (wake.downloadProgress == nil ? nil : .speechModelNotInstalled)
        notListening.isHidden = missing == nil
        notListeningLine.isHidden = notListening.isHidden
        if let reason = missing {
            notListening.title = WakeSettingsText.notListening(reason, downloading: wake.downloadProgress)
        }
        let version = updates?.updatedTo
        updated.isHidden = version == nil
        updated.representedObject = version
        if let version { updated.title = UpdateText().updated(version) }
    }

    /// Said once. The click on it comes after the menu closes.
    func menuDidClose(_ menu: NSMenu) {
        guard !updated.isHidden else { return }
        Task { [weak self] in self?.updates?.updateWasSeen() }
    }

    @objc private func toggleListening() {
        ShortcutTrace.log("toggleListening demo=\(demo != nil) invoking=\(app.invoking) running=\(app.running) "
            + "configured=\(configured)")
        if demo != nil { stop(); return }
        if app.invoking { app.toggleInvocation(); return }
        if app.running { app.stop(); return }
        guard configured else { preferences(); return }
        app.model.notice = nil
        app.toggleInvocation()
    }

    @objc private func typeCommand() {
        guard demo == nil, !app.running else { return }
        guard configured else { preferences(); return }
        app.model.notice = nil
        app.toggleInvocation(textOnly: true)
    }

    private func updateIcon(_ state: AgentState) {
        listen.title = app.running && state != .idle ? appText("Parar", "Stop", chinese: "停止") : appText("Ativar escuta", "Start Listening", chinese: "开始聆听")
        item.button?.image = MenuIcon.image(for: state)
        item.button?.toolTip = "Versailles · \(state.dobraTitle)"
        if state == .idle { app.settled() }
        if once { print("Dobra state=\(state.rawValue) template=\(item.button?.image?.isTemplate == true)") }
    }

    @objc private func toggle() {
        guard !app.running && !app.model.busy else { return }
        if demo == nil {
            app.setup.window.close()
            app.settings.window.close()
            start()
        } else { stop() }
    }

    private func start() {
        demo?.cancel()
        activate.title = appText("Parar demonstração", "Stop Demo", chinese: "停止演示")
        demo = Task {
            do {
                try await playDemo()
                try Task.checkCancellation()
                await finish()
            } catch {
                // Stop and retry own the replacement task and its UI.
            }
        }
    }

    private func stop() {
        demo?.cancel()
        demo = Task { await finish() }
    }

    private func finish() async {
        await overlay.hide()
        guard !Task.isCancelled else { return }
        updateIcon(.idle)
        activate.title = appText("Ativar demonstração", "Start Demo", chinese: "开始演示")
        if once {
            do { try await Task.sleep(for: .milliseconds(850)) } catch { return }
            report()
            NSApp.terminate(nil)
        }
        demo = nil
    }

    private func report() {
        guard once else { return }
        let panels = NSApp.windows.compactMap { $0 as? NSPanel }.filter { $0.isVisible && $0.level == .screenSaver }
        let interactive = panels.filter { !$0.ignoresMouseEvents }
        let nonactivating = panels.allSatisfy { $0.styleMask.contains(.nonactivatingPanel) && !$0.canBecomeKey }
        let focus = panels.contains { $0.isKeyWindow || $0.isMainWindow }
        print("Dobra panels=\(panels.count) interactive=\(interactive.count) nonactivating=\(nonactivating)"
              + " focus=\(focus) active=\(NSApp.isActive)")
    }

    private func show(_ state: AgentState, detail: String? = nil) async throws {
        try Task.checkCancellation()
        updateIcon(state)
        await overlay.show(state: state, detail: detail)
    }

    private func playDemo() async throws {
        try await show(.idle)
        try await Task.sleep(for: idleDemo ? .seconds(20) : .milliseconds(1200))
        report()
        if idleDemo { return }
        try await show(.listening)
        for sample in 0..<60 {
            let t = Double(sample) / 30
            let level = 0.1 + 0.88 * pow(abs(sin(3.3 * t)), 0.7) * (0.68 + 0.32 * cos(21 * t))
            overlay.updateAudioLevel(Float(level))
            try await Task.sleep(for: .milliseconds(33))
        }
        report()
        try await show(.thinking)
        try await Task.sleep(for: .milliseconds(1450))
        try await show(.acting)
        try await Task.sleep(for: .milliseconds(450))
        let screen = NSScreen.main?.frame ?? .zero
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let target = Rect(x: screen.midX + 64, y: top - screen.midY, width: 96, height: 36)
        await overlay.highlight(target, style: .pulse)
        await overlay.showPointerIntent(at: target.center)
        try await Task.sleep(for: .milliseconds(1650))
        report()
        try Task.checkCancellation()
        updateIcon(.awaitingConfirmation)
        let request = ConfirmationRequest(
            id: UUID(), summary: appText("Simular envio do e-mail?", "Simulate sending the email?", chinese: "模拟发送邮件吗？"), risk: .medium,
            step: ActionStep(id: UUID(), action: .click(target: .point(target.center), button: .left, count: 1),
                             origin: .user), expiresAt: Date().addingTimeInterval(once ? 3 : 10))
        let inspection = Task {
            guard once else { return }
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            report()
        }
        let accepted = await overlay.requestConfirmation(request)
        inspection.cancel()
        if once { print("Dobra confirmed=\(accepted) simulated=true") }
        if accepted {
            try await show(.idle, detail: appText("Envio simulado", "Sending simulated", chinese: "已模拟发送"))
            try await Task.sleep(for: .milliseconds(1200))
        } else {
            try await show(.interrupted, detail: appText("Nenhum envio", "Nothing sent", chinese: "未发送"))
            try await Task.sleep(for: .milliseconds(1500))
        }
        try await show(.error, detail: appText("Sem conexão · simulação", "No connection · simulation", chinese: "无网络连接 · 模拟"))
        try await Task.sleep(for: .milliseconds(2200))
        report()
    }
}
