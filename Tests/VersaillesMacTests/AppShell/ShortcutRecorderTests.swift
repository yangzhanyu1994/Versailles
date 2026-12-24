import AppKit
import Testing
import VersaillesRuntime
@testable import VersaillesMac

private let aquaSessionAvailable: Bool = {
    let manager = Process()
    let output = Pipe()
    manager.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    manager.arguments = ["managername"]
    manager.standardOutput = output
    do { try manager.run() } catch { return false }
    manager.waitUntilExit()
    let name = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    return manager.terminationStatus == 0 && name.trimmingCharacters(in: .whitespacesAndNewlines) == "Aqua"
}()

// Virtual key codes (`kVK_*`), written out so a wrong table in the code under test cannot hide.
private enum Key {
    static let space: UInt16 = 0x31, escape: UInt16 = 0x35, delete: UInt16 = 0x33, forwardDelete: UInt16 = 0x75
    static let v: UInt16 = 0x09, q: UInt16 = 0x0C, w: UInt16 = 0x0D, h: UInt16 = 0x04, m: UInt16 = 0x2E
    static let tab: UInt16 = 0x30, returnKey: UInt16 = 0x24, pageUp: UInt16 = 0x74, minus: UInt16 = 0x1B
    static let three: UInt16 = 0x14, four: UInt16 = 0x15, five: UInt16 = 0x17
    static let f5: UInt16 = 0x60, f20: UInt16 = 0x5A
    static let optionKey: UInt16 = 0x3A, commandKey: UInt16 = 0x37, controlKey: UInt16 = 0x3B
    static let fnKey: UInt16 = 0x3F, shiftKey: UInt16 = 0x38, left: UInt16 = 0x7B
}

@MainActor
private func keyDown(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], repeated: Bool = false) throws -> NSEvent {
    try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
        windowNumber: 0, context: nil, characters: "x", charactersIgnoringModifiers: "x",
        isARepeat: repeated, keyCode: code))
}

@MainActor
private func flagsChanged(_ code: UInt16, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
    try #require(NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: 0,
        windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
        isARepeat: false, keyCode: code))
}

