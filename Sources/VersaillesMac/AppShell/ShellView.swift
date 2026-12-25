import SwiftUI
import VersaillesCore
import VersaillesRuntime

enum SettingsTab: Hashable {
    case providers, voice, shortcut, actions, confirmations, appearance, permissions, privacy, general

    var pageIndex: Int {
        switch self {
        case .providers: 10
        case .voice: 11
        case .shortcut: 12
        case .actions: 13
        case .confirmations: 14
        case .appearance: 15
        case .permissions: 16
        case .privacy: 17
        case .general: 18
        }
    }
}

struct ShellView: View {
    let model: ShellModel
    let onboarding: Bool
    let scene: SetupPresentation
    let close: () -> Void
    @State private var finishing = false
    @AccessibilityFocusState private var headingFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Namespace private var shared

    private static let wakeSection = "wake"
    private var tab: SettingsTab { scene.tab }

    private var step: OnboardingStep {
        if onboarding { return model.state.currentStep }
        switch tab {
        case .providers: return .providers
        case .voice: return .voice
        case .shortcut, .actions, .confirmations, .appearance, .privacy, .general: return .shortcutAndDemo
        case .permissions: return .permissions
        }
    }
    private var demo: Bool { step == .shortcutAndDemo && scene.showingDemo && onboarding }
    private var shortcut: Bool { step == .shortcutAndDemo && !demo && onboarding }
    private var pageIndex: Int {
        guard onboarding else { return tab.pageIndex }
        return step == .completed ? 6 : demo ? 5 : step.order
    }
    private var spring: Animation { reduced ? .easeOut(duration: 0.18) : .spring(response: 0.45, dampingFraction: 0.83) }
    private var active: Bool { scene.visible && scene.contentVisible && !scene.animating }

    var body: some View {
        GeometryReader { proxy in
            let geometry = scene.geometry
            let size = geometry?.destination.size ?? proxy.size
            let center = geometry?.center ?? CGPoint(x: size.width / 2, y: size.height / 2)
            let source = geometry.map { CGPoint(x: $0.source.x, y: $0.source.y + 64) } ?? center
            if let geometry, !scene.expanded {
                SetupFlight(scene: scene, geometry: geometry)
            }
            if onboarding {
                SetupGlass(scene: scene, opaque: opaque)
                    .frame(width: scene.expanded ? size.width : 56, height: scene.expanded ? size.height : 56)
                    .keyframeAnimator(initialValue: 0.0, trigger: pageIndex) { [reduced] view, stretch in
                        view.scaleEffect(x: reduced ? 1 : 1 + stretch, y: reduced ? 1 : 1 - stretch)
                    } keyframes: { _ in
                        CubicKeyframe(0.014, duration: 0.085)
                        SpringKeyframe(0, duration: 0.47, spring: .bouncy)
                    }
                    .position(scene.expanded ? center : source)
                    .opacity(scene.glassVisible ? 1 : 0)
            }
            layout(wide: size.width >= 805)
                .frame(width: size.width, height: size.height)
                .onContinuousHover { phase in
                    guard onboarding, !reduced, active else { return }
                    if case .active(let point) = phase { scene.pointer = point }
                }
                .position(center)
                .opacity(scene.contentVisible ? 1 : 0)
                .allowsHitTesting(!scene.animating)
                .accessibilityHidden(scene.animating)
        }
        .buttonStyle(SetupButtonStyle())
        .textFieldStyle(SetupFieldStyle())
        .toggleStyle(SetupSwitch())
        .tint(Color.setupAccent)
        .environment(\.mareVisible, scene.visible)
        .onChange(of: step) { old, new in
            if onboarding && old == .shortcutAndDemo && new == .completed { finishing = true }
            if old == .shortcutAndDemo { scene.showingDemo = false }
            if old == .providers { scene.providers = ProviderSelection() }
            headingFocused = true
        }
        .onChange(of: onboarding && active && step == .permissions, initial: true) { _, shown in
            if onboarding { model.permissionsPageChanged(shown: shown) }
        }
        .onChange(of: model.spokenTest.isOn ? model.spokenTest.phase : nil) { _, phase in
            guard onboarding, let phase, let words = spokenTestText.announcement(phase) else { return }
            AccessibilityNotification.Announcement(words).post()
        }
        .task(id: finishing && active && !model.busy && model.notice == nil) {
            guard finishing, active, !model.busy, model.notice == nil,
                  !NSWorkspace.shared.isVoiceOverEnabled else { return }
            do { try await Task.sleep(for: .milliseconds(2150)) } catch { return }
            close()
        }
    }

