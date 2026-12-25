import SwiftUI
import VersaillesRuntime

struct ParakeetCard: View {
    enum Status: Equatable, Sendable {
        case unavailable
        case missing
        case downloading(Double?)
        case ready
        case failed(String)
    }
    let title: String
    /// "Recommended for your Mac", as on the other choices.
    var badge: String?
    /// This macOS has the Apple voice: the choice is the two together, and the card says what that brings.
    let appleVoice: Bool
    let locale: OnboardingLocale
    let status: Status
    let attribution: String
    let size: Int64
    let preparing: Bool
    let settings: Bool
    let selected: Bool
    let download: () -> Void
    let cancel: () -> Void
    let use: () -> Void
    let remove: () -> Void
    @State private var confirming = false

    var body: some View {
        HStack(spacing: 12) {
            DobraIcon(systemName: selected ? "checkmark.circle.fill" : "waveform")
                .font(.system(size: 17)).foregroundStyle(Color.setupAccent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline).accessibilityLabel([title, badge].compactMap { $0 }.joined(separator: ", "))
                if appleVoice, !preparing {
                    Text(OnboardingStrings.bothVoicesBenefit(locale: locale)).font(.callout).foregroundStyle(Color.setupSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if preparing {
                    Text(appText("Preparando o modelo…", "Preparing the model…", chinese: "正在准备模型…")).font(.callout)
                        .onAppear { AccessibilityNotification.Announcement(appText("Preparando o modelo…", "Preparing the model…", chinese: "正在准备模型…")).post() }
                    firstLoad
                } else {
                    detail
                }
                if !attribution.isEmpty {
                    Text(credit).font(.caption).foregroundStyle(Color.setupSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            if preparing {
                MareProgress()
                Button(appText("Cancelar", "Cancel", chinese: "取消"), action: cancel).accessibilityLabel(appText("Cancelar preparação do Parakeet", "Cancel Parakeet preparation", chinese: "取消准备 Parakeet"))
            } else {
                // Clear of the badge, which is over it.
                controls.fixedSize().padding(.top, badge == nil ? 0 : 17)
            }
        }
        // Over the line of the title, above the button: it takes no height, and the page of the setup has none to give.
        .overlay(alignment: .topTrailing) {
            if let badge { Text(badge).font(.caption.bold()).foregroundStyle(Color.setupAccent).accessibilityHidden(true) }
        }
        .dobraSurface().accessibilityElement(children: .contain)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// Portuguese and English are the ones the app speaks; the model also writes the others down.
    static var languages: String {
        let others = ParakeetSpeechToTextProvider.locales.count - 2
        return appText("Transcrição no Mac · português, inglês e mais \(others) idiomas",
                       "Transcription on your Mac · English, Portuguese, and \(others) more languages",
                       chinese: "在这台 Mac 上转写 · 中文、英语、葡萄牙语等共 \(others + 2) 种语言")
    }

    private var firstLoad: some View {
        Text(appText("A primeira carga leva cerca de 20 s. Usa até ~1,3 GB de memória enquanto ativo; libera sozinho depois de cerca de 1 minuto sem falar.", "The first load takes about 20 seconds. Uses up to ~1.3 GB of memory while active, and frees it after about 1 minute without speech.", chinese: "首次加载大约需要 20 秒。启用期间最多占用约 1.3 GB 内存，大约 1 分钟不说话后会自行释放。"))
            .font(.caption).foregroundStyle(Color.setupSecondary).fixedSize(horizontal: false, vertical: true)
    }

    /// With two voices to explain, the wait shares the line: the page of the setup has no room for one more.
    private var ready: String {
        appleVoice ? appText("Pronto para usar · a primeira carga leva ~20 s", "Ready to use · the first load takes ~20 s", chinese: "可以使用 · 首次加载大约需要 20 秒")
                   : appText("Pronto para usar", "Ready to use", chinese: "可以使用")
    }

    private var memory: some View {
        Text(OnboardingStrings.bothVoicesMemory(locale: locale))
            .font(.caption).foregroundStyle(Color.setupSecondary).fixedSize(horizontal: false, vertical: true)
    }

    private var credit: AttributedString {
        var text = AttributedString(attribution)
        if let range = text.range(of: "CC BY 4.0") {
            text[range].link = ParakeetModelAttribution.licenseURL
            text[range].underlineStyle = .single
        }
        return text
    }

    @ViewBuilder private var detail: some View {
        switch status {
        case .unavailable:
            Text(appText("Verificando o modelo…", "Checking the model…", chinese: "正在检查模型…")).font(.callout)
        case .missing:
            if appleVoice {
                Text(OnboardingStrings.bothVoicesCost(locale: locale)).font(.caption).foregroundStyle(Color.setupSecondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(Self.languages).font(.callout).foregroundStyle(Color.setupSecondary)
            }
        case .downloading(let fraction):
            if let fraction, fraction.isFinite {
                let value = min(1, max(0, fraction))
                Text(appText("Baixando · \(Int(value * 100))%", "Downloading · \(Int(value * 100))%", chinese: "正在下载 · \(Int(value * 100))%")).font(.callout).monospacedDigit()
                SetupBar(value: value)
            } else {
                Text(appText("Preparando o download…", "Preparing the download…", chinese: "正在准备下载…")).font(.callout)
            }
        case .ready:
            Text(selected ? appText("Em uso neste Mac", "In use on this Mac", chinese: "正在这台 Mac 上使用") : ready).font(.callout).foregroundStyle(Color.setupSecondary)
            if !selected {
                if appleVoice { memory } else { firstLoad }
            }
            if settings && selected { Text(appText("Selecione outra voz antes de remover.", "Select another voice before removing it.", chinese: "请先选择其他语音，再移除。")).font(.caption) }
        case .failed(let reason):
            Text(verbatim: reason).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var controls: some View {
        switch status {
        case .unavailable, .missing, .failed:
            Button(appText("Baixar", "Download", chinese: "下载") + " (\(((size + 5_000_000) / 10_000_000) * 10) MB)", action: download)
                .disabled(status == .unavailable)
                .help(appText("Baixar ou retomar o download do Parakeet Ultra", "Download Parakeet Ultra or resume the download", chinese: "下载或继续下载 Parakeet Ultra"))
        case .downloading:
            Button(appText("Cancelar", "Cancel", chinese: "取消"), action: cancel).accessibilityLabel(appText("Cancelar download do Parakeet", "Cancel Parakeet download", chinese: "取消下载 Parakeet"))
        case .ready:
            if !selected {
                Button(appText("Usar", "Use", chinese: "使用"), action: use).accessibilityLabel(appText("Usar \(title)", "Use \(title)", chinese: "使用 \(title)"))
            }
            if settings {
                Button(appText("Remover", "Remove", chinese: "移除")) { confirming = true }
                    .disabled(selected)
                    .popover(isPresented: $confirming) {
                        VStack(alignment: .leading, spacing: 14) {
                            Text(appText("Remover o modelo Parakeet deste Mac?", "Remove the Parakeet model from this Mac?", chinese: "要从这台 Mac 移除 Parakeet 模型吗？")).font(.headline)
                            HStack {
                                Button(appText("Cancelar", "Cancel", chinese: "取消")) { confirming = false }
                                Button(appText("Remover modelo", "Remove Model", chinese: "移除模型")) { confirming = false; remove() }
                            }
                        }.buttonStyle(SetupButtonStyle()).padding()
                    }
            }
        }
    }
}
