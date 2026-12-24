import SwiftUI
import VersaillesCore
import VersaillesRuntime

@Observable @MainActor
final class PillSignals {
    var level = 0.0
    var pointing = false
    var settled = false
    var confirmationControlsInstalled = false
    /// How to answer the question on the screen, after a spoken yes that did not count.
    var confirmationHint: String?
    /// The question can be answered by voice, from its start. Only when both fit in one line each, and until a hint.
    var invitation: String?
    /// What is being said over the question, with the shortcut held. In the place of the hint.
    var answerWords: String?
    var topExtension: CGFloat = 0
}

enum PillControls {
    case none, stop, dismiss, retry
    case confirmation(String)

    var width: CGFloat {
        switch self {
        case .none: 0
        case .stop, .dismiss: 36
        case .retry: 170
        case .confirmation: 200
        }
    }
}

struct DobraSurface<S: Shape>: View {
    let shape: S
    let theme: PillTheme
    @Environment(\.accessibilityReduceTransparency) private var systemOpaque
    @Environment(\.pillReduceTransparencyOverride) private var opaqueOverride
    @Environment(\.colorScheme) private var colorScheme

    private var opaque: Bool { opaqueOverride ?? systemOpaque }

    var body: some View {
        ZStack {
            switch theme {
            case .dark:
                darkSurface
            case .light:
                lightSurface
            case .liquidGlass:
                liquidGlassSurface
            }
        }
    }

    @ViewBuilder private var darkSurface: some View {
        if opaque {
            shape.fill(Color(dobra: 0x060b1c))
            shape.fill(LinearGradient(
                colors: [Color(dobra: 0x142449), Color(dobra: 0x060b1c), Color(dobra: 0x141335)],
                startPoint: .top, endPoint: .bottom
            ))
            shape.fill(RadialGradient(
                colors: [Color(dobra: 0x639eff).opacity(0.28), .clear],
                center: UnitPoint(x: 0.07, y: 0), startRadius: 0, endRadius: 115
            ))
        } else {
            if #available(macOS 26, *) {
                Color.clear.glassEffect(.regular, in: shape)
            } else {
                shape.fill(.ultraThinMaterial)
            }
            shape.fill(LinearGradient(
                colors: [Color(dobra: 0x142449).opacity(0.9),
                         Color(dobra: 0x060b1c).opacity(0.96),
                         Color(dobra: 0x141335).opacity(0.91)],
                startPoint: .top, endPoint: .bottom
            ))
            shape.fill(RadialGradient(
                colors: [Color(dobra: 0x639eff).opacity(0.35), .clear],
                center: UnitPoint(x: 0.07, y: 0), startRadius: 0, endRadius: 115
            ))
        }
    }

    @ViewBuilder private var lightSurface: some View {
        if opaque {
            shape.fill(Color(dobra: 0xedf1f7))
            shape.fill(LinearGradient(
                colors: [Color(dobra: 0xf4f7fb), Color(dobra: 0xebeff6), Color(dobra: 0xe3e9f3)],
                startPoint: .top, endPoint: .bottom
            ))
            shape.fill(RadialGradient(
                colors: [.white.opacity(0.38), .clear],
                center: UnitPoint(x: 0.07, y: 0), startRadius: 0, endRadius: 115
            ))
        } else {
            if #available(macOS 26, *) {
                shape.fill(.thinMaterial)
            } else {
                shape.fill(.regularMaterial)
            }
            shape.fill(LinearGradient(
                colors: [Color(dobra: 0xf4f7fb).opacity(0.84),
                         Color(dobra: 0xebeff6).opacity(0.88),
                         Color(dobra: 0xe3e9f3).opacity(0.85)],
                startPoint: .top, endPoint: .bottom
            ))
            shape.fill(RadialGradient(
                colors: [.white.opacity(0.4), .clear],
                center: UnitPoint(x: 0.07, y: 0), startRadius: 0, endRadius: 115
            ))
        }
    }

    @ViewBuilder private var liquidGlassSurface: some View {
        if opaque {
            shape.fill(colorScheme == .dark ? Color(dobra: 0x1b202b) : Color(dobra: 0xf0f2f7))
        } else {
            if #available(macOS 26, *) {
                Color.clear.glassEffect(.regular, in: shape)
            } else {
                shape.fill(.regularMaterial)
            }
            // The system's glass follows what is behind it: dark under a dark page with dark words over it, and the
            // reverse. This much of the words' opposite keeps them readable over anything, and the glass visible.
            shape.fill(DobraPalette.glassVeil(for: colorScheme))
            shape.fill(
                LinearGradient(
                    colors: [.white.opacity(0.13), .clear, .black.opacity(0.045)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
            )
        }
    }
}

/// While a pill is narrower than its words, they fade out before its edge instead of being cut by it.
struct PillReach: View {
    let width: CGFloat
    let full: CGFloat

