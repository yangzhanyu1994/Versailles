import AppKit
import VersaillesCore
import VersaillesRuntime

/// Read once: the pill redraws many times a second.
private enum DobraTitles {
    static let idle = appText("Pronto", "Ready", chinese: "就绪")
    static let listening = appText("Ouvindo", "Listening", chinese: "正在聆听")
    static let thinking = appText("Pensando", "Thinking", chinese: "正在思考")
    static let acting = appText("Agindo", "Working", chinese: "正在执行")
    static let awaitingConfirmation = appText("Confirmação", "Confirmation", chinese: "确认操作")
    static let interrupted = appText("Interrompido", "Interrupted", chinese: "已中断")
    static let error = appText("Erro", "Error", chinese: "错误")
}

extension AgentState {
    package var dobraTitle: String {
        switch self {
        case .idle: DobraTitles.idle
        case .listening: DobraTitles.listening
        case .thinking: DobraTitles.thinking
        case .acting: DobraTitles.acting
        case .awaitingConfirmation: DobraTitles.awaitingConfirmation
        case .interrupted: DobraTitles.interrupted
        case .error: DobraTitles.error
        }
    }

    var pillWidth: CGFloat {
        switch self {
        case .idle: 162
        case .listening: 230
        case .thinking: 190
        case .acting: 168
        case .awaitingConfirmation: 360
        case .interrupted: 220
        case .error: 232
        }
    }
}

struct DobraLayout {
    let anchor: CGPoint
    let availableWidth: CGFloat

    init(screen: CGRect, topInset: CGFloat, menuHeight: CGFloat, left: CGRect?, right: CGRect?) {
        let middle: CGFloat
        if let left, let right, left.maxX < right.minX {
            middle = (left.maxX + right.minX) / 2
        } else {
            middle = screen.midX
        }
        anchor = CGPoint(x: middle, y: screen.maxY - (topInset > 0 ? topInset : menuHeight))
        availableWidth = 2 * min(middle - screen.minX, screen.maxX - middle) - 16
    }

    /// A pill wide enough for the two lines of an error or a question, at the smallest size its face shrinks them to.
    static func messageWidth(_ message: String, controls: PillControls, least: CGFloat, most: CGFloat = 640) -> CGFloat {
        let font = NSFont.systemFont(ofSize: 15 * 0.85, weight: .semibold)
        let line = ceil(font.ascender - font.descender + font.leading)
        // The mark, the paddings and the buttons, with a little to spare.
        let around = 88 + controls.width
        return stride(from: least, to: most, by: 10).first { width in
            let room = CGSize(width: width - around, height: .greatestFiniteMagnitude)
            return (message as NSString).boundingRect(
                with: room, options: .usesLineFragmentOrigin, attributes: [.font: font]).height <= 2 * line + 1
        } ?? most
    }

    // AppKit's origin is the bottom left of the primary display, even on other screens.
    static func convert(_ rect: Rect, primaryTop: CGFloat) -> CGRect? {
        guard rect.minX.isFinite, rect.minY.isFinite, rect.maxX.isFinite, rect.maxY.isFinite,
              rect.size.width > 0, rect.size.height > 0 else { return nil }
        return CGRect(x: rect.minX, y: primaryTop - rect.maxY,
                      width: rect.size.width, height: rect.size.height)
    }

    func panelFrame(width: CGFloat, height: CGFloat) -> CGRect {
        CGRect(x: anchor.x - width / 2, y: anchor.y - height, width: width, height: height)
    }

    func controlsFrame(pillWidth: CGFloat, controlsWidth: CGFloat, centerY: CGFloat) -> CGRect {
        CGRect(x: anchor.x + pillWidth / 2 - 10 - controlsWidth, y: anchor.y - centerY - 18,
               width: controlsWidth, height: 36)
    }
}

struct DobraMotion {
    let start: TimeInterval
    let fromWidth: CGFloat
    let toWidth: CGFloat
    let opening: Bool
    let closing: Bool
    let reduced: Bool
    /// The height the pill comes from: an answer of several lines is taller than the other states.
    var fromHeight: CGFloat = 56
    /// When this motion was asked for: `start` is earlier when it goes on from a drop already on screen.
    var asked: TimeInterval?
    /// How visible the pill and its words were then: whatever interrupts them goes on from there.
    var fromOpacity: Double?
    var fromContent = 1.0
    /// Fades where the capsule is, without the drop: "Pensando" takes the place of the pill that listened.
    var inPlace = false
    /// The width the words were laid out for. A pill that closes while still opening is narrower than its words.
    var faceWidth: CGFloat?
    var contentWidth: CGFloat { faceWidth ?? (closing ? fromWidth : toWidth) }
    var duration: TimeInterval { reduced ? 0.16 : closing ? 0.657 : opening ? 0.85 : 0.38 }

    /// Seconds from `start` until the pill's text reaches full readability.
    var readableDelay: TimeInterval {
        if closing { return 0 }
        if reduced || inPlace { return 0.16 }
        return opening ? 0.62 : 0.16
    }

