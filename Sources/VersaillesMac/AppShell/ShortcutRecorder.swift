import AppKit
import Foundation
import Observation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// Rules for a recorded shortcut. Pure, so tests can drive them without a window.
@MainActor
enum ShortcutRules {
    /// The space bar, as keycaps and VoiceOver name it.
    nonisolated static let space = appText("Espaço", "Space", chinese: "空格键")
    /// The modifiers a shortcut can carry. Caps Lock and the numeric-pad flag are ignored on purpose.
    static let relevant = ModifierChord.relevant
    private static let trigger: NSEvent.ModifierFlags = [.control, .option, .command]

    /// Keys that set the Fn flag on their own, or that need Fn on a laptop: arrows, Home, End, Page Up,
    /// Page Down, Forward Delete and Help. F keys do the same.
    private static let impliesFn: Set<UInt16> = [0x7B, 0x7C, 0x7D, 0x7E, 0x73, 0x77, 0x74, 0x79, 0x75, 0x72]

    enum Refusal: Equatable {
        case needsModifier, fnNeedsModifiers, reserved, unsupportedKey, invalid, inUse, takenElsewhere,
             needsInputMonitoring, saveFailed, previousLost

        var message: String {
            switch self {
            case .needsModifier: appText("Use Command, Option ou Control com uma tecla, ou duas modificadoras juntas, como Fn + Control. Só F1 a F20 servem sozinhas.", "Use Command, Option, or Control with a key, or two modifier keys together, such as Fn + Control. Only F1 to F20 work on their own.", chinese: "请将 Command、Option 或 Control 与一个按键组合，或同时使用两个修饰键，例如 Fn + Control。只有 F1 到 F20 可以单独使用。")
            case .fnNeedsModifiers: appText("O Fn só funciona junto de outras modificadoras, como Fn + Control.", "Fn only works together with other modifier keys, such as Fn + Control.", chinese: "Fn 只能与其他修饰键一起使用，例如 Fn + Control。")
            case .reserved: appText("Esse atalho é reservado pelo macOS. Escolha outro.", "macOS reserves that shortcut. Choose another.", chinese: "该快捷键已被 macOS 保留，请另选一个。")
            case .unsupportedKey: appText("Essa tecla não funciona em atalhos. Tente outra.", "That key doesn't work in shortcuts. Try another.", chinese: "这个按键不能用于快捷键，请换一个。")
            case .invalid: appText("Esse atalho não é válido. Tente outro.", "That shortcut isn't valid. Try another.", chinese: "这个快捷键无效，请换一个。")
            case .inUse: appText("Esse atalho já está em uso por outro app", "Another app is already using that shortcut", chinese: "另一个应用已在使用该快捷键")
            case .takenElsewhere: appText("O macOS ou outro app já usa essa combinação. Escolha outra.", "macOS or another app already uses that combination. Choose another.", chinese: "macOS 或其他应用已在使用该组合，请另选一个。")
            case .needsInputMonitoring: appText("Esse atalho precisa da permissão \(OnboardingStrings.permissionName(.inputMonitoring)). Libere em Permissões.", "That shortcut needs \(OnboardingStrings.permissionName(.inputMonitoring)). Allow it in Permissions.", chinese: "该快捷键需要“\(OnboardingStrings.permissionName(.inputMonitoring))”权限。请在“权限”中允许。")
            case .saveFailed: appText("Não foi possível salvar o atalho. Tente de novo.", "Couldn't save the shortcut. Try again.", chinese: "无法保存快捷键，请重试。")
            case .previousLost: appText("Outro app tomou o atalho anterior. Grave um novo.", "Another app took the previous shortcut. Record a new one.", chinese: "另一个应用占用了原来的快捷键，请重新录制。")
            }
        }
    }

    enum Verdict: Equatable {
        case accepted(String)
        case cancelled
        case refused(Refusal)
    }

    static let escapeCode: UInt16 = 0x35
    static let deleteCodes: Set<UInt16> = [0x33, 0x75]