    var body: some View {
        let missing = min(1, max(0, (full - width) / 24))
        HStack(spacing: 0) {
            Color.black.frame(width: max(0, width - 44))
            LinearGradient(colors: [.black, .black.opacity(1 - missing)], startPoint: .leading, endPoint: .trailing)
                .frame(width: 34)
            Color.black.opacity(1 - missing)
        }
    }
}

struct DobraPill: View {
    let state: AgentState
    let detail: String?
    /// In the place of the state's own, for a notice of the app.
    var title: String? = nil
    let controls: PillControls
    let motion: DobraMotion
    let signals: PillSignals

    @AppStorage(PillThemeSettings.themeKey) private var storedTheme = PillThemeSettings.defaultTheme.rawValue
    @Environment(\.pillThemeOverride) private var themeOverride
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var systemOpaque
    @Environment(\.pillReduceTransparencyOverride) private var opaqueOverride
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.pillIncreasedContrastOverride) private var contrastOverride

    private var theme: PillTheme {
        themeOverride ?? PillThemeSettings.resolve(storedRawValue: storedTheme)
    }

    private var palette: DobraPalette {
        DobraPalette(theme: theme, colorScheme: colorScheme,
                     opaque: opaqueOverride ?? systemOpaque,
                     increasedContrast: contrastOverride ?? (contrast == .increased))
    }

    var body: some View {
        if needsTimeline {
            TimelineView(.animation(minimumInterval: 1 / 120)) { _ in
                pill(at: CACurrentMediaTime())
            }
        } else {
            // Listening redraws only when a new level arrives through Observation.
            pill(at: CACurrentMediaTime())
        }
    }

    var needsTimeline: Bool {
        !signals.settled
    }

    private func pill(at now: TimeInterval) -> some View {
        let frame = motion.frame(at: now)
        let palette = palette
        // The capsule's own radius, kept while a taller pill (an answer) shrinks into it.
        let shape = RoundedRectangle(cornerRadius: 28, style: .circular)
        return ZStack(alignment: .top) {
            if let t = frame.dropTime {
                GlassDrop(time: t, theme: theme).padding(.top, signals.topExtension)
                    .opacity((1 - frame.opacity) * DobraMotion.ease(t / 0.09))
            }
            ZStack {
                DobraSurface(shape: shape, theme: theme)
                face(time: now - motion.start, palette: palette)
                    .frame(width: motion.contentWidth)
                    .mask(alignment: .leading) { PillReach(width: frame.width, full: motion.contentWidth) }
                    .opacity(frame.contentOpacity)
                    // Held by the left edge: while the pill is narrower, the mark is whole and the words fade out at
                    // the right, instead of both ends being cut.
                    .frame(width: frame.width, alignment: .leading)
            }
            .frame(width: frame.width, height: motion.height(at: now))
            .clipShape(shape)
            .overlay(shape.strokeBorder(palette.borderGradient, lineWidth: palette.borderWidth))
            .shadow(color: palette.primaryShadowColor, radius: 16, y: 12)
            .shadow(color: palette.secondaryShadowColor, radius: 4, y: 4)
            .opacity(frame.opacity)
            .offset(y: frame.verticalOffset)
            .padding(.top, 36 + signals.topExtension)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func face(time: Double, palette: DobraPalette) -> some View {
        HStack(spacing: 0) {
            mark(time: time, palette: palette)
                .frame(width: state == .listening ? 77 : 32, height: 32)
                .clipped()
                .shadow(color: palette.markShadowColor, radius: palette.markShadowRadius)
                .accessibilityHidden(true)
                .padding(.trailing, state == .awaitingConfirmation ? 8 : 12)
            if case .confirmation(let summary) = controls {
                // Keep the confirmation prompt visible while accidental-click protection delays
                // the interactive scrolling panel, then hand off to DobraButtons without overlap.
                if !signals.confirmationControlsInstalled {
                    InvitingQuestion(summary: summary, invitation: signals.invitation, palette: palette) {
                        Text(verbatim: summary)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(palette.primaryText)
                            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, minHeight: 36, maxHeight: 36, alignment: .topLeading)
                            .clipped()
                    }
                    .padding(.trailing, 10)
                } else {
                    Spacer(minLength: 0)
                }
            } else if state == .error || NotchOverlay.isQuestion(state, detail), let detail {
                Text(verbatim: detail)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 0)
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title ?? state.dobraTitle).font(.system(size: 15, weight: .semibold))
                    if let detail {
                        Text(verbatim: detail).font(.system(size: 13)).foregroundStyle(palette.detailText)
                    }
                }
                .foregroundStyle(palette.primaryText)
                .lineLimit(1)
                Spacer(minLength: 0)
            }
        }
        .padding(.leading, state == .awaitingConfirmation ? 18 : 14)
        // An error's text may reach the end of its line: it keeps a distance from the button.
        .padding(.trailing, controls.width + (state == .error && controls.width > 0 ? 18 : 10))
    }

    @ViewBuilder private func mark(time: Double, palette: DobraPalette) -> some View {
        switch state {
        case .idle:
            DobraRibbon()
        case .listening:
            let pulse = motion.reduced ? 0 : signals.level * (0.5 + 0.5 * sin(time * 16))
            HStack(spacing: 6) {
                DobraRibbon().scaleEffect(x: 1 - 0.09 * pulse, y: 1 + 0.14 * pulse, anchor: .bottom)
                HStack(spacing: 3) {
                    ForEach(0..<7, id: \.self) { i in
                        Capsule().fill(LinearGradient(colors: [.white, .reflection, Color(dobra: 0x7096ff)],
                                                      startPoint: .top, endPoint: .bottom))
                            .frame(width: 3, height: VoiceMeter.height(bar: i, level: signals.level,
                                                                      time: time, reduced: motion.reduced))
                    }
                }
                .opacity(motion.reduced ? 0.25 + 0.75 * signals.level : 1)
            }
        case .thinking:
            let ring = DobraThinkingRing()
            if motion.reduced {
                ring
            } else {
                MovingMark(content: ring, spinning: true)
            }
        case .acting:
            if motion.reduced {
                DobraRibbon()
            } else {
                MovingMark(content: DobraRibbon(showTip: !signals.pointing), spinning: false)
                    .id(signals.pointing)
            }
        case .awaitingConfirmation:
            symbol("checkmark.shield", color: palette.confirmationIcon)
        case .interrupted:
            symbol("pause.fill", color: palette.interruptedIcon)
        case .error:
            symbol("exclamationmark.circle", color: palette.errorIcon)
        }
    }

    private func symbol(_ name: String, color: Color) -> some View {
        Image(systemName: name).font(.system(size: 24, weight: .medium))
            .foregroundStyle(color).frame(width: 32, height: 32)
    }
}