    private func layout(wide: Bool) -> some View {
        VStack(spacing: 0) {
            if onboarding { header } else { settingsTabs }
            ScrollViewReader { scroll in
                ScrollView {
                    page(wide: wide)
                        .padding(.horizontal, onboarding && wide ? 48 : 24)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .task(id: scene.showsWake) {
                    guard scene.showsWake, tab == .voice else { return }
                    // The page is laid out first, or there is nowhere to go yet.
                    do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                    scroll.scrollTo(Self.wakeSection, anchor: .top)
                    scene.showsWake = false
                }
            }
            .id(pageIndex)
            .transition(reduced ? .opacity : .modifier(active: MareTurn(angle: 14), identity: MareTurn(angle: 0)))
            .disabled(model.busy && !model.parakeet.preparing)
            footer
        }
        .animation(active ? spring : nil, value: pageIndex)
        .onChange(of: pageIndex) { _, _ in headingFocused = true }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button(action: close) {
                DobraIcon(systemName: "xmark").font(.system(size: 12, weight: .medium))
                    .frame(width: 28, height: 28).background(.primary.opacity(0.07), in: Circle())
            }
            .buttonStyle(.plain).accessibilityLabel(appText("Fechar", "Close", chinese: "关闭")).keyboardShortcut("w", modifiers: .command)
            HStack(spacing: 7) {
                DobraRibbon().accessibilityHidden(true)
                Text("Versailles").font(.system(size: 17, weight: .semibold)).tracking(-0.6)
            }
            Spacer()
            HStack(spacing: 6) {
                ForEach(0..<7) { index in
                    Capsule().fill(index <= pageIndex ? Color.setupAccent : .primary.opacity(0.14))
                        .frame(width: index == pageIndex ? 29 : 7, height: 7)
                }
            }
            .accessibilityElement()
            .accessibilityLabel(step == .completed ? appText("Tudo pronto", "All set", chinese: "设置完成") : appText("Etapa \(pageIndex + 1) de 7", "Step \(pageIndex + 1) of 7", chinese: "第 \(pageIndex + 1) 步，共 7 步"))
        }
        .frame(height: 34)
        .padding(.horizontal, 34).padding(.vertical, 20)
        .contentShape(Rectangle())
        .background(WindowDragArea())
    }

    private var confirmationLocale: OnboardingLocale {
        .system()
    }

    private var settingsTabs: some View {
        SetupTabs(options: [(.providers, appText("Provedores", "Providers", chinese: "服务商")), (.voice, appText("Voz", "Voice", chinese: "语音")),
                            (.shortcut, appText("Atalho", "Shortcut", chinese: "快捷键")), (.actions, appText("Ações", "Actions", chinese: "操作")),
                            (.confirmations, ConfirmationPreferencesStrings.tabTitle(locale: confirmationLocale)),
                            (.appearance, appText("Aparência", "Appearance", chinese: "外观")), (.permissions, appText("Permissões", "Permissions", chinese: "权限")),
                            (.privacy, FailureCopy().text("Privacidade", "Privacy", chinese: "隐私")),
                            (.general, appText("Geral", "General", chinese: "通用"))],
                  selection: Binding { scene.tab } set: { scene.tab = $0 }).padding(20)
            .disabled(model.busy).onChange(of: tab) { model.notice = nil }
    }

    private var storyWidth: CGFloat {
        switch step {
        case .permissions: 238
        case .providers: 254
        case .voice: 268
        default: 316
        }
    }

