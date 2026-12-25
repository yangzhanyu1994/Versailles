import SwiftUI
import VersaillesCore
import VersaillesRuntime

/// Settings section for selecting the Dobra pill visual theme with immediate persistence.
struct PillThemePicker: View {
    @AppStorage(PillThemeSettings.themeKey) private var storedTheme = PillThemeSettings.defaultTheme.rawValue
    @Environment(\.colorSchemeContrast) private var contrast

    private var selection: PillTheme {
        PillThemeSettings.resolve(storedRawValue: storedTheme)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(appText("Tema da barra", "Pill Theme", chinese: "悬浮窗主题")).font(.headline)
                Text(appText("Escolha a aparência da pílula Dobra enquanto o Versailles está ativo. A mudança é imediata.", "Choose how the Dobra pill looks while Versailles is active. The change takes effect right away.", chinese: "选择 Versailles 工作时悬浮窗的外观。更改会立即生效。"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(spacing: 10) {
                ForEach(PillTheme.allCases, id: \.self) { theme in
                    let selected = selection == theme
                    Button {
                        storedTheme = theme.rawValue
                    } label: {
                        HStack(spacing: 14) {
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selected ? Color.setupAccent : .secondary)
                                .font(.system(size: 18))
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(theme.titlePtBR).font(.system(size: 14, weight: .semibold))
                                Text(theme.summaryPtBR).font(.callout).foregroundStyle(.secondary)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 12)
                            PillThemePreview(theme: theme)
                                .accessibilityHidden(true)
                        }
                        .padding(12)
                        .background(.primary.opacity(selected ? 0.075 : 0.04), in: RoundedRectangle(cornerRadius: 14))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14).strokeBorder(
                                selected ? Color.setupAccent : .primary.opacity(contrast == .increased ? 0.5 : 0.09),
                                lineWidth: selected ? 2 : 1
                            )
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 14))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(theme.titlePtBR). \(theme.summaryPtBR)")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }

            Text(appText("Com Reduzir Transparência ativado nos Ajustes do Sistema, Liquid Glass e Claro usam fundo sólido.", "With Reduce Transparency on in System Settings, Liquid Glass and Light use a solid background.", chinese: "若在系统设置中打开了“降低透明度”，Liquid Glass 和浅色主题会改用实色背景。"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct PillThemePreview: View {
    let theme: PillTheme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let palette = DobraPalette(
            theme: theme, colorScheme: colorScheme, opaque: opaque,
            increasedContrast: contrast == .increased
        )
        ZStack {
            // Miniature wallpaper swatch so transparency in Liquid Glass and Claro reads immediately.
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: colorScheme == .dark
                            ? [Color(dobra: 0x162954), Color(dobra: 0x2c4b85), Color(dobra: 0x452c6b)]
                            : [Color(dobra: 0x8ec5ff), Color(dobra: 0xc2d8ff), Color(dobra: 0xb7a8ff)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    )
                )
            Circle()
                .fill(Color(dobra: colorScheme == .dark ? 0x3b82f6 : 0x38bdf8).opacity(0.45))
                .frame(width: 48, height: 48)
                .blur(radius: 6)
                .offset(x: -36, y: -6)
            Circle()
                .fill(Color(dobra: colorScheme == .dark ? 0xa855f7 : 0x6366f1).opacity(0.38))
                .frame(width: 44, height: 44)
                .blur(radius: 6)
                .offset(x: 34, y: 10)
            HStack(spacing: 6) {
                DobraRibbon()
                    .scaleEffect(0.62)
                    .frame(width: 20, height: 20)
                Text(AgentState.listening.dobraTitle)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 4)
                Circle()
                    .fill(palette.secondaryButtonFill(hovered: false))
                    .overlay(
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(palette.secondaryButtonForeground)
                            .frame(width: 6, height: 6)
                    )
                    .frame(width: 20, height: 20)
            }
            .padding(.horizontal, 8)
            .frame(width: 126, height: 32)
            .clipShape(Capsule())
            .background(DobraSurface(shape: Capsule(), theme: theme))
            .overlay(Capsule().strokeBorder(palette.borderGradient, lineWidth: palette.borderWidth))
            .shadow(color: palette.primaryShadowColor, radius: 4, y: 2)
        }
        .frame(width: 146, height: 48)
    }
}