@Suite("AppShell shortcut rules")
@MainActor
struct AppShellShortcutRulesTests {
    @Test func modifierPlusKeyIsAcceptedInDisplayOrder() {
        #expect(ShortcutRules.evaluate(keyCode: Key.space, flags: [.option]) == .accepted("Option+Space"))
        #expect(ShortcutRules.evaluate(keyCode: Key.v, flags: [.command, .shift]) == .accepted("Shift+Command+V"))
        #expect(ShortcutRules.evaluate(keyCode: Key.v, flags: [.command, .option, .control])
            == .accepted("Control+Option+Command+V"))
        // Caps Lock never counts. Arrows and F keys set Fn and the numeric-pad flag on their own.
        #expect(ShortcutRules.evaluate(keyCode: Key.v, flags: [.option, .capsLock]) == .accepted("Option+V"))
        #expect(ShortcutRules.evaluate(keyCode: Key.left, flags: [.option, .function, .numericPad])
            == .accepted("Option+Left"))
    }

    @Test func fnWithAnOrdinaryKeyIsRefusedInsteadOfDropped() {
        #expect(ShortcutRules.evaluate(keyCode: Key.v, flags: [.function]) == .refused(.fnNeedsModifiers))
        #expect(ShortcutRules.evaluate(keyCode: Key.v, flags: [.function, .control]) == .refused(.fnNeedsModifiers))
        #expect(ShortcutRules.evaluate(keyCode: Key.escape, flags: [.function]) == .cancelled)
        #expect(ShortcutRules.evaluate(keyCode: Key.forwardDelete, flags: [.function]) == .cancelled)
    }

    @Test func twoOrMoreModifiersStandAlone() {
        #expect(ShortcutRules.evaluate(modifiers: [.function, .control]) == .accepted("Fn+Control"))
        #expect(ShortcutRules.evaluate(modifiers: [.control, .option]) == .accepted("Control+Option"))
        #expect(ShortcutRules.evaluate(modifiers: [.function, .shift, .capsLock]) == .accepted("Fn+Shift"))
        #expect(ShortcutRules.evaluate(modifiers: [.function, .control, .option, .shift, .command])
            == .accepted("Fn+Control+Option+Shift+Command"))
        for alone: NSEvent.ModifierFlags in [[.function], [.control], [.option], [.shift], [.command], [.control, .capsLock]] {
            #expect(ShortcutRules.evaluate(modifiers: alone) == .refused(.needsModifier))
        }
        #expect(ShortcutRules.Refusal.needsModifier.message.contains("Fn + Control"))
    }

    @Test func everyAcceptedModifierChordRegisters() throws {
        let all: [NSEvent.ModifierFlags] = [.function, .control, .option, .shift, .command]
        var accepted = 0
        for mask in 0..<32 {
            var flags: NSEvent.ModifierFlags = []
            for (index, flag) in all.enumerated() where mask & (1 << index) != 0 { flags.insert(flag) }
            guard case let .accepted(value) = ShortcutRules.evaluate(modifiers: flags) else { continue }
            let combo = try GlobalShortcut.Combination(GlobalShortcut.spelling(value))
            #expect(combo.code == nil && combo.flags == flags, "\(value)")
            accepted += 1
        }
        #expect(accepted == 26)
        for invalid in ["Fn", "Control", "Fn+Function", "Fn+V", "Fn+F5", "Fn+Control+Space"] {
            #expect(throws: GlobalShortcut.ShortcutError.self) { try GlobalShortcut.Combination(invalid) }
        }
    }

    @Test func functionKeysStandAlone() {
        #expect(ShortcutRules.evaluate(keyCode: Key.f5, flags: []) == .accepted("F5"))
        #expect(ShortcutRules.evaluate(keyCode: Key.f20, flags: []) == .accepted("F20"))
        #expect(ShortcutRules.evaluate(keyCode: Key.f5, flags: [.function]) == .accepted("F5"))
        #expect(ShortcutRules.evaluate(keyCode: Key.f5, flags: [.shift]) == .accepted("Shift+F5"))
    }

    @Test func escapeAndBareDeleteCancel() {
        #expect(ShortcutRules.evaluate(keyCode: Key.escape, flags: []) == .cancelled)
        #expect(ShortcutRules.evaluate(keyCode: Key.escape, flags: [.command]) == .cancelled)
        #expect(ShortcutRules.evaluate(keyCode: Key.delete, flags: []) == .cancelled)
        #expect(ShortcutRules.evaluate(keyCode: Key.forwardDelete, flags: []) == .cancelled)
        #expect(ShortcutRules.evaluate(keyCode: Key.delete, flags: [.command]) == .accepted("Command+Delete"))
    }

    @Test func shortcutWithoutCommandOptionOrControlIsRefused() {
        let cases: [(UInt16, NSEvent.ModifierFlags)] = [
            (Key.v, []), (Key.v, [.shift]), (Key.space, []), (Key.tab, []), (Key.returnKey, [.shift]),
        ]
        for (code, flags) in cases {
            #expect(ShortcutRules.evaluate(keyCode: code, flags: flags) == .refused(.needsModifier))
        }
        #expect(ShortcutRules.Refusal.needsModifier.message.contains(appText("F1 a F20", "F1 to F20")))
    }

    @Test func reservedSystemShortcutsAreRefused() {
        let reserved: [(UInt16, NSEvent.ModifierFlags)] = [
            (Key.space, [.command]), (Key.space, [.control]), (Key.tab, [.command]),
            (Key.q, [.command]), (Key.w, [.command]), (Key.h, [.command]), (Key.m, [.command]),
            (Key.three, [.command, .shift]), (Key.four, [.command, .shift]), (Key.five, [.command, .shift]),
            (Key.q, [.control, .command]),
        ]
        for (code, flags) in reserved {
            #expect(ShortcutRules.evaluate(keyCode: code, flags: flags) == .refused(.reserved), "\(code) \(flags)")
        }
        #expect(ShortcutRules.Refusal.reserved.message.contains(appText("reservado", "reserves")))
        // Only the exact combination is reserved.
        #expect(ShortcutRules.evaluate(keyCode: Key.space, flags: [.command, .shift]) == .accepted("Shift+Command+Space"))
        #expect(ShortcutRules.evaluate(keyCode: Key.q, flags: [.option]) == .accepted("Option+Q"))
        #expect(ShortcutRules.evaluate(keyCode: Key.space, flags: [.option]) == .accepted("Option+Space"))
    }

    @Test func keysTheRegistrationCannotUseAreRefused() {
        for code in [Key.forwardDelete, Key.pageUp, Key.minus] {
            #expect(ShortcutRules.evaluate(keyCode: code, flags: [.command]) == .refused(.unsupportedKey))
        }
        #expect(ShortcutRules.evaluate(keyCode: 0x7F, flags: [.command]) == .refused(.unsupportedKey))
    }

    @Test func everyAcceptedShortcutRegisters() throws {
        #expect(ShortcutRules.keys.count > 60)
        let order: [NSEvent.ModifierFlags] = [.control, .option, .shift, .command]
        var accepted = 0
        for mask in 0..<16 {
            var flags: NSEvent.ModifierFlags = []
            for (index, flag) in order.enumerated() where mask & (1 << index) != 0 { flags.insert(flag) }
            for (code, token) in ShortcutRules.keys {
                switch ShortcutRules.evaluate(keyCode: code, flags: flags) {
                case let .accepted(value):
                    // `ShellModel.applyShortcut` spells the value with `GlobalShortcut.spelling` first.
                    do { _ = try GlobalShortcut.Combination(GlobalShortcut.spelling(value)); accepted += 1 }
                    catch { Issue.record("\(value) was accepted but does not register: \(error)") }
                case .refused(.needsModifier), .refused(.reserved), .cancelled: break
                case let other: Issue.record("\(token) with \(mask): \(other)")
                }
            }
        }
        #expect(accepted > 600)
        for invalid in ["Shift+V", "V", "Shift+Space", "F21"] {
            #expect(throws: GlobalShortcut.ShortcutError.self) { try GlobalShortcut.Combination(invalid) }
        }
        for value in ["F5", "f20", "Shift+F13"] { _ = try GlobalShortcut.Combination(value) }
    }

    @Test func longModifierChainsNowRecord() {
        #expect(ShortcutRules.evaluate(keyCode: Key.v, flags: [.command, .option, .control, .shift])
            == .accepted("Control+Option+Shift+Command+V"))
        #expect(ShortcutRules.evaluate(keyCode: Key.space, flags: [.option, .control, .shift])
            == .accepted("Control+Option+Shift+Space"))
    }

    @Test func voiceOverSpeaksTheShortcutInWords() {
        #expect(ShortcutStrings.idleLabel(current: "Option+Space") == appText("Atalho atual: Option Espaço", "Current shortcut: Option Space"))
        #expect(ShortcutRules.spoken("Command+Shift+V") == "Command Shift V")
        #expect(ShortcutRules.spoken("Ctrl+Opt+F5") == "Control Option F5")
        #expect(ShortcutRules.spoken("function+ctrl") == "Fn Control")
        #expect(ShortcutStrings.idleHint == appText("Clique para gravar um novo", "Click to record a new one"))
        #expect(ShortcutStrings.recordingLabel == appText("Gravando atalho", "Recording shortcut", chinese: "正在录制快捷键"))
    }
}

