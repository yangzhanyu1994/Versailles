import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// Deterministic manual clock for invocation state machine tests (no real sleeps).
private final class ManualInvocationClock: InvocationClock, @unchecked Sendable {
    private let lock = NSLock()
    private var currentInstant: ContinuousClock.Instant

    init(start: ContinuousClock.Instant = ContinuousClock.now) {
        self.currentInstant = start
    }

    var now: ContinuousClock.Instant {
        lock.lock()
        defer { lock.unlock() }
        return currentInstant
    }

    func advance(by duration: Duration) {
        lock.lock()
        currentInstant = currentInstant.advanced(by: duration)
        lock.unlock()
    }
}

@Suite("InvocationSession state machine")
struct InvocationSessionTests {

    // MARK: - Opening modes

    @Test("Unified mode opens in ready, starts mic, announces ready, and arms 10s timeout")
    func unifiedStart() {
        let clock = ManualInvocationClock()
        let start = clock.now
        var session = InvocationSession(configuration: InvocationConfiguration(mode: .unified), clock: clock)

        #expect(session.state == .idle)
        let effects = session.start()

        #expect(session.state == .ready)
        #expect(session.isMicrophoneOpen)
        #expect(session.timeoutDeadline == start.advanced(by: .seconds(10)))
        #expect(session.remainingTimeout == .seconds(10))
        #expect(effects == [
            .openMicrophone,
            .announce(appText("Pronto. Fale ou digite.", "Ready. Speak or type.", chinese: "已就绪，请说话或输入文字。")),
        ])
    }

    @Test("Calling start twice is idempotent")
    func startIsIdempotent() {
        let clock = ManualInvocationClock()
        var session = InvocationSession(configuration: InvocationConfiguration(mode: .unified), clock: clock)

        _ = session.start()
        let secondEffects = session.start()

        #expect(secondEffects.isEmpty)
        #expect(session.state == .ready)
    }

    @Test("Events before start are ignored")
    func eventsBeforeStartAreIgnored() {
        let clock = ManualInvocationClock()
        var session = InvocationSession(clock: clock)

        #expect(session.handle(.userSpeechStarted).isEmpty)
        #expect(session.handle(.endpointReached).isEmpty)
        #expect(session.handle(.keyPressed).isEmpty)
        #expect(session.handle(.textChanged("abc")).isEmpty)
        #expect(session.handle(.submitPressed).isEmpty)
        #expect(session.handle(.escapePressed).isEmpty)
        #expect(session.handle(.shortcutPressed).isEmpty)
        #expect(session.handle(.timeoutElapsed).isEmpty)
        #expect(session.handle(.submissionFinished).isEmpty)
        #expect(session.checkTimeout().isEmpty)
        #expect(session.state == .idle)
        #expect(session.remainingTimeout == nil)
    }

    @Test("Voice skipped in onboarding opens directly in text without requesting microphone")
    func voiceSkippedStartsInText() {
        let clock = ManualInvocationClock()
        var session = InvocationSession(
            configuration: InvocationConfiguration(mode: .unified, voiceSkippedInOnboarding: true),
            clock: clock
        )

        let effects = session.start()

        #expect(session.state == .text)
        #expect(!session.isMicrophoneOpen)
        #expect(!effects.contains(.openMicrophone))
        #expect(effects == [.announce(appText("Pronto. Digite.", "Ready. Type.", chinese: "已就绪，请输入文字。"))])
    }

    @Test("textOnly mode never requests the microphone and ignores speech events")
    func textOnlyNeverOpensMicrophone() {
        let clock = ManualInvocationClock()
        var session = InvocationSession(
            configuration: InvocationConfiguration(mode: .textOnly, voiceSkippedInOnboarding: false),
            clock: clock
        )

        let startEffects = session.start()
        #expect(session.state == .text)
        #expect(!session.isMicrophoneOpen)
        #expect(!startEffects.contains(.openMicrophone))
        #expect(startEffects == [.announce(appText("Pronto. Digite.", "Ready. Type.", chinese: "已就绪，请输入文字。"))])

        #expect(session.handle(.userSpeechStarted).isEmpty)
        #expect(session.handle(.endpointReached).isEmpty)
        #expect(session.state == .text)
        #expect(!session.isMicrophoneOpen)
    }

    @Test("voiceOnly mode opens microphone and ignores typing events")
    func voiceOnlyIgnoresTyping() {
        let clock = ManualInvocationClock()
        var session = InvocationSession(
            configuration: InvocationConfiguration(mode: .voiceOnly),
            clock: clock
        )

        let startEffects = session.start()
        #expect(session.state == .ready)
        #expect(session.isMicrophoneOpen)
        #expect(startEffects == [
            .openMicrophone,
            .announce(appText("Pronto. Fale.", "Ready. Speak.", chinese: "已就绪，请说话。")),
        ])

        #expect(session.handle(.keyPressed).isEmpty)
        #expect(session.handle(.textChanged("abc")).isEmpty)
        #expect(session.handle(.submitPressed).isEmpty)
        #expect(session.state == .ready)
        #expect(session.isMicrophoneOpen)

        #expect(session.handle(.userSpeechStarted).isEmpty)
        #expect(session.state == .voice)
        #expect(session.handle(.keyPressed).isEmpty)
        #expect(session.state == .voice)
        #expect(session.isMicrophoneOpen)
    }

    @Test("voiceOnly with voice skipped in onboarding falls back to text without mic")
    func voiceOnlyWithVoiceSkippedFallsBackToText() {
        let clock = ManualInvocationClock()
        var session = InvocationSession(
            configuration: InvocationConfiguration(mode: .voiceOnly, voiceSkippedInOnboarding: true),
            clock: clock
        )

        let effects = session.start()

        #expect(session.state == .text)
        #expect(!session.isMicrophoneOpen)
        #expect(!effects.contains(.openMicrophone))
        #expect(effects == [.announce(appText("Pronto. Digite.", "Ready. Type.", chinese: "已就绪，请输入文字。"))])
    }

    // MARK: - Voice flow

    @Test("userSpeechStarted moves ready to voice and disarms idle timeout; endpointReached submits voice")
    func voiceHappyPath() {
        let clock = ManualInvocationClock()
        var session = InvocationSession(clock: clock)
        _ = session.start()

        let speechEffects = session.handle(.userSpeechStarted)
        #expect(speechEffects.isEmpty)
        #expect(session.state == .voice)
        #expect(session.timeoutDeadline == nil)
        #expect(session.remainingTimeout == nil)

        // Idle timeout does not close an active voice utterance.
        clock.advance(by: .seconds(30))
        #expect(session.checkTimeout().isEmpty)
        #expect(session.handle(.timeoutElapsed).isEmpty)
        #expect(session.state == .voice)

        let endEffects = session.handle(.endpointReached)
        #expect(session.state == .submitting(.voice))
        #expect(!session.isMicrophoneOpen)
        #expect(endEffects == [.closeMicrophone, .submitVoice])

        let finishEffects = session.handle(.submissionFinished)
        #expect(session.state == .closed(.submitted))
        #expect(finishEffects == [.closePanel])
    }

    @Test("endpointReached in ready without confirmed speech is ignored")
    func endpointReachedBeforeUserSpeechStartedIgnored() {
        let clock = ManualInvocationClock()
        var session = InvocationSession(clock: clock)
        _ = session.start()

        #expect(session.handle(.endpointReached).isEmpty)
        #expect(session.state == .ready)
        #expect(session.isMicrophoneOpen)
    }

    @Test("speech set aside goes back to ready with the time that was left, and ends as always")
    func speechSetAsideKeepsTheDeadline() {
        let clock = ManualInvocationClock()
        var session = InvocationSession(clock: clock)
        _ = session.start()
        let deadline = session.timeoutDeadline
        for _ in 0..<2 {
            clock.advance(by: .seconds(4))
            _ = session.handle(.userSpeechStarted)
            #expect(session.handle(.speechSetAside).isEmpty)
            #expect(session.state == .ready && session.isMicrophoneOpen)
            #expect(session.timeoutDeadline == deadline)
        }
        #expect(session.handle(.endpointReached).isEmpty, "the end of what was set aside submits nothing")
        clock.advance(by: .seconds(3))
        _ = session.checkTimeout()
        #expect(session.state == .closed(.timedOut))
    }

    // MARK: - Typing always wins

    @Test("Key press in ready switches to text, discards audio, and closes mic")
    func keyPressInReadySwitchesToText() {
        let clock = ManualInvocationClock()
        var session = InvocationSession(clock: clock)
        _ = session.start()

        let effects = session.handle(.keyPressed)

        #expect(session.state == .text)
        #expect(!session.isMicrophoneOpen)
        #expect(effects == [.discardAudio, .closeMicrophone])
    }

    @Test("Typing during confirmed speech discards audio and switches to text")
    func typingDuringSpeechWins() {
        let clock = ManualInvocationClock()
        var session = InvocationSession(clock: clock)
        _ = session.start()
        _ = session.handle(.userSpeechStarted)
        #expect(session.state == .voice)

        let effects = session.handle(.keyPressed)

        #expect(session.state == .text)
        #expect(!session.isMicrophoneOpen)
        #expect(effects == [.discardAudio, .closeMicrophone])

        // A late endpointReached after typing never submits voice.
        #expect(session.handle(.endpointReached).isEmpty)
        #expect(session.state == .text)
    }

    @Test("Speech arriving after typing is ignored and mic stays closed")
    func speechAfterTypingIgnored() {
        let clock = ManualInvocationClock()
        var session = InvocationSession(clock: clock)
        _ = session.start()
        _ = session.handle(.keyPressed)

        #expect(session.handle(.userSpeechStarted).isEmpty)
        #expect(session.handle(.endpointReached).isEmpty)
        #expect(session.state == .text)
        #expect(!session.isMicrophoneOpen)
    }

    @Test("Initial empty textChanged does not switch out of ready")
    func initialEmptyTextChangedIsNoOp() {
        let clock = ManualInvocationClock()
        var session = InvocationSession(clock: clock)
        _ = session.start()
        let initialDeadline = session.timeoutDeadline

        clock.advance(by: .seconds(3))
        let effects = session.handle(.textChanged(""))

        #expect(effects.isEmpty)
        #expect(session.state == .ready)
        #expect(session.isMicrophoneOpen)
        #expect(session.timeoutDeadline == initialDeadline)
        #expect(session.remainingTimeout == .seconds(7))
    }

    @Test("Non-empty textChanged without keyPressed (paste/IME) switches to text and discards audio")
    func pasteOrIMEWins() {
        let clock = ManualInvocationClock()
        var session = InvocationSession(clock: clock)
        _ = session.start()

        let effects = session.handle(.textChanged("abre o Safari"))

        #expect(session.state == .text)
        #expect(session.draftText == "abre o Safari")
        #expect(!session.isMicrophoneOpen)
        #expect(effects == [.discardAudio, .closeMicrophone])
    }

    @Test("Deleting typed text back to empty stays in text with mic closed")
    func deletingBackToEmptyStaysInText() {
        let clock = ManualInvocationClock()
        var session = InvocationSession(clock: clock)
        _ = session.start()
        _ = session.handle(.textChanged("a"))
        let deleteEffects = session.handle(.textChanged(""))

        #expect(deleteEffects.isEmpty)
        #expect(session.state == .text)
        #expect(!session.isMicrophoneOpen)
        #expect(session.handle(.userSpeechStarted).isEmpty)
        #expect(session.state == .text)
    }

    @Test("Subsequent key presses in text do not repeat discardAudio or closeMicrophone")
    func subsequentTypingNoDuplicateEffects() {
        let clock = ManualInvocationClock()
        var session = InvocationSession(clock: clock)
        _ = session.start()
        _ = session.handle(.keyPressed)

        let secondKey = session.handle(.keyPressed)
        let textUpdate = session.handle(.textChanged("oi"))

        #expect(secondKey.isEmpty)
        #expect(textUpdate.isEmpty)
        #expect(session.state == .text)
    }

    // MARK: - Text submission

    @Test("Enter submits trimmed non-empty text and finishes cleanly")
    func submitTextHappyPath() {
        let clock = ManualInvocationClock()
        var session = InvocationSession(clock: clock)
        _ = session.start()
        _ = session.handle(.textChanged("  abre a Calculadora\n"))

        let submitEffects = session.handle(.submitPressed)
        #expect(session.state == .submitting(.text))
        #expect(session.timeoutDeadline == nil)
        #expect(submitEffects == [.submitText("abre a Calculadora")])

        // Double Enter or stray key/speech/timeout during submit are ignored.
        #expect(session.handle(.submitPressed).isEmpty)
        #expect(session.handle(.keyPressed).isEmpty)
        #expect(session.handle(.textChanged("outro")).isEmpty)
        #expect(session.handle(.userSpeechStarted).isEmpty)
        #expect(session.handle(.endpointReached).isEmpty)
        clock.advance(by: .seconds(30))
        #expect(session.checkTimeout().isEmpty)
        #expect(session.handle(.timeoutElapsed).isEmpty)
        #expect(session.state == .submitting(.text))

        let doneEffects = session.handle(.submissionFinished)
        #expect(session.state == .closed(.submitted))
        #expect(doneEffects == [.closePanel])
    }

    @Test("Enter with empty or whitespace-only text does not submit")
    func emptySubmitIgnored() {
        let clock = ManualInvocationClock()
        var session = InvocationSession(clock: clock)
        _ = session.start()
        _ = session.handle(.textChanged("   \n\t"))

        let effects = session.handle(.submitPressed)
        #expect(effects.isEmpty)
        #expect(session.state == .text)
    }

    @Test("Enter in ready or voice does not submit voice")
    func enterInReadyOrVoiceIgnored() {
        let clock = ManualInvocationClock()
        var session = InvocationSession(clock: clock)
        _ = session.start()

        #expect(session.handle(.submitPressed).isEmpty)
        #expect(session.state == .ready)

        _ = session.handle(.userSpeechStarted)
        #expect(session.handle(.submitPressed).isEmpty)
        #expect(session.state == .voice)
    }

    // MARK: - Race conditions

    @Test("Race: userSpeechStarted and keyPressed at the exact same instant converge to text regardless of order")
    func raceSpeechAndKeySameInstant() {
        // Order A: userSpeechStarted first, then keyPressed at same instant.
        let clockA = ManualInvocationClock()
        var sessionA = InvocationSession(clock: clockA)
        _ = sessionA.start()
        let effectsA = sessionA.handle(.userSpeechStarted) + sessionA.handle(.keyPressed)
        #expect(sessionA.state == .text)
        #expect(!sessionA.isMicrophoneOpen)
        #expect(effectsA == [.discardAudio, .closeMicrophone])

        // Order B: keyPressed first, then userSpeechStarted at same instant.
        let clockB = ManualInvocationClock()
        var sessionB = InvocationSession(clock: clockB)
        _ = sessionB.start()
        let effectsB = sessionB.handle(.keyPressed) + sessionB.handle(.userSpeechStarted)
        #expect(sessionB.state == .text)
        #expect(!sessionB.isMicrophoneOpen)
        #expect(effectsB == [.discardAudio, .closeMicrophone])
    }

    @Test("Race: Escape during text submission cancels submission and closes panel")
    func escapeDuringTextSubmission() {
        let clock = ManualInvocationClock()
        var session = InvocationSession(clock: clock)
        _ = session.start()
        _ = session.handle(.textChanged("envia o e-mail"))
        _ = session.handle(.submitPressed)
        #expect(session.state == .submitting(.text))

        let effects = session.handle(.escapePressed)
        #expect(session.state == .closed(.escaped))
        #expect(effects == [.cancelSubmission, .closePanel])

        // Late submissionFinished is ignored after Escape.
        #expect(session.handle(.submissionFinished).isEmpty)
        #expect(session.state == .closed(.escaped))
    }

    @Test("Race: Escape during voice submission cancels submission, discards audio, and closes panel")
    func escapeDuringVoiceSubmission() {
        let clock = ManualInvocationClock()
        var session = InvocationSession(clock: clock)
        _ = session.start()
        _ = session.handle(.userSpeechStarted)
        _ = session.handle(.endpointReached)
        #expect(session.state == .submitting(.voice))

        let effects = session.handle(.escapePressed)
        #expect(session.state == .closed(.escaped))
        #expect(effects == [.cancelSubmission, .discardAudio, .closePanel])
    }

    @Test("Race: shortcut pressed during speech interrupts, discards audio, closes mic and panel")
    func shortcutDuringSpeech() {
        let clock = ManualInvocationClock()
        var session = InvocationSession(clock: clock)
        _ = session.start()
        _ = session.handle(.userSpeechStarted)
        #expect(session.state == .voice)

        let effects = session.handle(.shortcutPressed)
        #expect(session.state == .closed(.interrupted))
        #expect(!session.isMicrophoneOpen)
        #expect(effects == [.discardAudio, .closeMicrophone, .closePanel])

        // Subsequent events after close are ignored.
        #expect(session.handle(.endpointReached).isEmpty)
        #expect(session.handle(.escapePressed).isEmpty)
        #expect(session.handle(.shortcutPressed).isEmpty)
        #expect(session.state == .closed(.interrupted))
    }

    @Test("Race: shortcut pressed during submission interrupts and cancels submission")
    func shortcutDuringSubmission() {
        let clockText = ManualInvocationClock()
        var textSession = InvocationSession(clock: clockText)
        _ = textSession.start()
        _ = textSession.handle(.textChanged("fecha o Chrome"))
        _ = textSession.handle(.submitPressed)

        let textEffects = textSession.handle(.shortcutPressed)
        #expect(textSession.state == .closed(.interrupted))
        #expect(textEffects == [.cancelSubmission, .closePanel])

        let clockVoice = ManualInvocationClock()
        var voiceSession = InvocationSession(clock: clockVoice)
        _ = voiceSession.start()
        _ = voiceSession.handle(.userSpeechStarted)
        _ = voiceSession.handle(.endpointReached)

        let voiceEffects = voiceSession.handle(.shortcutPressed)
        #expect(voiceSession.state == .closed(.interrupted))
        #expect(voiceEffects == [.cancelSubmission, .discardAudio, .closePanel])
    }

    @Test("Shortcut pressed in ready closes mic and panel; in text closes panel only")
    func shortcutInReadyAndText() {
        let clockReady = ManualInvocationClock()
        var readySession = InvocationSession(clock: clockReady)
        _ = readySession.start()
        let readyEffects = readySession.handle(.shortcutPressed)
        #expect(readySession.state == .closed(.interrupted))
        #expect(!readySession.isMicrophoneOpen)
        #expect(readyEffects == [.discardAudio, .closeMicrophone, .closePanel])

        let clockText = ManualInvocationClock()
        var textSession = InvocationSession(clock: clockText)
        _ = textSession.start()
        _ = textSession.handle(.keyPressed)
        let textEffects = textSession.handle(.shortcutPressed)
        #expect(textSession.state == .closed(.interrupted))
        #expect(textEffects == [.closePanel])
    }

    @Test("Escape in voice discards audio, closes mic, and closes panel")
    func escapeInVoice() {
        let clock = ManualInvocationClock()
        var session = InvocationSession(clock: clock)
        _ = session.start()
        _ = session.handle(.userSpeechStarted)

        let effects = session.handle(.escapePressed)
        #expect(session.state == .closed(.escaped))
        #expect(!session.isMicrophoneOpen)
        #expect(effects == [.discardAudio, .closeMicrophone, .closePanel])
    }

    @Test("Race: first close reason wins between Escape and timeout")
    func raceEscapeAndTimeoutFirstWins() {
        let clockA = ManualInvocationClock()
        var sessionA = InvocationSession(clock: clockA)
        _ = sessionA.start()
        clockA.advance(by: .seconds(10))
        _ = sessionA.handle(.escapePressed)
        #expect(sessionA.handle(.timeoutElapsed).isEmpty)
        #expect(sessionA.state == .closed(.escaped))

        let clockB = ManualInvocationClock()
        var sessionB = InvocationSession(clock: clockB)
        _ = sessionB.start()
        clockB.advance(by: .seconds(10))
        _ = sessionB.handle(.timeoutElapsed)
        #expect(sessionB.handle(.escapePressed).isEmpty)
        #expect(sessionB.state == .closed(.timedOut))
    }

    // MARK: - Escape and timeout

    @Test("Escape in ready discards audio, closes mic, and closes panel")
    func escapeInReady() {
        let clock = ManualInvocationClock()
        var session = InvocationSession(clock: clock)
        _ = session.start()

        let effects = session.handle(.escapePressed)
        #expect(session.state == .closed(.escaped))
        #expect(!session.isMicrophoneOpen)
        #expect(effects == [.discardAudio, .closeMicrophone, .closePanel])
    }

    @Test("Escape in text closes panel without redundant mic effects")
    func escapeInText() {
        let clock = ManualInvocationClock()
        var session = InvocationSession(clock: clock)
        _ = session.start()
        _ = session.handle(.keyPressed)

        let effects = session.handle(.escapePressed)
        #expect(session.state == .closed(.escaped))
        #expect(effects == [.closePanel])
    }

    @Test("Idle timeout closes ready session at 10 seconds, not before")
    func idleTimeoutInReady() {
        let clock = ManualInvocationClock()
        var session = InvocationSession(clock: clock)
        _ = session.start()

        clock.advance(by: .milliseconds(9_999))
        #expect(session.remainingTimeout == .milliseconds(1))
        #expect(session.checkTimeout().isEmpty)
        #expect(session.handle(.timeoutElapsed).isEmpty)
        #expect(session.state == .ready)

        clock.advance(by: .milliseconds(1))
        #expect(session.remainingTimeout == .zero)
        let effects = session.checkTimeout()
        #expect(session.state == .closed(.timedOut))
        #expect(!session.isMicrophoneOpen)
        #expect(session.remainingTimeout == nil)
        #expect(effects == [.discardAudio, .closeMicrophone, .closePanel])
    }

    @Test("Typing resets idle timeout so stale timeoutElapsed is ignored")
    func typingResetsIdleTimeout() {
        let clock = ManualInvocationClock()
        var session = InvocationSession(clock: clock)
        _ = session.start()

        clock.advance(by: .seconds(9))
        _ = session.handle(.keyPressed)

        // Old 10s mark arrives: only 1s since last key press.
        clock.advance(by: .seconds(1))
        #expect(session.handle(.timeoutElapsed).isEmpty)
        #expect(session.state == .text)

        // 9s more (10s total since last key press): closes cleanly.
        clock.advance(by: .seconds(9))
        let effects = session.handle(.timeoutElapsed)
        #expect(session.state == .closed(.timedOut))
        #expect(effects == [.closePanel])
    }

    @Test("Negative idleTimeout is clamped to zero and closes immediately when checked")
    func negativeIdleTimeoutClampedToZero() {
        let clock = ManualInvocationClock()
        var session = InvocationSession(
            configuration: InvocationConfiguration(idleTimeout: .seconds(-5)),
            clock: clock
        )
        _ = session.start()

        #expect(session.remainingTimeout == .zero)
        let effects = session.checkTimeout()
        #expect(session.state == .closed(.timedOut))
        #expect(effects == [.discardAudio, .closeMicrophone, .closePanel])
    }

    // MARK: - A draft is never thrown away by the idle timeout

    @Test("Words in the typing field keep it open however long; erased back to empty, the 10 s count closes it")
    func draftWithWordsNeverTimesOut() {
        let clock = ManualInvocationClock()
        var session = InvocationSession(configuration: InvocationConfiguration(mode: .textOnly), clock: clock)
        _ = session.start()
        _ = session.handle(.keyPressed)
        _ = session.handle(.textChanged("abre o"))

        #expect(session.remainingTimeout == nil)
        clock.advance(by: .seconds(60))
        #expect(session.checkTimeout().isEmpty)
        #expect(session.handle(.timeoutElapsed).isEmpty)
        #expect(session.state == .text)
        #expect(session.draftText == "abre o")

        // Another key with the words still there (an arrow, a modifier) starts no count either.
        _ = session.handle(.keyPressed)
        #expect(session.remainingTimeout == nil)

        // Erased back to empty: the count starts again and closes after 10 s, as before.
        _ = session.handle(.textChanged(""))
        #expect(session.remainingTimeout == .seconds(10))
        clock.advance(by: .milliseconds(9_999))
        #expect(session.checkTimeout().isEmpty)
        clock.advance(by: .milliseconds(1))
        #expect(session.checkTimeout() == [.closePanel])
        #expect(session.state == .closed(.timedOut))
    }

    @Test("A field holding only spaces is empty: it still closes after 10 s")
    func whitespaceOnlyDraftStillTimesOut() {
        let clock = ManualInvocationClock()
        var session = InvocationSession(configuration: InvocationConfiguration(mode: .textOnly), clock: clock)
        _ = session.start()
        _ = session.handle(.textChanged("  \n"))

        #expect(session.remainingTimeout == .seconds(10))
        clock.advance(by: .seconds(10))
        #expect(session.checkTimeout() == [.closePanel])
        #expect(session.state == .closed(.timedOut))
    }

    @Test("Words typed in the unified pill (ready to text) keep it open as well")
    func wordsTypedInTheUnifiedPillKeepItOpen() {
        let clock = ManualInvocationClock()
        var session = InvocationSession(clock: clock)
        _ = session.start()
        _ = session.handle(.textChanged("oi"))

        #expect(session.state == .text)
        #expect(session.remainingTimeout == nil)
        clock.advance(by: .seconds(30))
        #expect(session.checkTimeout().isEmpty)
        #expect(session.state == .text)
    }

    @Test("The @ list: an @ being filtered or an app tag alone in the field keep it open")
    func mentionDraftsNeverTimeOut() {
        let clock = ManualInvocationClock()
        var session = InvocationSession(configuration: InvocationConfiguration(mode: .textOnly), clock: clock)
        _ = session.start()

        // The list is open while the person picks an app: the field holds "@" and the filter.
        _ = session.handle(.textChanged("@Saf"))
        clock.advance(by: .seconds(30))
        #expect(session.checkTimeout().isEmpty)
        #expect(session.state == .text)

        // An app chosen and nothing else: what the field sends is the serialized tag.
        let tagOnly = AppMentionComposer(
            rawText: AppMentionComposer.attachmentString,
            mentions: [MentionedApplication(bundleID: "com.apple.Safari", displayName: "Safari")]
        ).serializedText
        _ = session.handle(.textChanged(tagOnly))
        clock.advance(by: .seconds(30))
        #expect(session.checkTimeout().isEmpty)
        #expect(session.state == .text)
        #expect(session.draftText == tagOnly)
    }

    // MARK: - The empty field waits for whoever is at it

    /// The typing field open and empty, with the keyboard.
    private func fieldWithTheKeyboard(_ clock: ManualInvocationClock) -> InvocationSession {
        var session = InvocationSession(configuration: InvocationConfiguration(mode: .textOnly), clock: clock)
        _ = session.start()
        _ = session.handle(.keyboardFocusChanged(true))
        return session
    }

    @Test("With the keyboard, the empty field is still open after 10 s and closes at 2 minutes, not before")
    func emptyFieldWithTheKeyboardWaitsTwoMinutes() {
        let clock = ManualInvocationClock()
        var session = fieldWithTheKeyboard(clock)

        clock.advance(by: .seconds(10))
        #expect(session.checkTimeout().isEmpty)
        clock.advance(by: .milliseconds(109_999))
        #expect(session.checkTimeout().isEmpty)
        #expect(session.state == .text)
        clock.advance(by: .milliseconds(1))
        #expect(session.checkTimeout() == [.closePanel])
        #expect(session.state == .closed(.timedOut))
    }

    @Test("Words pasted at 90 s are sent as any others")
    func wordsPastedLateAreSent() {
        let clock = ManualInvocationClock()
        var session = fieldWithTheKeyboard(clock)

        clock.advance(by: .seconds(90))
        #expect(session.checkTimeout().isEmpty)
        _ = session.handle(.textChanged("abre o Finder"))
        #expect(session.remainingTimeout == nil)
        clock.advance(by: .seconds(600))
        #expect(session.checkTimeout().isEmpty)
        #expect(session.handle(.submitPressed) == [.submitText("abre o Finder")])
    }

    @Test("Without the keyboard the empty field closes 10 s after losing it, however long it had waited")
    func losingTheKeyboardStartsTheShortWait() {
        let clock = ManualInvocationClock()
        var session = fieldWithTheKeyboard(clock)

        clock.advance(by: .seconds(60))
        #expect(session.handle(.keyboardFocusChanged(false)).isEmpty)
        #expect(session.checkTimeout().isEmpty, "another app for a moment closes nothing at once")
        clock.advance(by: .milliseconds(9_999))
        // Told the same again: the count goes on from the loss.
        _ = session.handle(.keyboardFocusChanged(false))
        #expect(session.checkTimeout().isEmpty)
        clock.advance(by: .milliseconds(1))
        #expect(session.checkTimeout() == [.closePanel])
        #expect(session.state == .closed(.timedOut))
    }

    @Test("The keyboard back in time gives the empty field 2 minutes again")
    func theKeyboardBackCancelsTheShortWait() {
        let clock = ManualInvocationClock()
        var session = fieldWithTheKeyboard(clock)

        _ = session.handle(.keyboardFocusChanged(false))
        clock.advance(by: .seconds(9))
        _ = session.handle(.keyboardFocusChanged(true))
        #expect(session.remainingTimeout == .seconds(120))
        clock.advance(by: .seconds(1))
        #expect(session.checkTimeout().isEmpty)
        #expect(session.state == .text)
    }

    @Test("Words in the field have no deadline, with or without the keyboard; erased, the wait is the one of the moment")
    func aDraftHasNoDeadlineWithoutTheKeyboard() {
        let clock = ManualInvocationClock()
        var session = fieldWithTheKeyboard(clock)

        _ = session.handle(.textChanged("abre"))
        _ = session.handle(.keyboardFocusChanged(false))
        #expect(session.remainingTimeout == nil)
        clock.advance(by: .seconds(600))
        #expect(session.checkTimeout().isEmpty)
        _ = session.handle(.textChanged(""))
        #expect(session.remainingTimeout == .seconds(10))
        _ = session.handle(.keyboardFocusChanged(true))
        #expect(session.remainingTimeout == .seconds(120))
    }

    @Test("An open microphone waits 10 s, with the keyboard or without; typing over it brings the long wait")
    func theOpenMicrophoneKeepsTheShortWait() {
        let clock = ManualInvocationClock()
        var listening = InvocationSession(clock: clock)
        _ = listening.start()
        clock.advance(by: .seconds(4))
        _ = listening.handle(.keyboardFocusChanged(true))
        #expect(listening.remainingTimeout == .seconds(6))

        var typed = listening
        _ = typed.handle(.keyPressed)
        #expect(typed.state == .text && typed.remainingTimeout == .seconds(120))

        clock.advance(by: .seconds(6))
        #expect(listening.checkTimeout() == [.discardAudio, .closeMicrophone, .closePanel])
    }
}