    /// `kVK_*` virtual key codes mapped to the key names the flow's grammar accepts.
    /// Built from `CGInputMapping` and filtered through the same parser that registers the hot key,
    /// so a recorded key can never be one `GlobalShortcut` would reject.
    static let keys: [UInt16: String] = {
        var table: [UInt16: String] = [:]
        for name in KeyName.allCases {
            let token = display(name.rawValue)
            guard (try? GlobalShortcut.Combination("Option+" + token)) != nil else { continue }
            table[UInt16(CGInputMapping.keyCode(for: name))] = token
        }
        for (name, code) in GlobalShortcut.Combination.functionKeyCodes { table[UInt16(code)] = name.uppercased() }
        return table
    }()

    private static func display(_ raw: String) -> String {
        raw.count == 1 ? raw.uppercased() : raw.prefix(1).uppercased() + raw.dropFirst()
    }

    static func isFunctionKey(_ token: String) -> Bool {
        GlobalShortcut.Combination.functionKeyCodes[token.lowercased()] != nil
    }

    /// Exact modifier sets only: ⌘⇧Espaço is not Spotlight, so it stays available.
    private static let reserved: [String: [NSEvent.ModifierFlags]] = [
        "Space": [[.command], [.control]],
        "Tab": [[.command]],
        "Q": [[.command], [.control, .command]],
        "W": [[.command]], "H": [[.command]], "M": [[.command]],
        "3": [[.command, .shift]], "4": [[.command, .shift]], "5": [[.command, .shift]],
    ]

    /// The modifiers held with a key, without an Fn flag that came from the key itself.
    static func modifiers(_ flags: NSEvent.ModifierFlags, with keyCode: UInt16) -> NSEvent.ModifierFlags {
        let mods = flags.intersection(relevant)
        guard impliesFn.contains(keyCode) || keys[keyCode].map(isFunctionKey) == true else { return mods }
        return mods.subtracting(.function)
    }