/// Everything the recorder touches, recorded in order.
@MainActor
private final class Harness {
    var log: [String] = []
    var spoken: [String] = []
    var applied: [String] = []
    var failure: (any Error)?
    var resumeFails = false
    /// What the system-wide watch calls when a key goes down anywhere.
    var keySeen: (@MainActor () -> Void)?
    private(set) var recorder: ShortcutRecorder!

    init(delay: Duration = .zero, fn: FnKeyUsage = .nothing) {
        recorder = ShortcutRecorder(commitDelay: delay,
            suspend: { [weak self] in self?.log.append("suspend") },
            resume: { [weak self] in
                self?.log.append("resume")
                if self?.resumeFails == true { throw GlobalShortcut.ShortcutError.unavailable }
            },
            apply: { [weak self] value in
                self?.log.append("apply")
                if let failure = self?.failure { throw failure }
                self?.applied.append(value)
            },
            announce: { [weak self] in self?.spoken.append($0) }, fnUsage: { fn },
            watchKeys: { [weak self] in self?.keySeen = $0; return nil })
    }

    /// Sends each modifier state in turn, as holding and releasing keys does.
    func hold(_ states: [NSEvent.ModifierFlags]) throws {
        for flags in states { _ = recorder.consume(try flagsChanged(Key.controlKey, flags)) }
    }
}

@Suite("AppShell shortcut recorder")
@MainActor
struct AppShellShortcutRecorderTests {
    init() { _ = NSApplication.shared }

    @Test func modifierThenKeyAppliesAfterReleasingTheGlobalShortcut() async throws {
        let h = Harness()
        h.recorder.start(window: nil, held: [])
        #expect(h.recorder.phase == .recording)
        #expect(h.recorder.consume(try flagsChanged(Key.optionKey, [.option])))
        #expect(h.recorder.consume(try keyDown(Key.space, [.option])))
        #expect(h.recorder.phase == .captured("Option+Space"))
        await h.recorder.settle()
        #expect(h.applied == ["Option+Space"])
        // The hot key is back before the new value is registered, so a failure keeps the old one alive.
        #expect(h.log == ["suspend", "resume", "apply"])
        #expect(h.recorder.phase == .idle)
        #expect(h.recorder.warning == nil)
        #expect(h.spoken == [appText("Gravando atalho", "Recording shortcut", chinese: "正在录制快捷键")])
    }

    @Test func functionKeyAloneCompletesTheRecording() async throws {
        let h = Harness()
        h.recorder.start(window: nil, held: [])
        #expect(h.recorder.consume(try keyDown(Key.f5, [.function])))
        await h.recorder.settle()
        #expect(h.applied == ["F5"])
    }