/// The mark of "Pensando", still.
struct DobraThinkingRing: View {
    var body: some View {
        Circle()
            .stroke(AngularGradient(colors: [.action, Color(dobra: 0x228bff), .clear,
                    Color(dobra: 0xb7b6ff), Color(dobra: 0x6760ff), .clear, .action], center: .center),
                    lineWidth: 5)
            .frame(width: 23, height: 23)
            .rotationEffect(.degrees(30))
            .frame(width: 32, height: 32)
    }
}

/// Animate a single cached mark without re-rendering the glass or text.
private struct MovingMark<Content: View>: NSViewRepresentable {
    let content: Content
    let spinning: Bool

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: CGRect(x: 0, y: 0, width: 32, height: 32))
        view.wantsLayer = true
        let mark = CALayer()
        mark.frame = view.bounds
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        mark.contentsScale = renderer.scale
        mark.contents = renderer.cgImage
        view.layer?.addSublayer(mark)
        let animation = CAKeyframeAnimation(keyPath: spinning ? "transform.rotation.z" : "transform.translation.y")
        animation.duration = spinning ? 1.45 : 2 * .pi / 5
        animation.values = (0...90).map { step -> Double in
            let phase = 2 * Double.pi * Double(step) / 90
            return spinning ? -phase : 1.5 * sin(phase)
        }
        animation.repeatCount = .infinity
        // Turned by the clock, not by when it began: the answer's ring goes on from the very same angle.
        if spinning { animation.timeOffset = CACurrentMediaTime().truncatingRemainder(dividingBy: animation.duration) }
        animation.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
        mark.add(animation, forKey: "motion")
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    static func dismantleNSView(_ view: NSView, coordinator: ()) {
        view.layer?.sublayers?.first?.removeAllAnimations()
    }
}

