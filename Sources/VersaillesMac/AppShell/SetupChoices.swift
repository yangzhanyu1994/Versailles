import SwiftUI
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

struct PermissionRows: View {
    let model: ShellModel
    let onboarding: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        VStack(spacing: 0) {
            ReopenAppRow(model: model)
            ForEach(model.rows, id: \.permission) { item in
                let granted = item.status == .granted
                HStack(spacing: 10) {
                    DobraIcon(systemName: granted ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 19)).foregroundStyle(granted ? Color.green : .secondary)
                        .contentTransition(reduced ? .opacity : .symbolEffect(.replace))
                        .accessibilityLabel(granted ? appText("Concedida", "Granted", chinese: "已授权") : appText("Pendente", "Pending", chinese: "待授权"))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title).font(.system(size: 14, weight: .semibold))
                        Text((item.isRequired ? "" : appText("Opcional · ", "Optional · ", chinese: "可选 · ")) + item.reason).font(.system(size: 12)).foregroundStyle(Color.setupSecondary)
                        if !granted && item.title != item.panelName {
                            Text(item.panelName).font(.caption).foregroundStyle(Color.setupAccent)
                        }
                        PermissionHelpText(item: item, asked: model.askedPermissions.contains(item.permission), onboarding: onboarding)
                        if item.permission == .screenRecording { SystemAudioOfferRow(model: model) }
                    }.fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if granted {
                        Text(appText("Concedida", "Granted", chinese: "已授权")).foregroundStyle(Color.setupSecondary)
                            .transition(reduced ? .opacity : .scale.combined(with: .opacity))
                    } else {
                        HStack {
                            Button(item.openSettingsLabel) {
                                Task { await model.openSettings(for: item.permission) }
                            }.buttonStyle(.plain).foregroundStyle(Color.setupAccent).accessibilityLabel(item.openSettingsLabel + " · " + item.title)
                            if item.status == .notDetermined || item.status == .unknown {
                                Button(appText("Solicitar", "Request", chinese: "请求授权")) { model.perform { await model.request(item.permission) } }
                                    .accessibilityLabel(appText("Solicitar ", "Request ", chinese: "请求授权使用") + item.title)
                            }
                        }.fixedSize()
                    }
                }
                .frame(minHeight: 57)
                .padding(.vertical, 6)
                .animation(reduced ? .easeOut(duration: 0.16) : .spring(response: 0.36, dampingFraction: 0.73),
                           value: granted)
                .onChange(of: granted) { _, enabled in
                    guard enabled else { return }
                    let question = PermissionHelp.question(for: item, onboarding: onboarding).map { ". " + $0 } ?? ""
                    AccessibilityNotification.Announcement(item.title + appText(" concedida", " granted", chinese: "权限已开启") + question).post()
                }
                Divider()
            }
        }
        if !onboarding { Button(appText("Verificar novamente", "Check Again", chinese: "重新检查")) { Task { await model.refreshPermissions() } } }
    }
}

struct VoiceChoices: View {
    let model: ShellModel
    let active: Bool
    let onboarding: Bool