    @ViewBuilder private func page(wide: Bool) -> some View {
        if !model.ready {
            Button(appText("Tentar de novo", "Try Again", chinese: "重试")) { Task { await model.load() } }
        } else if onboarding, let descriptor = model.descriptor {
            let columns = wide ? AnyLayout(HStackLayout(alignment: .center, spacing: 28))
                               : AnyLayout(VStackLayout(alignment: .leading, spacing: 20))
            if demo, !wide, model.spokenTest.isOn, !SpokenTestStage.showsCalculator(model.spokenTest, done: model.state.demoCompleted) {
                // One column: what the app heard stays in sight, and the switches come after it.
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 20) {
                        story(descriptor)
                        ShortcutKeyRow(keys: model.state.globalShortcut.components(separatedBy: "+"), minHeight: 110,
                                       pressed: model.shortcutPressed, optionDown: scene.optionDown, reduced: reduced)
                    }
                    SpokenTestCard(test: model.spokenTest, text: spokenTestText)
                    demoSwitches
                }
            } else {
                columns {
                    story(descriptor, switches: demo).frame(width: wide ? storyWidth : nil, alignment: .leading)
                    controls
                }
                .frame(minHeight: wide ? 368 : nil)
            }
        } else {
            controls
        }
    }

    private func story(_ descriptor: OnboardingStepDescriptor, switches: Bool = false) -> some View {
        let large = step == .welcome
        let title = demo ? appText("Teste final", "Final test", chinese: "最后一步测试") : shortcut ? appText("Atalho", "Shortcut", chinese: "快捷键") : step == .voice ? appText("Sua voz.", "Your voice.", chinese: "你的声音。") : descriptor.title
        return VStack(alignment: .leading, spacing: 17) {
            Text(title + (large || step == .completed ? "." : ""))
                .font(.system(size: large ? 50 : storyWidth < 260 ? 37 : 44, weight: .bold))
                .tracking(large ? -2 : -1.5).accessibilityAddTraits(.isHeader).accessibilityFocused($headingFocused)
            if large {
                storyBody(appText("Fale ou digite um pedido. O Versailles vê sua tela e age por você.", "Say or type a request. Versailles sees your screen and acts for you.", chinese: "说出或输入请求，Versailles 会查看屏幕并为你操作。"))
                Text(appText("O que você pede com clareza, ele faz. Antes de apagar algo para sempre, ele pergunta. Senha, cartão e CPF ele nunca preenche.",
                             "It does what you clearly ask. It asks before deleting anything permanently, and never fills in passwords, cards or tax IDs.")).font(.callout).foregroundStyle(Color.setupSecondary)
            } else if demo {
                if model.spokenTest.isOn {
                    SpokenTestPrompt(test: model.spokenTest, text: spokenTestText, canTest: canTestDemo, testWithoutSpeaking: testDemo)
                } else {
                    storyBody(appText("Abra a Calculadora pelo Versailles. O teste é local e dispensa microfone e rede.", "Open Calculator with Versailles. The test runs on your Mac and needs no microphone or network.", chinese: "使用 Versailles 打开计算器。测试在本机运行，无需麦克风或网络。"))
                    Button(appText("Testar", "Test", chinese: "测试") + " “\(OnboardingStrings.demoCommand(locale: model.state.locale))”", action: testDemo)
                        .disabled(!canTestDemo)
                }
                if switches { demoSwitches }
            } else if shortcut {
                storyBody(model.state.locale == .zhHans
                    ? "按住快捷键说话，松开即可发送。轻按一下输入文字，按 Esc 取消。要更改快捷键，请点按录制区并按下新的组合键。"
                    : model.state.locale == .ptBR
                    ? "Segure o atalho e fale: soltar envia o pedido. Um toque rápido abre o campo para digitar, e Esc cancela. Para trocá-lo, clique no gravador e pressione a nova combinação."
                    : "Hold the shortcut and speak: releasing sends the request. A quick tap opens the field to type, and Esc cancels. To change it, click the recorder and press the new combination.")
                SharedShortcutNote(current: model.state.globalShortcut)
            } else {
                storyBody(descriptor.body)
            }
            if step == .permissions {
                PermissionDial(model: model)
                Button(appText("Verificar novamente", "Check Again", chinese: "重新检查")) { Task { await model.refreshPermissions() } }
            }
            if step == .voice, let recommendation = model.recommendation {
                Text(recommendation.hardwareSummary).font(.callout).foregroundStyle(Color.setupSecondary)
            }
            if step == .providers {
                Text(appText("Provedores de decisão e geração podem receber seu comando, textos e imagens da tela.", "Decision and text providers may receive your command, text, and screen images.", chinese: "决策和文本服务商可能会收到你的指令、文字和屏幕截图。"))
                    .font(.callout).foregroundStyle(Color.setupSecondary)
            }
        }.fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var demoSwitches: some View {
        BrowserHistorySetupRow()
        FailureLogSetupRow()
    }

    private var spokenTestText: SpokenTestText { SpokenTestText(shortcut: model.state.globalShortcut) }
    private var canTestDemo: Bool { model.shortcutRegistered && model.shortcutDraft == model.state.globalShortcut }
    private func testDemo() { model.perform { try await model.testDemo() } }

    private func storyBody(_ text: String) -> some View {
        Text(text).font(.system(size: step == .welcome ? 17 : 16))
            .lineSpacing(4).tracking(-0.2).foregroundStyle(Color.setupSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !onboarding && tab == .actions {
                ActionStyleSettingsView()
            } else if !onboarding && tab == .confirmations {
                ConfirmationSettingsView(locale: confirmationLocale)
            } else if !onboarding && tab == .privacy {
                FailureSettingsView(model: .shared)
            } else if !onboarding && tab == .general {
                if let updates = model.updates { GeneralSettingsView(updates: updates) }
            } else if !onboarding && tab == .appearance {
                PillThemePicker()
            } else {
                switch step {
                case .welcome:
                    CalendarDemo(playing: active, scene: scene).frame(maxWidth: .infinity)
                case .permissions: PermissionRows(model: model, onboarding: onboarding)
                case .voice:
                    VoiceChoices(model: model, active: active && scene.key && onboarding, onboarding: onboarding)
                    if !onboarding {
                        SpeechLanguageRow(model: model)
                        PersonalWordsView(editor: PersonalWordsEditor(store: model.defaults), scene: scene,
                                          voice: model.state.skippedSteps.contains(.voice) ? nil : model.state.selectedSpeechEngine)
                            .padding(.top, 8)
                        WakeSettingsView(status: model.wake).padding(.top, 8).id(Self.wakeSection)
                        MiniCPMRealtimeSettingsView(model: model).padding(.top, 12)
                    }
                case .providers: ProviderList(model: model, selection: scene.providers, onboarding: onboarding)
                case .shortcutAndDemo:
                    if demo, model.spokenTest.isOn {
                        SpokenTestStage(test: model.spokenTest, text: spokenTestText, pressed: model.shortcutPressed,
                                        optionDown: scene.optionDown, done: model.state.demoCompleted, playing: active)
                    } else if demo {
                        CalculatorDemo(success: model.state.demoCompleted, playing: active)
                    } else {
                        ShortcutEditor(model: model, scene: scene)
                        if !onboarding {
                            Button(appText("Testar abertura da Calculadora", "Test Opening Calculator", chinese: "测试打开计算器"), action: testDemo)
                                .disabled(!canTestDemo)
                        }
                    }
                case .completed:
                    CompletionDemo(playing: active).frame(maxWidth: .infinity)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let notice = model.notice {
                Text(notice).font(.callout).lineLimit(4).help(notice)
                    .id(notice).onAppear { AccessibilityNotification.Announcement(notice).post() }
            }
            HStack(spacing: 14) {
                if onboarding && model.ready && step != .welcome && step != .completed {
                    Button {
                        if demo { scene.showingDemo = false; model.notice = nil }
                        else { model.perform { try await model.back() } }
                    } label: {
                        DobraIcon(systemName: "arrow.left").font(.system(size: 17)).frame(width: 18, height: 46)
                    }.accessibilityLabel(appText("Voltar", "Back", chinese: "返回")).help(appText("Voltar", "Back", chinese: "返回")).keyboardShortcut("[", modifiers: .command)
                } else if onboarding && step == .welcome {
                    HStack(spacing: 5) {
                        ForEach(0..<2) { _ in
                            Text("esc").padding(.horizontal, 6).padding(.vertical, 3)
                                .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5))
                        }
                        Text(appText(" para interromper", " to interrupt", chinese: " 可中断操作"))
                    }.font(.callout).foregroundStyle(Color.setupSecondary).help(appText("Você também pode interromper por voz ou mouse.", "You can also interrupt by voice or mouse.", chinese: "也可以通过语音或鼠标中断操作。"))
                }
                if model.busy && !model.parakeet.preparing { MareProgress() }
                Spacer()
                if onboarding && model.ready && step != .completed {
                    if let skip = model.descriptor?.skipActionLabel, step != .shortcutAndDemo || demo {
                        Button(skip) {
                            model.perform { demo ? try await model.skipDemo() : try await model.next(skip: true) }
                        }
                            .buttonStyle(SetupButtonStyle())
                    }
                    primary
                } else {
                    Button(appText("Fechar", "Close", chinese: "关闭"), action: close).buttonStyle(SetupButtonStyle(prominent: true))
                }
            }.controlSize(.large).disabled(model.busy)
        }
        .padding(.horizontal, 42).padding(.top, 8).padding(.bottom, 28)
    }

    @ViewBuilder private var primary: some View {
        let label = shortcut ? appText("Ir ao teste", "Go to Test", chinese: "前往测试") : model.descriptor?.primaryActionLabel ?? appText("Continuar", "Continue", chinese: "继续")
        Button {
            if shortcut { scene.showingDemo = true; model.notice = nil }
            else { model.perform { try await model.next() } }
        } label: {
            HStack(spacing: 13) {
                Text(label)
                DobraIcon(systemName: "arrow.right").accessibilityHidden(true)
            }.font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 24).frame(minWidth: 144, minHeight: 48)
                .background(LinearGradient(colors: [Color(dobra: 0x585756), Color(dobra: 0x292a2d),
                    Color(dobra: 0x101114)], startPoint: .topLeading, endPoint: .bottomTrailing).opacity(0.85), in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.3)))
                .background {
                    if #available(macOS 26, *), !opaque {
                        GlassEffectContainer {
                            Capsule().fill(Color(dobra: 0x142449))
                                .glassEffect(.regular.tint(Color(dobra: 0x142449)).interactive(), in: .capsule)
                                .glassEffectID("primary", in: shared)
                                .id(step)
                        }
                    } else {
                        Capsule().fill(Color(dobra: 0x142449))
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(MarePrimaryStyle())
        .keyboardShortcut(scene.providers.isEditing || shortcut ? nil : .defaultAction)
        .disabled(shortcut ? (!model.shortcutRegistered || model.shortcutDraft != model.state.globalShortcut) : !model.canContinue)
    }
}

private struct MareTurn: ViewModifier {
    var angle: Double
    func body(content: Content) -> some View {
        content.rotation3DEffect(.degrees(angle), axis: (0, 1, 0), perspective: 0.4)
            .scaleEffect(1 - angle * 0.004).opacity(max(0, 1 - angle / 14))
    }
}

private struct WindowDragArea: NSViewRepresentable {
    final class Area: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    }
    func makeNSView(context: Context) -> Area { Area() }
    func updateNSView(_ nsView: Area, context: Context) {}
}

extension Color {
    /// Small and secondary text over the glass: the system's would fade over a dark window.
    static let setupSecondary = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.8) : NSColor(white: 0, alpha: 0.7)
    })
    static let setupError = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 1, green: 0.82, blue: 0.8, alpha: 1) : NSColor(red: 0.57, green: 0, blue: 0.06, alpha: 1)
    })
    static let setupAccent = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.66, green: 0.93, blue: 1, alpha: 1)
            : NSColor(red: 0.08, green: 0.27, blue: 0.55, alpha: 1)
    })
}

extension View {
    func dobraSurface() -> some View {
        padding(12).background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(.primary.opacity(0.09)))
    }
}