struct DobraButtons: View {
    let controls: PillControls
    let signals: PillSignals?
    let respond: (Bool) -> Void
    @State private var visible: Bool
    @AppStorage(PillThemeSettings.themeKey) private var storedTheme = PillThemeSettings.defaultTheme.rawValue
    @Environment(\.pillThemeOverride) private var themeOverride
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var systemOpaque
    @Environment(\.pillReduceTransparencyOverride) private var opaqueOverride
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.pillIncreasedContrastOverride) private var contrastOverride

    init(controls: PillControls, signals: PillSignals? = nil, initiallyVisible: Bool = false, respond: @escaping (Bool) -> Void) {
        self.controls = controls
        self.signals = signals
        self.respond = respond
        _visible = State(initialValue: initiallyVisible)
    }

    private var palette: DobraPalette {
        let theme = themeOverride ?? PillThemeSettings.resolve(storedRawValue: storedTheme)
        return DobraPalette(theme: theme, colorScheme: colorScheme,
                            opaque: opaqueOverride ?? systemOpaque,
                            increasedContrast: contrastOverride ?? (contrast == .increased))
    }

    var body: some View {
        let palette = palette
        HStack(spacing: 10) {
            switch controls {
            case .none:
                EmptyView()
            case .stop:
                Button { respond(false) } label: {
                    RoundedRectangle(cornerRadius: 3).frame(width: 12, height: 12).frame(width: 36)
                }
                .accessibilityLabel(PillButtons.stop)
                .opacity(visible ? 1 : 0)
            case .dismiss:
                Button { respond(false) } label: {
                    Image(systemName: "xmark").frame(width: 36)
                }
                .accessibilityLabel(PillButtons.close)
                .opacity(visible ? 1 : 0)
            case .retry:
                Group {
                    Button(PillButtons.retry) { respond(true) }
                        .buttonStyle(PillButton(width: 124, palette: palette))
                    Button { respond(false) } label: {
                        Image(systemName: "xmark").frame(width: 36)
                    }
                    .buttonStyle(PillButton(width: 36, palette: palette))
                    .accessibilityLabel(PillButtons.close)
                }
                .opacity(visible ? 1 : 0)
            case .confirmation(let summary):
                let heard = signals?.answerWords
                let hint = heard ?? signals?.confirmationHint
                InvitingQuestion(summary: summary, invitation: hint == nil ? signals?.invitation : nil, palette: palette) {
                    VStack(alignment: .leading, spacing: 1) {
                        ScrollView {
                            Text(verbatim: summary)
                                .font(.system(size: 15, weight: .semibold))
                                .frame(maxWidth: .infinity, minHeight: hint == nil ? 36 : 20, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        if let hint {
                            Text(verbatim: hint)
                                .font(.system(size: 12))
                                .foregroundStyle(palette.detailText)
                                .lineLimit(1)
                                .truncationMode(heard == nil ? .tail : .head)
                                .minimumScaleFactor(0.8)
                        }
                    }
                }
                Group {
                    Text(PillButtons.cancel)
                        .modifier(PillLabel(width: 90, palette: palette))
                        .overlay { ConfirmationClick { respond(false) } }
                    Text(PillButtons.confirm)
                        .modifier(PillLabel(width: 100, primary: true, palette: palette))
                        .overlay { ConfirmationClick { respond(true) } }
                }
                .opacity(visible ? 1 : 0)
            }
        }
        .foregroundStyle(palette.primaryText)
        .buttonStyle(PillButton(width: controls.width, palette: palette))
        .onAppear { withAnimation(.easeOut(duration: 0.16)) { visible = true } }
    }
}

/// The question with the invitation under it, when it fits in one line; as `plain` draws it otherwise.
private struct InvitingQuestion<Plain: View>: View {
    let summary: String
    let invitation: String?
    let palette: DobraPalette
    @ViewBuilder let plain: Plain

    var body: some View {
        // A line break would be cut to its first line.
        if let invitation, !summary.contains(where: \.isNewline) {
            ViewThatFits(in: .horizontal) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: summary)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(palette.primaryText)
                        .frame(minHeight: 20)
                    Text(verbatim: invitation)
                        .font(.system(size: 12))
                        .foregroundStyle(palette.detailText)
                }
                .lineLimit(1)
                .fixedSize()
                .frame(maxWidth: .infinity, minHeight: 36, maxHeight: 36, alignment: .leading)
                plain
            }
        } else {
            plain
        }
    }
}

private struct PillButton: ButtonStyle {
    let width: CGFloat
    let palette: DobraPalette

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(PillLabel(width: width, palette: palette))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

private struct PillLabel: ViewModifier {
    let width: CGFloat
    var primary = false
    let palette: DobraPalette
    @State private var hover = false

    func body(content: Content) -> some View {
        let fill = primary ? palette.primaryButtonFill(hovered: hover) : palette.secondaryButtonFill(hovered: hover)
        let border = primary ? palette.primaryButtonBorder : palette.secondaryButtonBorder
        content
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(primary ? palette.primaryButtonForeground : palette.secondaryButtonForeground)
            .frame(width: width, height: 36)
            .background(fill, in: Capsule())
            .overlay {
                Capsule().strokeBorder(border, lineWidth: palette.buttonBorderWidth)
                    .clipShape(Capsule())
            }
            .contentShape(Capsule())
            .onHover { hover = $0 }
    }
}

/// Read once: the pill redraws many times a second.
private enum PillButtons {
    static let stop = appText("Parar", "Stop", chinese: "停止")
    static let close = appText("Fechar", "Close", chinese: "关闭")
    static let retry = appText("Tentar de novo", "Try Again", chinese: "重试")
    static let cancel = appText("Cancelar", "Cancel", chinese: "取消")
    static let confirm = appText("Confirmar", "Confirm", chinese: "确认")
}