    @Test func escapeCancelsAndKeepsThePreviousShortcut() throws {
        let h = Harness()
        h.recorder.start(window: nil, held: [])
        _ = h.recorder.consume(try flagsChanged(Key.commandKey, [.command]))
        #expect(h.recorder.consume(try keyDown(Key.escape, [.command])))
        #expect(h.recorder.phase == .idle)
        #expect(h.applied.isEmpty)
        #expect(h.log == ["suspend", "resume"])
        #expect(h.recorder.liveKeys.isEmpty && h.recorder.warning == nil)
    }

    @Test func bareDeleteCancelsToo() throws {
        let h = Harness()
        h.recorder.start(window: nil, held: [])
        _ = h.recorder.consume(try keyDown(Key.delete))
        #expect(h.recorder.phase == .idle && h.applied.isEmpty)
        #expect(h.log == ["suspend", "resume"])
    }

    @Test func refusedShortcutWarnsAndKeepsRecording() async throws {
        let h = Harness()
        h.recorder.start(window: nil, held: [])
        _ = h.recorder.consume(try keyDown(Key.v))
        #expect(h.recorder.warning == ShortcutRules.Refusal.needsModifier.message)
        #expect(h.recorder.phase == .recording)
        _ = h.recorder.consume(try keyDown(Key.space, [.command]))
        #expect(h.recorder.warning == ShortcutRules.Refusal.reserved.message)
        #expect(h.recorder.phase == .recording)
        #expect(h.log == ["suspend"])
        #expect(h.spoken.last == ShortcutRules.Refusal.reserved.message)
        // A good attempt clears the warning and completes.
        _ = h.recorder.consume(try keyDown(Key.v, [.control, .option]))
        #expect(h.recorder.warning == nil)
        await h.recorder.settle()
        #expect(h.applied == ["Control+Option+V"])
    }

    @Test func keyRepeatFromTheButtonThatOpenedTheRecorderIsIgnored() throws {
        let h = Harness()
        h.recorder.start(window: nil, held: [])
        #expect(h.recorder.consume(try keyDown(Key.space, repeated: true)))
        #expect(h.recorder.warning == nil && h.recorder.phase == .recording)
    }

    @Test func bigKeysFollowTheKeysLive() throws {
        let h = Harness(delay: .seconds(60))
        defer { h.recorder.cancel() }
        h.recorder.start(window: nil, held: [])
        #expect(h.recorder.liveKeys.isEmpty)
        _ = h.recorder.consume(try flagsChanged(Key.optionKey, [.option]))
        #expect(h.recorder.liveKeys == ["⌥"])
        _ = h.recorder.consume(try flagsChanged(Key.commandKey, [.option, .command]))
        #expect(h.recorder.liveKeys == ["⌥", "⌘"])
        // Letting go keeps the chord on screen until the last key is up or another one joins.
        _ = h.recorder.consume(try flagsChanged(Key.optionKey, [.command]))
        #expect(h.recorder.liveKeys == ["⌥", "⌘"])
        _ = h.recorder.consume(try flagsChanged(Key.controlKey, [.command, .control]))
        #expect(h.recorder.liveKeys == ["⌃", "⌘"])
        _ = h.recorder.consume(try keyDown(Key.v))
        _ = h.recorder.consume(try flagsChanged(Key.commandKey, []))
        #expect(h.recorder.liveKeys.isEmpty)
        _ = h.recorder.consume(try flagsChanged(Key.controlKey, [.control]))
        _ = h.recorder.consume(try flagsChanged(Key.optionKey, [.control, .option]))
        _ = h.recorder.consume(try keyDown(Key.space, [.control, .option]))
        #expect(h.recorder.liveKeys == ["⌃", "⌥", ShortcutRules.space])
        #expect(h.recorder.pressedKey == "Space")
    }

    @Test(arguments: [NSEvent.ModifierFlags.option, .function])
    func modifierAloneNeverCompletesAShortcut(_ flag: NSEvent.ModifierFlags) throws {
        let h = Harness()
        defer { h.recorder.cancel() }
        h.recorder.start(window: nil, held: [])
        try h.hold([flag])
        #expect(h.recorder.liveKeys == [flag == .function ? "Fn" : "⌥"])
        #expect(h.recorder.phase == .recording && h.recorder.warning == nil)
        try h.hold([[]])
        #expect(h.recorder.phase == .recording && h.recorder.liveKeys.isEmpty)
        #expect(h.recorder.warning == ShortcutRules.Refusal.needsModifier.message)
        #expect(h.recorder.editorWarning != nil)
    }