    static func evaluate(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Verdict {
        let mods = modifiers(flags, with: keyCode)
        if keyCode == escapeCode { return .cancelled }
        if deleteCodes.contains(keyCode), mods.isEmpty { return .cancelled }
        guard let token = keys[keyCode] else { return .refused(.unsupportedKey) }
        // macOS keeps Fn + key for itself and the hot key API cannot see Fn. Dropping it would record another shortcut.
        if mods.contains(.function) { return .refused(.fnNeedsModifiers) }
        if !isFunctionKey(token) {
            guard !mods.isDisjoint(with: trigger) else { return .refused(.needsModifier) }
            if reserved[token]?.contains(mods) == true { return .refused(.reserved) }
        }
        return .accepted(spelling(mods, token))
    }

    /// Modifiers on their own need at least two, so a single key never opens Versailles by accident.
    static func evaluate(modifiers flags: NSEvent.ModifierFlags) -> Verdict {
        let mods = flags.intersection(relevant)
        guard symbols(mods).count >= 2 else { return .refused(.needsModifier) }
        return .accepted(spelling(mods))
    }

    /// `Fn+Control+Option+Shift+Command+Key`, the order the system draws ⌃⌥⇧⌘.
    static func spelling(_ mods: NSEvent.ModifierFlags, _ token: String? = nil) -> String {
        var parts: [String] = []
        if mods.contains(.function) { parts.append("Fn") }
        if mods.contains(.control) { parts.append("Control") }
        if mods.contains(.option) { parts.append("Option") }
        if mods.contains(.shift) { parts.append("Shift") }
        if mods.contains(.command) { parts.append("Command") }
        return (parts + (token.map { [$0] } ?? [])).joined(separator: "+")
    }

    static func symbols(_ mods: NSEvent.ModifierFlags) -> [String] {
        var out: [String] = []
        if mods.contains(.function) { out.append("Fn") }
        if mods.contains(.control) { out.append("⌃") }
        if mods.contains(.option) { out.append("⌥") }
        if mods.contains(.shift) { out.append("⇧") }
        if mods.contains(.command) { out.append("⌘") }
        return out
    }

    /// A stored value as it is written in a sentence: "Fn+Control", "Option+Espaço". A longer one takes the symbols of the
    /// keys ("⌃⌥Espaço"), so the sentence still fits its line.
    static func written(_ value: String) -> String {
        let names = value.split(separator: "+", omittingEmptySubsequences: true).map { spoken(String($0)) }
        let whole = names.joined(separator: "+")
        guard whole.count > 13 else { return whole }
        let symbols = ["Control": "⌃", "Option": "⌥", "Shift": "⇧", "Command": "⌘"]
        return names.map { symbols[$0] ?? $0 }.joined()
    }

    /// What VoiceOver should say for a stored value such as `Option+Space`.
    static func spoken(_ value: String) -> String {
        value.split(separator: "+", omittingEmptySubsequences: true).map { part in
            switch part.lowercased() {
            case "option", "opt", "alt": "Option"
            case "command", "cmd": "Command"
            case "control", "ctrl": "Control"
            case "shift": "Shift"
            case "fn", "function": "Fn"
            case "space": space
            case "up": appText("Seta para cima", "Up Arrow", chinese: "上箭头")
            case "down": appText("Seta para baixo", "Down Arrow", chinese: "下箭头")
            case "left": appText("Seta para a esquerda", "Left Arrow", chinese: "左箭头")
            case "right": appText("Seta para a direita", "Right Arrow", chinese: "右箭头")
            default: part.count == 1 || isFunctionKey(String(part)) ? part.uppercased() : display(String(part))
            }
        }.joined(separator: " ")
    }
}

/// Texts the recorder button shows and VoiceOver reads. VoiceOver adds "button" between label and hint.
@MainActor
enum ShortcutStrings {
    static let howToUse = appText("Segure para falar, toque para digitar", "Hold to talk, tap to type", chinese: "按住说话，轻点输入")
    static let idleTitle = appText("Clique e pressione o novo atalho", "Click and press the new shortcut", chinese: "点按后按下新的快捷键")
    static let recordingTitle = appText("Pressione as teclas…", "Press the keys…", chinese: "请按下组合键…")
    static let recordingLabel = appText("Gravando atalho", "Recording shortcut", chinese: "正在录制快捷键")
    static let recordingHint = appText("Pressione as teclas. Esc cancela.", "Press the keys. Esc cancels.", chinese: "请按下组合键。Esc 取消。")
    static let idleHint = appText("Clique para gravar um novo", "Click to record a new one", chinese: "点按以录制新的快捷键")
    static func idleLabel(current value: String) -> String { appText("Atalho atual: ", "Current shortcut: ", chinese: "当前快捷键：") + ShortcutRules.spoken(value) }
}

/// Records a shortcut from the keys the person presses.
///
/// Capture uses a local event monitor, which only sees events sent to this app and needs no permission. A tap
/// that uses Input Monitoring, when granted, only tells it that some key was pressed. While recording, the global hot key is released so pressing
/// ⌥Espaço does not start a listening session. It returns on every way out: accept, cancel, window close.
@MainActor @Observable
final class ShortcutRecorder {
    enum Phase: Equatable { case idle, recording, captured(String), applying(String) }

    private(set) var phase = Phase.idle
    /// The modifiers on screen. While a chord is being let go it stays whole, because it may be the shortcut.
    private(set) var heldModifiers: NSEvent.ModifierFlags = []
    /// The final key, once pressed. Nil for a shortcut made only of modifiers.
    private(set) var pressedKey: String?
    private(set) var warning: String?
    /// What macOS already does with Fn, when the current shortcut uses it.
    private(set) var notice: String?

    var isRecording: Bool { phase != .idle }
    /// Shown by the large keys while a recording is on screen.
    var liveKeys: [String] { ShortcutRules.symbols(heldModifiers) + (pressedKey.map { [$0 == "Space" ? ShortcutRules.space : $0] } ?? []) }

