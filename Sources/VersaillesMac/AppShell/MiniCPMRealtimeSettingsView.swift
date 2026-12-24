import SwiftUI
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

/// Settings for MiniCPM-o 5.5 full-duplex voice. Shown on the Voice tab after setup.
struct MiniCPMRealtimeSettingsView: View {
    let model: ShellModel
    @State private var draft = MiniCPMRealtimeSettings.load()
    @State private var key = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(appText("MiniCPM-o 5.5 · conversa em tempo real",
                         "MiniCPM-o 5.5 · realtime conversation",
                         chinese: "MiniCPM-o 5.5 · 全双工实时对话"))
                .font(.headline)
            Text(appText("Quando ligado, o MiniCPM-o 5.5 ouve, vê a tela no modo omni e fala. As ações no Mac passam pelo motor local, com as mesmas confirmações.",
                         "When on, MiniCPM-o 5.5 listens, watches the screen in omni mode, and speaks. Mac actions still go through the local engine and the same confirmations.",
                         chinese: "开启后，MiniCPM-o 5.5 负责实时听说，并在全模态下观看屏幕。对 Mac 的操作仍由本地动作引擎执行，确认与安全规则不变。"))
                .font(.callout)
                .foregroundStyle(Color.setupSecondary)
                .fixedSize(horizontal: false, vertical: true)

            Toggle(appText("Usar MiniCPM-o 5.5 em primeiro plano",
                           "Use MiniCPM-o 5.5 in the foreground",
                           chinese: "在前台使用 MiniCPM-o 5.5 全双工"),
                   isOn: $draft.enabled)

            Picker(appText("Modo", "Mode", chinese: "模式"), selection: $draft.mode) {
                Text(appText("Omni · voz e tela", "Omni · voice and screen", chinese: "全模态 · 语音和画面")).tag(MiniCPMRealtimeMode.omni)
                Text(appText("Áudio · só voz", "Audio · voice only", chinese: "音频 · 仅语音")).tag(MiniCPMRealtimeMode.audio)
            }
            .pickerStyle(.segmented)

            TextField(appText("Endereço do WebSocket", "WebSocket endpoint", chinese: "WebSocket 地址"),
                      text: $draft.endpoint)
            Text(appText("Padrão oficial: wss://api.modelbest.cn/v1/realtime. Um servidor próprio pode usar outro endereço.",
                         "Official default: wss://api.modelbest.cn/v1/realtime. A self-hosted server may use another address.",
                         chinese: "官方默认地址：wss://api.modelbest.cn/v1/realtime。自部署服务可填写其他地址。"))
                .font(.caption)
                .foregroundStyle(Color.setupSecondary)

            Stepper(value: $draft.maxSliceNums, in: 1...4) {
                Text(appText("Fatias da imagem: \(draft.maxSliceNums)",
                             "Image slices: \(draft.maxSliceNums)",
                             chinese: "画面切片数：\(draft.maxSliceNums)"))
            }
            .disabled(draft.mode != .omni)

            Toggle(appText("O modelo gera a voz", "The model generates speech", chinese: "由模型直接生成语音"),
                   isOn: $draft.generateAudio)

            SecureField(model.minicpmHasKey
                        ? appText("Nova chave de API", "New API key", chinese: "新 API 密钥")
                        : appText("Chave de API", "API key", chinese: "API 密钥"),
                        text: $key)
                .privacySensitive()
            Text(appText("A chave fica nas Chaves do macOS. Deixe em branco para manter a atual.",
                         "The key is kept in the macOS keychain. Leave this blank to keep the current one.",
                         chinese: "密钥保存在 macOS 钥匙串中。留空可保留当前密钥。"))
                .font(.caption)
                .foregroundStyle(Color.setupSecondary)

            HStack {
                Button(appText("Salvar", "Save", chinese: "保存")) {
                    model.perform { await model.saveMiniCPM(draft, key: key); key = "" }
                }
                .buttonStyle(SetupButtonStyle(prominent: true))
                Button(appText("Testar conexão", "Test connection", chinese: "测试连接")) {
                    model.perform {
                        await model.saveMiniCPM(draft, key: key)
                        key = ""
                        await model.testMiniCPM()
                    }
                }
                .disabled(model.minicpmTesting || model.busy)
                if model.minicpmHasKey {
                    Button(appText("Apagar chave", "Clear key", chinese: "清除密钥")) {
                        model.perform { await model.clearMiniCPMKey() }
                    }
                }
            }
            if !model.minicpmDiagnostic.isEmpty {
                Text(verbatim: model.minicpmDiagnostic)
                    .font(.caption)
                    .textSelection(.enabled)
            }
        }
        .onAppear {
            draft = model.minicpmSettings
        }
        .onChange(of: model.minicpmSettings) { _, value in
            draft = value
        }
    }
}