    @Test func fnAndControlAreRecordedWhenReleased() async throws {
        let h = Harness()
        h.recorder.start(window: nil, held: [])
        try h.hold([[.function], [.function, .control]])
        #expect(h.recorder.liveKeys == ["Fn", "⌃"])
        #expect(h.recorder.phase == .recording)
        try h.hold([[.control], []])
        #expect(h.recorder.phase == .captured("Fn+Control"))
        #expect(h.recorder.liveKeys == ["Fn", "⌃"])
        await h.recorder.settle()
        #expect(h.applied == ["Fn+Control"])
        #expect(h.log == ["suspend", "resume", "apply"])
        #expect(h.recorder.warning == nil && h.recorder.notice == nil)
    }

    @Test func modifiersWithoutFnAreRecordedToo() async throws {
        let h = Harness()
        h.recorder.start(window: nil, held: [])
        try h.hold([[.control], [.control, .option], [.option], []])
        await h.recorder.settle()
        #expect(h.applied == ["Control+Option"])
    }

    @Test func aKeyAfterTheModifiersStillWins() async throws {
        let h = Harness()
        h.recorder.start(window: nil, held: [])
        try h.hold([[.control], [.control, .option]])
        _ = h.recorder.consume(try keyDown(Key.v, [.control, .option]))
        try h.hold([[.control], []])
        await h.recorder.settle()
        #expect(h.applied == ["Control+Option+V"])
    }

    @Test func releasingARefusedChordDoesNotRecordItsModifiers() throws {
        let h = Harness()
        defer { h.recorder.cancel() }
        h.recorder.start(window: nil, held: [])
        try h.hold([[.command], [.command, .shift]])
        _ = h.recorder.consume(try keyDown(Key.three, [.command, .shift]))
        try h.hold([[.shift], []])
        #expect(h.recorder.phase == .recording)
        #expect(h.recorder.warning == ShortcutRules.Refusal.reserved.message)
        try h.hold([[.function], [.function, .control]])
        #expect(h.recorder.warning == nil)
        _ = h.recorder.consume(try keyDown(Key.v, [.function, .control]))
        #expect(h.recorder.warning == ShortcutRules.Refusal.fnNeedsModifiers.message)
    }

    @Test func aChordRightAfterARefusedKeyIsRecorded() throws {
        let h = Harness(delay: .seconds(60))
        defer { h.recorder.cancel() }
        h.recorder.start(window: nil, held: [])
        _ = h.recorder.consume(try keyDown(Key.v))
        #expect(h.recorder.warning == ShortcutRules.Refusal.needsModifier.message)
        try h.hold([[.function], [.function, .control], []])
        #expect(h.recorder.phase == .captured("Fn+Control"))
    }

    /// ⌘⇧4 is taken by macOS before the app sees the 4.
    @Test func aKeyConsumedElsewhereDoesNotLeaveItsModifiersAsAShortcut() throws {
        let h = Harness(delay: .seconds(60))
        defer { h.recorder.cancel() }
        h.recorder.start(window: nil, held: [])
        try h.hold([[.command], [.command, .shift]])
        h.keySeen?()
        try h.hold([[.shift], []])
        #expect(h.recorder.phase == .recording && h.recorder.liveKeys.isEmpty)
        #expect(h.recorder.warning == ShortcutRules.Refusal.takenElsewhere.message)
        h.keySeen?()   // Plain typing elsewhere does not count against the next chord.
        try h.hold([[.control], [.control, .option], []])
        #expect(h.recorder.phase == .captured("Control+Option"))
    }

    @Test func missingInputMonitoringGetsItsOwnMessage() async throws {
        let h = Harness()
        h.failure = GlobalShortcut.ShortcutError.needsInputMonitoring
        h.recorder.start(window: nil, held: [])
        try h.hold([[.function], [.function, .control], []])
        await h.recorder.settle()
        #expect(h.recorder.warning == ShortcutRules.Refusal.needsInputMonitoring.message)
    }

    /// VoiceOver presses the button with ⌃⌥Espaço, so those keys are still down when recording starts.
    @Test func modifiersHeldWhenRecordingStartsAreIgnored() throws {
        let h = Harness()
        defer { h.recorder.cancel() }
        h.recorder.start(window: nil, held: [.control, .option, .shift])
        try h.hold([[.control, .option], [.option], []])
        #expect(h.recorder.phase == .recording && h.recorder.warning == nil)
        try h.hold([[.control], [.control, .option], []])
        #expect(h.recorder.phase == .captured("Control+Option"))
    }

    @Test func fnShortcutWarnsWhenTheSystemUsesTheKey() async throws {
        let h = Harness(fn: .emoji)
        h.recorder.start(window: nil, held: [])
        try h.hold([[.function], [.function, .control], []])
        await h.recorder.settle()
        let notice = try #require(h.recorder.notice)
        #expect(notice.contains(appText("emojis", "emoji")) && notice.contains(appText("Ajustes do Sistema › Teclado", "System Settings › Keyboard")))
        #expect(h.spoken.last == notice)
        h.recorder.refreshNotice(for: "Option+Space")
        #expect(h.recorder.notice == nil)
        h.recorder.refreshNotice(for: "Fn+Control")
        #expect(h.recorder.notice == notice)
    }