    @ObservationIgnored private let suspend: @MainActor () -> Void
    @ObservationIgnored private let resume: @MainActor () throws -> Void
    @ObservationIgnored private let apply: @MainActor (String) async throws -> Void
    @ObservationIgnored private let announce: @MainActor (String) -> Void
    @ObservationIgnored private let fnUsage: @MainActor () -> FnKeyUsage
    /// The modifiers physically down, as opposed to the ones on screen.
    @ObservationIgnored private var down: NSEvent.ModifierFlags = []
    /// These modifiers went with a refused key, or were down before recording. Letting them go records nothing.
    @ObservationIgnored private var spent = false
    /// A key went down with the current modifiers, whether or not it reached this app.
    @ObservationIgnored private var sawKey = false
    @ObservationIgnored private let watchKeys: @MainActor (@escaping @MainActor () -> Void) -> AnyObject?
    @ObservationIgnored private var keyWatch: AnyObject?
    @ObservationIgnored private let commitDelay: Duration
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    @ObservationIgnored private var pending: Task<Void, Never>?

    init(commitDelay: Duration = .milliseconds(340),
         suspend: @escaping @MainActor () -> Void, resume: @escaping @MainActor () throws -> Void,
         apply: @escaping @MainActor (String) async throws -> Void,
         announce: @escaping @MainActor (String) -> Void = ShortcutRecorder.speak,
         fnUsage: @escaping @MainActor () -> FnKeyUsage = FnKeyUsage.current,
         watchKeys: @escaping @MainActor (@escaping @MainActor () -> Void) -> AnyObject? = ShortcutRecorder.watchAllKeys) {
        self.commitDelay = commitDelay
        self.suspend = suspend
        self.resume = resume
        self.apply = apply
        self.announce = announce
        self.fnUsage = fnUsage
        self.watchKeys = watchKeys
    }

    isolated deinit {
        teardown()
        if isRecording { try? resume() }
    }

    /// Shortcuts that macOS or another app consumes (⌘⇧4) never reach the local monitor. Without this their modifiers
    /// would look like a chord. Recording still works when the tap is refused.
    static func watchAllKeys(_ onKey: @escaping @MainActor () -> Void) -> AnyObject? {
        InputTap(types: [.keyDown]) { type, _ in if type == .keyDown { onKey() } }
    }