    // Resume from the visible drop when a new state or a dismissal interrupts the pull.
    static func transition(from previous: Self?, at now: Double, width: CGFloat,
                           closing: Bool, reduced: Bool, inPlace: Bool = false) -> Self {
        let frame = previous?.frame(at: now)
        let drop = reduced ? nil : frame?.dropTime
        let opening = !closing && (previous == nil || drop != nil)
        let elapsed = drop.map { closing ? 0.265 + (0.49 - $0) / 1.25 : $0 } ?? 0
        return Self(start: now - elapsed, fromWidth: opening ? 56 : frame?.width ?? 56,
                    toWidth: closing ? 56 : width, opening: opening, closing: closing, reduced: reduced,
                    asked: now, fromOpacity: drop == nil ? frame?.opacity : nil, fromContent: frame?.contentOpacity ?? 1,
                    // A drop on screen is never swapped for a fade.
                    inPlace: inPlace && !reduced && drop == nil && (opening || closing),
                    faceWidth: closing ? previous?.contentWidth : nil)
    }

    struct Frame {
        var width: CGFloat
        var verticalOffset: CGFloat {
            guard let dropTime else { return 0 }
            return 64 * (DobraMotion.ease(dropTime / 0.46) - 1)
        }
        var dropTime: Double?
        var opacity: Double
        var contentOpacity: Double
    }

    /// The height goes back to the capsule's together with the width, before the drop goes up.
    func height(at now: TimeInterval) -> CGFloat {
        guard fromHeight != 56, !(reduced && closing) else { return fromHeight }
        guard !reduced else { return 56 }
        guard closing else { return 56 + (fromHeight - 56) * (1 - Self.ease((now - start) / 0.24)) }
        return 56 + (fromHeight - 56) * (1 - Self.ease(shrinkingTime(at: now) / 0.2))
    }

    static let contentFade: TimeInterval = 0.1

    /// Closing, the capsule keeps its size until its words are nearly gone.
    private func shrinkingTime(at now: TimeInterval) -> TimeInterval {
        max(0, now - (asked ?? start) - 0.05 * fromContent)
    }

    static func ease(_ value: Double) -> Double {
        let t = min(1, max(0, value))
        return t * t * (3 - 2 * t)
    }

    static func spring(_ seconds: Double, response: Double, damping: Double) -> Double {
        let t = max(0, seconds) * 2 * .pi / response
        let f = sqrt(1 - damping * damping)
        return 1 - exp(-damping * t) * (cos(f * t) + damping / f * sin(f * t))
    }

    func frame(at now: TimeInterval) -> Frame {
        let t = max(0, now - start)
        if reduced {
            let fade = Self.ease(t / 0.16)
            return Frame(width: closing ? fromWidth : toWidth, dropTime: nil,
                         opacity: closing ? 1 - fade : fade, contentOpacity: 1)
        }
        let fade = Self.ease(t / 0.16)
        if inPlace {
            return Frame(width: closing ? fromWidth : toWidth, dropTime: nil,
                         opacity: closing ? (fromOpacity ?? 1) * (1 - fade) : fade, contentOpacity: closing ? fromContent : 1)
        }
        let drop = closing ? 0.49 - max(0, t - 0.265) * 1.25 : opening ? t : 0.49
        let age = opening ? t - 0.42 : closing ? shrinkingTime(at: now) : t
        // Start spreading before landing. Taper the residual spring displacement
        // to zero with zero velocity before the timeline stops.
        let spring = Self.spring(age, response: opening ? 0.41281 : closing ? 0.28 : 0.32,
                                 damping: opening ? 0.96 : closing ? 0.9 : 0.84)
        let settle = opening ? Self.ease((t - 0.64) / (duration - 0.64)) : (t >= duration ? 1.0 : 0.0)
        let progress = spring + (1 - spring) * settle
        let width = fromWidth + (toWidth - fromWidth) * progress
        // A capsule caught half faded in (a very short "Pensando") goes on to full from there.
        let shown = opening || closing ? 1 : (fromOpacity ?? 1) + (1 - (fromOpacity ?? 1)) * fade
        return Frame(width: max(56, width), dropTime: drop < 0.49 ? max(0, drop) : nil,
                     opacity: shown * Self.ease((drop - 0.305) / 0.185),
                     contentOpacity: closing ? fromContent * (1 - Self.ease((now - (asked ?? start)) / Self.contentFade)) : Self.ease(age / (opening ? readableDelay - 0.42 : 0.16)))
    }
}

struct VoiceMeter {
    static func normalized(_ rms: Float) -> Double {
        rms.isFinite ? Double(min(1, max(0, rms))) : 0
    }

    static func height(bar: Int, level: Double, time: Double, reduced: Bool) -> Double {
        if reduced { return bar.isMultiple(of: 2) ? 16 : 7 }
        let i = Double(bar), t = time * 10
        let gain = 0.55 + 0.26 * sin(i * 0.85 + t) + 0.19 * cos(i * 2.2 - t * 1.54)
        return 28 * (0.12 + 0.88 * level * gain)
    }
}