    @Test func failedApplyShowsInUseAndRestoredTheOldShortcutFirst() async throws {
        let h = Harness()
        h.failure = GlobalShortcut.ShortcutError.unavailable
        h.recorder.start(window: nil, held: [])
        _ = h.recorder.consume(try keyDown(Key.v, [.control, .option]))
        await h.recorder.settle()
        #expect(h.recorder.warning == appText("Esse atalho já está em uso por outro app", "Another app is already using that shortcut"))
        #expect(h.log == ["suspend", "resume", "apply"])
        #expect(h.recorder.phase == .idle)
        #expect(h.spoken.last == appText("Esse atalho já está em uso por outro app", "Another app is already using that shortcut"))
    }

    @Test func otherApplyFailuresGetTheirOwnMessage() async throws {
        let h = Harness()
        h.failure = CancellationError()
        h.recorder.start(window: nil, held: [])
        _ = h.recorder.consume(try keyDown(Key.v, [.command, .option]))
        await h.recorder.settle()
        #expect(h.recorder.warning == ShortcutRules.Refusal.saveFailed.message)
    }

    @Test func lostPreviousShortcutIsReportedOnCancel() throws {
        let h = Harness()
        h.resumeFails = true
        h.recorder.start(window: nil, held: [])
        h.recorder.cancel()
        #expect(h.recorder.warning == ShortcutRules.Refusal.previousLost.message)
        #expect(h.recorder.phase == .idle)
    }

    /// The note: a refused chord belongs to the attempt. Cancelling after it hides the warning
    /// (`editorWarning`), so VoiceOver must not hear the refusal a second time either.
    @Test func cancelAfterARefusalDoesNotRepeatTheHiddenWarning() throws {
        let h = Harness()
        h.recorder.start(window: nil, held: [])
        _ = h.recorder.consume(try keyDown(Key.v))
        #expect(h.spoken == [appText("Gravando atalho", "Recording shortcut", chinese: "正在录制快捷键"), ShortcutRules.Refusal.needsModifier.message])
        h.recorder.cancel()
        #expect(h.recorder.phase == .idle)
        #expect(h.recorder.editorWarning == nil)
        #expect(h.recorder.warning == nil)
        #expect(h.spoken == [appText("Gravando atalho", "Recording shortcut", chinese: "正在录制快捷键"), ShortcutRules.Refusal.needsModifier.message])
    }

    /// A warning that outlives the attempt is still announced once on cancel, even after a refusal.
    @Test func cancelAfterARefusalStillAnnouncesALostShortcut() throws {
        let h = Harness()
        h.resumeFails = true
        h.recorder.start(window: nil, held: [])
        _ = h.recorder.consume(try keyDown(Key.space, [.command]))
        h.recorder.cancel()
        #expect(h.recorder.editorWarning == ShortcutRules.Refusal.previousLost.message)
        #expect(h.spoken == [appText("Gravando atalho", "Recording shortcut", chinese: "正在录制快捷键"), ShortcutRules.Refusal.reserved.message,
                             ShortcutRules.Refusal.previousLost.message])
    }

    @Test func cancelWhileIdleDoesNothingAndStartTwiceSuspendsOnce() {
        let h = Harness()
        h.recorder.cancel()
        #expect(h.log.isEmpty)
        h.recorder.start(window: nil, held: [])
        h.recorder.start(window: nil, held: [])
        h.recorder.cancel()
        #expect(h.log == ["suspend", "resume"])
    }

    @Test func cancelDuringTheConfirmationPauseDropsTheCapture() async throws {
        let h = Harness(delay: .seconds(60))
        h.recorder.start(window: nil, held: [])
        _ = h.recorder.consume(try keyDown(Key.v, [.command, .option]))
        #expect(h.recorder.phase == .captured("Option+Command+V"))
        h.recorder.cancel()
        #expect(h.recorder.phase == .idle && h.applied.isEmpty)
        #expect(h.log == ["suspend", "resume"])
    }

    @Test func closingTheWindowMidRecordingGivesTheShortcutBack() async throws {
        let h = Harness()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 80, height: 60),
                              styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        h.recorder.start(window: window, held: [])
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
        await pollWhile(every: .milliseconds(1)) { h.recorder.isRecording }
        #expect(h.recorder.phase == .idle)
        #expect(h.log == ["suspend", "resume"])
    }

    @Test func losingKeyWindowStatusAlsoCancels() async throws {
        let h = Harness()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 80, height: 60),
                              styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        h.recorder.start(window: window, held: [])
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        await pollWhile(every: .milliseconds(1)) { h.recorder.isRecording }
        #expect(h.log == ["suspend", "resume"])
    }

    @Test func releasingTheRecorderMidRecordingGivesTheShortcutBack() {
        final class Count { var resumed = 0 }
        let count = Count()
        var recorder: ShortcutRecorder? = ShortcutRecorder(
            suspend: {}, resume: { count.resumed += 1 }, apply: { _ in }, announce: { _ in })
        recorder?.start(window: nil, held: [])
        recorder = nil
        #expect(count.resumed == 1)
    }
}