    static func speak(_ text: String) {
        guard let app = NSApp else { return }
        NSAccessibility.post(element: app, notification: .announcementRequested, userInfo: [
            .announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }

    /// Call with the shortcut in use, so the notice follows both the shortcut and the system setting.
    func refreshNotice(for value: String) {
        let usesFn = (try? GlobalShortcut.Combination(value))?.flags.contains(.function) == true
        let fresh = usesFn ? fnUsage().notice : nil
        if notice != fresh { notice = fresh }
    }

    func start(window: NSWindow? = NSApp?.keyWindow, held: NSEvent.ModifierFlags = NSEvent.modifierFlags) {
        guard phase == .idle else { return }
        phase = .recording
        down = held.intersection(ShortcutRules.relevant)
        spent = !down.isEmpty
        sawKey = false
        keyWatch = watchKeys { [weak self] in
            guard let self, !down.isEmpty else { return }
            sawKey = true
        }
        heldModifiers = []
        pressedKey = nil
        warning = nil
        suspend()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            MainActor.assumeIsolated { self?.consume(event) == true } ? nil : event
        }
        if let window {
            let center = NotificationCenter.default
            for name in [NSWindow.willCloseNotification, NSWindow.didResignKeyNotification] {
                observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.cancel() }
                })
            }
        }
        announce(ShortcutStrings.recordingLabel)
    }

    /// Ends a recording that has not been applied yet and keeps the previous shortcut.
    func cancel() {
        switch phase {
        case .idle, .applying: return
        case .recording, .captured: break
        }
        pending?.cancel()
        pending = nil
        // While recording, the only warnings are refused chords, which belong to this attempt and are
        // hidden once it ends (`editorWarning`); dropping them keeps VoiceOver from hearing them again.
        // A warning set by `finishCapture` (the previous shortcut was lost) outlives the attempt.
        warning = nil
        finishCapture()
        heldModifiers = []
        pressedKey = nil
        phase = .idle
        if let warning { announce(warning) }
    }

    /// The monitor's handler. True means swallow the event, so nothing else in the window reacts to it.
    func consume(_ event: NSEvent) -> Bool {
        guard phase == .recording else { return phase != .idle }
        switch event.type {
        case .flagsChanged:
            modifiersChanged(to: event.modifierFlags.intersection(ShortcutRules.relevant))
        case .keyDown:
            // The key that opened the recorder (Space on the focused button) may still be repeating.
            guard !event.isARepeat else { return true }
            let flags = ShortcutRules.modifiers(event.modifierFlags, with: event.keyCode)
            switch ShortcutRules.evaluate(keyCode: event.keyCode, flags: flags) {
            case .cancelled:
                cancel()
            case let .refused(reason):
                heldModifiers = flags
                pressedKey = nil
                spent = !down.isEmpty
                refuse(reason)
            case let .accepted(value):
                heldModifiers = flags
                pressedKey = ShortcutRules.keys[event.keyCode]
                capture(value)
            }
        default:
            return false
        }
        return true
    }

    /// Modifiers alone are recorded when the last one is released, so a key can still join them until then.
    private func modifiersChanged(to flags: NSEvent.ModifierFlags) {
        let added = !flags.isSubset(of: down)
        down = flags
        pressedKey = nil
        if added { warning = nil }
        guard flags.isEmpty, !spent, !heldModifiers.isEmpty else {
            if added || spent { heldModifiers = flags }
            if flags.isEmpty { (spent, sawKey) = (false, false) }
            return
        }
        guard !sawKey else {
            sawKey = false
            heldModifiers = []
            refuse(.takenElsewhere)
            return
        }
        switch ShortcutRules.evaluate(modifiers: heldModifiers) {
        case let .accepted(value):
            capture(value)
        case let .refused(reason):
            heldModifiers = []
            refuse(reason)
        case .cancelled:
            heldModifiers = []
        }
    }

    private func refuse(_ reason: ShortcutRules.Refusal) {
        warning = reason.message
        announce(reason.message)
    }

    private func capture(_ value: String) {
        warning = nil
        phase = .captured(value)
        pending = Task { [weak self, commitDelay] in
            // Let the pressed keys be seen before the recorder closes.
            try? await Task.sleep(for: commitDelay)
            guard !Task.isCancelled else { return }
            await self?.commit(value)
        }
    }

    /// Resolves when a captured shortcut has been applied or refused. Tests use it instead of sleeping.
    func settle() async { await pending?.value }

    private func commit(_ value: String) async {
        guard phase == .captured(value) else { return }
        phase = .applying(value)
        let lost = finishCapture()
        do {
            try await apply(value)
            warning = nil
            refreshNotice(for: value)
            if let notice { announce(notice) }
        } catch GlobalShortcut.ShortcutError.unavailable {
            warning = lost ? ShortcutRules.Refusal.previousLost.message : ShortcutRules.Refusal.inUse.message
        } catch GlobalShortcut.ShortcutError.needsInputMonitoring {
            warning = ShortcutRules.Refusal.needsInputMonitoring.message
        } catch GlobalShortcut.ShortcutError.invalid {
            warning = ShortcutRules.Refusal.invalid.message
        } catch {
            warning = ShortcutRules.Refusal.saveFailed.message
        }
        heldModifiers = []
        pressedKey = nil
        phase = .idle
        if let warning { announce(warning) }
    }

    /// Stops listening and gives the global hot key back. Returns true when the key could not be restored.
    @discardableResult
    private func finishCapture() -> Bool {
        teardown()
        do { try resume() } catch {
            warning = ShortcutRules.Refusal.previousLost.message
            return true
        }
        return false
    }

    private func teardown() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        keyWatch = nil
        for token in observers { NotificationCenter.default.removeObserver(token) }
        observers.removeAll()
    }
}
