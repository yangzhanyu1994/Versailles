import SwiftUI
import VersaillesRuntime

/// Settings tab for choosing how Versailles types text and whether it acts in the foreground
/// or prefers the background. Changes persist immediately in `UserDefaults` and take effect on
/// the next action step without restarting.
struct ActionStyleSettingsView: View {
    @AppStorage private var storedTypingMode: String
    @AppStorage private var storedVisibility: String
    @Environment(\.colorSchemeContrast) private var contrast

    init(store: UserDefaults? = nil) {
        _storedTypingMode = AppStorage(
            wrappedValue: TypingSettings.defaultMode.rawValue,
            TypingSettings.typingModeKey,
            store: store
        )
        _storedVisibility = AppStorage(
            wrappedValue: ActionVisibilitySettings.defaultVisibility.rawValue,
            ActionVisibilitySettings.actionVisibilityKey,
            store: store
        )
    }

    var selectedTypingMode: TypingMode {
        TypingMode(rawValue: storedTypingMode) ?? TypingSettings.defaultMode
    }

    var selectedVisibility: ActionVisibility {
        ActionVisibility(rawValue: storedVisibility) ?? ActionVisibilitySettings.defaultVisibility
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            section(
                title: appText("Como escrever", "How to Type", chinese: "输入方式"),
                footnote: appText("Textos acima de 800 caracteres e apps que bloqueiam a inserção entram de uma vez pelo teclado.", "Text longer than 800 characters, and apps that block insertion, get the text all at once from the keyboard.", chinese: "超过 800 个字符的文本，以及禁止插入的应用，会通过键盘一次性输入。")
            ) {
                ForEach(TypingMode.allCases, id: \.self) { mode in
                    optionRow(
                        title: mode.settingsTitlePtBR,
                        summary: mode.settingsSummaryPtBR,
                        symbolName: mode.settingsSymbolName,
                        isDefault: mode == TypingSettings.defaultMode,
                        selected: selectedTypingMode == mode
                    ) {
                        storedTypingMode = mode.rawValue
                    }
                }
            }

            section(
                title: appText("Onde agir", "Where to Act", chinese: "操作位置"),
                footnote: appText("Se a ação precisar de teclado ou mouse, o app vem para a frente. Mexer no mouse ou teclado pausa o Versailles.", "If an action needs the keyboard or mouse, the app comes to the front. Using the mouse or keyboard pauses Versailles.", chinese: "如果操作需要键盘或鼠标，应用会切换到前台。使用鼠标或键盘会暂停 Versailles。")
            ) {
                ForEach(ActionVisibility.allCases, id: \.self) { visibility in
                    optionRow(
                        title: visibility.settingsTitlePtBR,
                        summary: visibility.settingsSummaryPtBR,
                        symbolName: visibility.settingsSymbolName,
                        isDefault: visibility == ActionVisibilitySettings.defaultVisibility,
                        selected: selectedVisibility == visibility
                    ) {
                        storedVisibility = visibility.rawValue
                    }
                }
            }
        }
    }

    private func section<Content: View>(
        title: String,
        footnote: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
            VStack(spacing: 8) {
                content()
            }
            Text(footnote)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func optionRow(
        title: String,
        summary: String,
        symbolName: String,
        isDefault: Bool,
        selected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Color.setupAccent : .secondary)
                    .font(.system(size: 17))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(title)
                            .font(.system(size: 13.5, weight: .semibold))
                        if isDefault {
                            Text(appText("Padrão", "Default", chinese: "默认"))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Color.setupAccent)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Color.setupAccent.opacity(0.14), in: Capsule())
                        }
                    }
                    Text(summary)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 10)

                Image(systemName: symbolName)
                    .symbolRenderingMode(.hierarchical)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(LinearGradient(colors: [.white, .action], startPoint: .top, endPoint: .bottom))
                    .frame(width: 28, height: 28)
                    .background(Color(dobra: 0x060b1c), in: Circle())
                    .overlay(Circle().strokeBorder(prism, lineWidth: 0.8))
                    .opacity(selected ? 1 : 0.72)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(.primary.opacity(selected ? 0.075 : 0.04), in: RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12).strokeBorder(
                    selected ? Color.setupAccent : .primary.opacity(contrast == .increased ? 0.5 : 0.09),
                    lineWidth: selected ? 2 : 1
                )
            )
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title)\(isDefault ? appText(" (padrão)", " (default)", chinese: "（默认）") : ""). \(summary)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension TypingMode {
    var settingsTitlePtBR: String {
        switch self {
        case .fastTyping: appText("Digitar rápido", "Type Quickly", chinese: "快速输入")
        case .paste: appText("Só colar", "Paste Only", chinese: "仅粘贴")
        }
    }

    var settingsSummaryPtBR: String {
        switch self {
        case .fastTyping: appText("Escreve na tela em ritmo rápido para você acompanhar o texto aparecendo.", "Types on screen at a fast pace so you can watch the text appear.", chinese: "以较快速度在屏幕上输入，方便你看着文字出现。")
        case .paste: appText("Insere o texto de uma vez sem digitar nem alterar sua área de transferência.", "Inserts the text all at once, without typing or changing your clipboard.", chinese: "一次性插入文本，不逐字输入，也不改动剪贴板。")
        }
    }

    var settingsSymbolName: String {
        switch self {
        case .fastTyping: "keyboard"
        case .paste: "doc.on.clipboard"
        }
    }
}

extension ActionVisibility {
    var settingsTitlePtBR: String {
        switch self {
        case .foreground: appText("Agir na frente da tela", "Act in the Foreground", chinese: "在前台操作")
        case .background: appText("Preferir segundo plano", "Prefer the Background", chinese: "优先在后台操作")
        }
    }

    var settingsSummaryPtBR: String {
        switch self {
        case .foreground: appText("Traz o app para a frente e mostra o cursor azul antes de clicar.", "Brings the app to the front and shows the blue pointer before clicking.", chinese: "先把应用切换到前台，并在点击前显示蓝色指针。")
        case .background: appText("Age sem tirar o foco da sua janela nem mostrar o cursor sempre que possível.", "Acts without taking focus from your window or showing the pointer whenever possible.", chinese: "尽可能在不抢走当前窗口焦点、也不显示指针的情况下操作。")
        }
    }

    var settingsSymbolName: String {
        switch self {
        case .foreground: "macwindow"
        case .background: "rectangle.stack"
        }
    }
}