@Suite("AppShell global shortcut suspension", .serialized, .tags(.requiresAqua),
       .enabled(if: aquaSessionAvailable, "Run via VersaillesTestHost in Aqua."), .enabled(if: TestEnvironment.realDesktop, TestEnvironment.realDesktopOnly))
@MainActor
struct AppShellGlobalShortcutSuspensionTests {
    init() { _ = NSApplication.shared }

    private func wired(_ shortcut: GlobalShortcut, apply: @escaping @MainActor (String) async throws -> Void = { _ in })
        -> ShortcutRecorder {
        ShortcutRecorder(commitDelay: .zero, suspend: { shortcut.suspend() }, resume: { try shortcut.resume() },
                         apply: apply, announce: { _ in })
    }

    @Test func hotKeyIsReleasedWhileRecordingAndBackAfterCancel() throws {
        let global = GlobalShortcut {}
        let other = GlobalShortcut {}
        defer { global.unregister(); other.unregister() }
        let combo = "Ctrl+Opt+Cmd+J"
        try global.register(combo)
        // Exclusive registration: while `global` holds it, nobody else can.
        #expect(throws: GlobalShortcut.ShortcutError.self) { try other.register(combo) }

        let recorder = wired(global)
        recorder.start(window: nil, held: [])
        #expect(global.isSuspended && global.value == combo)
        try other.register(combo)
        other.unregister()

        recorder.cancel()
        #expect(!global.isSuspended && global.value == combo)
        #expect(throws: GlobalShortcut.ShortcutError.self) { try other.register(combo) }
    }

    @Test func hotKeyReturnsAfterAnAcceptedRecordingToo() async throws {
        let global = GlobalShortcut {}
        let other = GlobalShortcut {}
        defer { global.unregister(); other.unregister() }
        try global.register("Ctrl+Opt+Cmd+J")
        var seenSuspended: [Bool] = []
        let recorder = wired(global) { _ in seenSuspended.append(global.isSuspended) }
        recorder.start(window: nil, held: [])
        _ = recorder.consume(try keyDown(0x26, [.control, .option, .command]))
        await recorder.settle()
        // apply runs after the old shortcut is back, so a clash keeps the old one.
        #expect(seenSuspended == [false])
        #expect(throws: GlobalShortcut.ShortcutError.self) { try other.register("Ctrl+Opt+Cmd+J") }
    }

    @Test func registrationAttemptDuringRecordingWaitsForResume() throws {
        let global = GlobalShortcut {}
        let other = GlobalShortcut {}
        defer { global.unregister(); other.unregister() }
        try global.register("Ctrl+Opt+Cmd+J")
        global.suspend()
        try global.register("Ctrl+Opt+Cmd+K")
        #expect(global.isSuspended && global.value == "Ctrl+Opt+Cmd+K")
        try other.register("Ctrl+Opt+Cmd+K")
        other.unregister()
        try global.resume()
        #expect(global.value == "Ctrl+Opt+Cmd+K" && !global.isSuspended)
        #expect(throws: GlobalShortcut.ShortcutError.self) { try other.register("Ctrl+Opt+Cmd+K") }
    }

    @Test func resumeFailsCleanlyWhenAnotherHolderTookTheKey() throws {
        let global = GlobalShortcut {}
        let other = GlobalShortcut {}
        defer { global.unregister(); other.unregister() }
        try global.register("Ctrl+Opt+Cmd+J")
        global.suspend()
        try other.register("Ctrl+Opt+Cmd+J")
        #expect(throws: GlobalShortcut.ShortcutError.self) { try global.resume() }
        #expect(global.value == nil && !global.isSuspended)
    }

    @Test func unregisterWhileSuspendedForgetsTheValue() throws {
        let global = GlobalShortcut {}
        defer { global.unregister() }
        try global.register("Ctrl+Opt+Cmd+J")
        global.suspend()
        global.unregister()
        #expect(global.value == nil && !global.isSuspended)
        try global.resume()
        #expect(global.value == nil)
    }

    @Test func suspendWithoutARegistrationIsHarmless() throws {
        let global = GlobalShortcut {}
        defer { global.unregister() }
        global.suspend()
        #expect(!global.isSuspended)
        try global.resume()
    }