    var body: some View {
        if let recommendation = model.recommendation {
            if onboarding {
                MicrophonePreview(active: active && !model.busy, granted: model.state.permissionStatuses[.microphone] == .granted)
            }
            if !onboarding { Text(recommendation.hardwareSummary).font(.callout).foregroundStyle(Color.setupSecondary) }
            ForEach(recommendation.options, id: \.option) { option in
                let selected = model.state.selectedSpeechEngine == option.option && !model.state.skippedSteps.contains(.voice)
                if option.option == .parakeetLocal {
                    let control = model.parakeet
                    let appleVoice = recommendation.options.contains { $0.option == .appleSpeech && $0.isAvailableNow }
                    ParakeetCard(title: option.title, badge: option.badge, appleVoice: appleVoice, locale: model.state.locale,
                                 status: control.status, attribution: control.service.attribution, size: control.service.size,
                                 preparing: control.preparing, settings: !onboarding, selected: selected,
                                 download: control.download, cancel: control.preparing ? control.cancelPreparation : control.cancel,
                                 use: { model.perform { try await model.choose(.parakeetLocal) } }, remove: control.remove)
                        .disabled(!option.isAvailableNow || control.pendingRemoval)
                        .task { await control.observe() }
                    if !option.isAvailableNow { Text(appText("Requer um Mac com Apple Silicon e Neural Engine.", "Requires a Mac with Apple silicon and the Neural Engine.", chinese: "需要配备神经网络引擎的 Apple 芯片 Mac。")).font(.caption) }
                    if VoiceAlwaysReadyRow.isVisible(
                        onboarding: onboarding,
                        selectedEngine: model.state.selectedSpeechEngine,
                        skippedSteps: model.state.skippedSteps
                    ) {
                        VoiceAlwaysReadyRow(
                            keepLoaded: control.keepVoiceModelLoaded,
                            disabled: !option.isAvailableNow || model.busy || control.pendingRemoval,
                            onChange: { control.setKeepVoiceModelLoaded($0) }
                        )
                    }
                } else {
                    Button {
                        model.perform { try await model.choose(option.option) }
                    } label: {
                        HStack(spacing: 12) {
                            DobraIcon(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selected ? Color.setupAccent : .secondary)
                                .font(.system(size: 18))
                            VStack(alignment: .leading, spacing: 3) {
                                Text(option.title).bold()
                                Text(option.summary).foregroundStyle(Color.setupSecondary)
                                if let note = option.note { Text(note).font(.caption) }
                            }.fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            if let badge = option.badge { Text(badge).font(.caption.bold()).foregroundStyle(Color.setupAccent) }
                        }.padding(.vertical, 4).contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(!option.isAvailableNow || model.busy)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            if model.state.selectedSpeechEngine == .cloudBYOK {
                Text(appText("Seu áudio será enviado ao provedor. Adicione e ative OpenAI Speech-to-Text em Provedores.", "Your audio will be sent to the provider. Add and turn on OpenAI Speech-to-Text in Providers.", chinese: "你的语音将发送给云端服务商。请在“服务商”中添加并启用豆包流式语音识别或 OpenAI 语音识别。"))
            }
        }
        Toggle(appText("Modo silencioso · desativar respostas faladas", "Silent mode · turn off spoken replies", chinese: "静音模式 · 关闭语音回复"),
               isOn: Binding(get: { model.silent }, set: model.mute))
            .accessibilityLabel(appText("Modo silencioso", "Silent mode", chinese: "静音模式")).disabled(model.busy)
        if !onboarding {
            LowerSoundRow(isOn: model.lowersSound, separatesVoice: model.separatesVoice, disabled: model.busy,
                          onChange: model.setLowersSound)
                // The tap may have been refused since the permissions were last read.
                .onAppear { model.checkSeparation() }
            ReduceNoiseRow(isOn: model.reduceNoise, disabled: model.busy, onChange: model.setReduceNoise)
        }
    }
}

private struct MicrophonePreview: View {
    let active: Bool
    let granted: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var listening = false
    @State private var samples = [Double](repeating: 0, count: 48)
    @State private var failed = false
    // Read once: the level redraws this view many times a second.
    private static let levelLabel = appText("Nível do microfone", "Microphone level", chinese: "麦克风音量")
    private static let stopLabel = appText("Parar teste", "Stop Test", chinese: "停止测试")
    private static let testLabel = appText("Testar microfone", "Test Microphone", chinese: "测试麦克风")
    private static let deniedLabel = appText("Microfone sem permissão", "Microphone not allowed", chinese: "未获准使用麦克风")
    private static let failedLabel = appText("Não foi possível testar o microfone.", "Couldn't test the microphone.", chinese: "无法测试麦克风。")

    var body: some View {
        HStack {
            MareWave(level: samples.suffix(6).max() ?? 0, live: listening && active && !reduced)
                .frame(height: 68)
            .accessibilityElement().accessibilityLabel(Self.levelLabel)
            .accessibilityValue("\(Int((samples.last ?? 0) * 100))%")
            Spacer()
            if granted {
                Button(listening ? Self.stopLabel : Self.testLabel) { listening.toggle() }
                    .disabled(!active)
            } else {
                Text(Self.deniedLabel).font(.callout).foregroundStyle(Color.setupSecondary)
            }
        }
        .onChange(of: active && granted) { _, allowed in if !allowed { listening = false } }
        .task(id: active && granted && listening) {
            guard active && granted && listening else {
                samples = Array(repeating: 0, count: samples.count)
                return
            }
            failed = false
            let input = EngineAudioInput()
            do {
                let levels = input.level
                let chunks = try await input.start(.init(voiceProcessing: false))
                let meter = Task {
                    for await level in levels {
                        guard !Task.isCancelled else { break }
                        samples.removeFirst()
                        samples.append(min(1, sqrt(VoiceMeter.normalized(level) * 6)))
                    }
                }
                defer { meter.cancel() }
                // Follow the capture lifetime without retaining or sending audio.
                for try await _ in chunks { try Task.checkCancellation() }
                if !Task.isCancelled { listening = false }
            } catch {
                if !Task.isCancelled { failed = true; listening = false }
            }
            await input.stop()
        }
        if failed { Text(Self.failedLabel).foregroundStyle(Color.setupSecondary) }
    }
}

struct PermissionDial: View {
    let model: ShellModel
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let count = model.rows.filter { $0.status == .granted }.count
        ZStack {
            ForEach(Array(model.rows.enumerated()), id: \.element.permission) { index, item in
                let granted = item.status == .granted
                ZStack {
                    Circle().trim(from: 0, to: 0.16).stroke(.primary.opacity(0.09), style: StrokeStyle(lineWidth: 8, lineCap: .round))
                    Circle().trim(from: 0, to: granted ? 0.16 : 0).stroke(Color.setupAccent,
                        style: StrokeStyle(lineWidth: 8, lineCap: .round)).opacity(granted ? 1 : 0)
                }
                .rotationEffect(.degrees(Double(index) * 72 - 90))
                .animation(reduced ? nil : .spring(response: 0.45, dampingFraction: 0.78), value: granted)
            }
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(String(count)).font(.system(size: 31, weight: .semibold))
                Text("/ 5").font(.headline).foregroundStyle(Color.setupSecondary)
            }
        }
        .frame(width: 110, height: 110).padding(6)
        .accessibilityElement().accessibilityLabel(appText("\(count) de 5 permissões concedidas", "\(count) of 5 permissions granted", chinese: "已获得 \(count) 项权限，共 5 项"))
    }
}

private struct MareWave: View {
    let level: Double
    let live: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !live)) { time in
            let t = live ? time.date.timeIntervalSinceReferenceDate : 0
            Canvas { context, size in
                let ink = GraphicsContext.Shading.linearGradient(Gradient(colors: [.reflection.opacity(0.35),
                    .setupAccent, Color(dobra: 0xebc993), Color(dobra: 0x747882), .action]),
                    startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0))
                for j in 0..<38 {
                    let k = Double(j) / 38
                    let line = Path { p in
                        for x in 0...124 {
                            let u = Double(x) / 124
                            let envelope = pow(max(0, sin(u * .pi)), 1.6)
                            let waves = 0.74 * sin(16 * u - 3 * t + k * 2.6) + 0.5 * cos(25 * u + 5 * t + k * 2)
                            let height = (0.11 + 0.22 * level) * waves + (k - 0.5) * 0.33
                            let point = CGPoint(x: size.width * u, y: size.height * (0.5 + envelope * height))
                            if x == 0 { p.move(to: point) } else { p.addLine(to: point) }
                        }
                    }
                    context.stroke(line, with: ink, lineWidth: 0.78)
                }
            }
        }
    }
}