    @Test func clashWithAnotherAppShowsTheInUseWarning() async throws {
        let global = GlobalShortcut {}
        let neighbour = GlobalShortcut {}
        defer { global.unregister(); neighbour.unregister() }
        try global.register("Ctrl+Opt+Cmd+J")
        try neighbour.register("Ctrl+Opt+Cmd+K")
        // `ShellModel.applyShortcut` spells long modifier chains with the flow's short aliases first.
        let recorder = wired(global) { value in try global.register(GlobalShortcut.spelling(value)) }
        recorder.start(window: nil, held: [])
        _ = recorder.consume(try keyDown(0x28, [.control, .option, .command]))   // K
        await recorder.settle()
        #expect(recorder.warning == appText("Esse atalho já está em uso por outro app", "Another app is already using that shortcut"))
        #expect(global.value == "Ctrl+Opt+Cmd+J" && !global.isSuspended)
    }

    @Test func functionKeyRegistersWithoutModifiers() throws {
        let global = GlobalShortcut {}
        defer { global.unregister() }
        try global.register("F19")
        #expect(global.value == "F19")
        try global.register("Shift+F19")
        #expect(global.value == "Shift+F19")
    }

    @Test func realLocalMonitorCapturesEventsSentToTheApp() async throws {
        let global = GlobalShortcut {}
        defer { global.unregister() }
        try global.register("Ctrl+Opt+Cmd+J")
        var applied: [String] = []
        let recorder = wired(global) { applied.append($0) }
        recorder.start(window: nil, held: [])
        NSApp.sendEvent(try keyDown(0x26, [.control, .option, .command]))
        #expect(recorder.phase == .captured("Control+Option+Command+J"))
        await recorder.settle()
        #expect(applied == ["Control+Option+Command+J"])
        // The monitor is gone: later events are not consumed.
        NSApp.sendEvent(try keyDown(Key.escape))
        #expect(recorder.phase == .idle)
    }

    @Test func modifierChordRegistersSuspendsAndReplacesAHotKey() throws {
        let global = GlobalShortcut {}
        let other = GlobalShortcut {}
        defer { global.unregister(); other.unregister() }
        try global.register("Ctrl+Opt+Cmd+J")
        try global.register("Fn+Control")
        #expect(global.value == "Fn+Control" && global.isObservingModifiers)
        try other.register("Ctrl+Opt+Cmd+J")   // the hot key was released
        other.unregister()
        global.suspend()
        #expect(global.isSuspended && !global.isObservingModifiers && global.value == "Fn+Control")
        try global.resume()
        #expect(global.isObservingModifiers)
        try global.register("Ctrl+Opt+Cmd+J")
        #expect(!global.isObservingModifiers)
        try global.register("Fn+Control")
        global.unregister()
        #expect(global.value == nil && !global.isObservingModifiers)
    }

    @Test func modifierMonitorIgnoresTheAgentAndOtherInput() throws {
        var signals: [ModifierChord.Signal] = []
        // Without the system's tap: the keys and clicks of somebody using this Mac would come in between.
        var held: NSEvent.ModifierFlags = []
        let monitor = ModifierChordMonitor(target: [.function, .control], systemModifiers: { held },
                                           pressedMouseButtons: { 0 }) { signals.append($0) }
        func send(_ type: CGEventType, _ code: CGKeyCode, _ flags: CGEventFlags, agent: Bool = false) throws {
            let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true))
            event.type = type
            event.flags = flags
            if agent { event.setIntegerValueField(.eventSourceUserData, value: CGInputMapping.defaultAgentEventTag) }
            if type == .flagsChanged { held = NSEvent.ModifierFlags(rawValue: UInt(flags.rawValue)) }
            monitor.receive(type, event)
        }
        func tap(agent: Bool = false, typing: Bool? = nil) throws {
            try send(.flagsChanged, Key.fnKey, .maskSecondaryFn, agent: agent)
            try send(.flagsChanged, Key.controlKey, [.maskSecondaryFn, .maskControl], agent: agent)
            if let typing { try send(.keyDown, Key.v, [.maskSecondaryFn, .maskControl], agent: typing) }
            try send(.flagsChanged, Key.fnKey, .maskControl, agent: agent)
            try send(.flagsChanged, Key.controlKey, [], agent: agent)
        }
        try tap()
        #expect(signals == [.pressed, .fired])
        signals = []
        try tap(agent: true)
        #expect(signals.isEmpty)
        // The agent typing a long text must not block the person from stopping it.
        try tap(typing: true)
        #expect(signals == [.pressed, .fired])
        signals = []
        try tap(typing: false)
        #expect(signals == [.pressed, .cancelled])
    }
}
