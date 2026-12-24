import Foundation

/// Configured invocation modality for the global shortcut.
///
/// Issue #9 uses ``unified``; ``voiceOnly`` and ``textOnly`` support issue #10.
public enum InvocationMode: String, CaseIterable, Hashable, Codable, Sendable {
    /// Listen on the microphone and accept typed text simultaneously. Typing always wins.
    case unified
    /// Voice-only invocation; typing inputs are ignored.
    case voiceOnly
    /// Text-only invocation; the microphone is never requested.
    case textOnly
}

/// Input modality that triggered a submission.
public enum InvocationInputKind: String, Hashable, Codable, Sendable {
    case voice
    case text
}

/// Reason why an invocation session reached its terminal closed state.
public enum InvocationCloseReason: String, Hashable, Codable, Sendable {
    /// The user pressed Escape.
    case escaped
    /// No input arrived before the idle timeout elapsed.
    case timedOut
    /// The global shortcut was pressed again to interrupt the invocation.
    case interrupted
    /// Submission completed normally.
    case submitted
}

/// High-level state of one global-shortcut invocation.
public enum InvocationState: Hashable, Sendable {
    /// Created, not yet opened.
    case idle
    /// Open and accepting voice and/or text input.
    case ready
    /// Confirmed user speech is in progress.
    case voice
    /// Typing has taken over, or the session opened directly in text mode.
    case text
    /// A voice or text command has been handed off for execution.
    case submitting(InvocationInputKind)
    /// Terminal state; no further events change state or emit effects.
    case closed(InvocationCloseReason)
}

/// Inputs fed into ``InvocationSession``.
///
/// Intentionally decoupled from `Runtime/Voice`: callers translate `VoiceEvent`
/// (from endpointing) into ``userSpeechStarted`` and ``endpointReached`` without
/// importing voice internals here.
public enum InvocationEvent: Hashable, Sendable {
    /// Confirmed onset of user speech (no payload; timing comes from the injected clock).
    case userSpeechStarted
    /// End of a confirmed user utterance from endpointing.
    case endpointReached
    /// What was being said is not for the assistant: a loudspeaker said it.
    case speechSetAside
    /// A non-Escape, non-Enter key was pressed while the panel has focus.
    case keyPressed
    /// The text field value changed (covers typing, paste, IME composition, and VoiceOver insertion).
    case textChanged(String)
    /// The typing field got the keyboard, or lost it to another window.
    case keyboardFocusChanged(Bool)
    /// The user pressed Enter / Return to submit typed text.
    case submitPressed
    /// The user pressed Escape.
    case escapePressed
    /// The idle timeout timer fired. Validated against the injected clock to ignore stale timers.
    case timeoutElapsed
    /// The global shortcut was pressed again while this invocation is active.
    case shortcutPressed
    /// The downstream submission finished normally.
    case submissionFinished
}

/// Explicit side effects emitted by ``InvocationSession`` for the app shell to execute.
public enum InvocationEffect: Hashable, Sendable {
    case openMicrophone
    case closeMicrophone
    case discardAudio
    case submitText(String)
    case submitVoice
    case cancelSubmission
    case announce(String)
    case closePanel
}

/// Monotonic time source injected into ``InvocationSession`` for deterministic tests.
public protocol InvocationClock: Sendable {
    /// Current monotonic instant.
    var now: ContinuousClock.Instant { get }
}

/// Production clock backed by ``ContinuousClock``.
public struct ContinuousInvocationClock: InvocationClock {
    private let clock = ContinuousClock()

    public init() {}

    public var now: ContinuousClock.Instant {
        clock.now
    }
}

/// Configuration for one ``InvocationSession``.
public struct InvocationConfiguration: Hashable, Sendable {
    /// Default idle timeout from issue #9 (10 seconds without speech or typing).
    public static let defaultIdleTimeout: Duration = .seconds(10)
    /// How long an empty typing field that has the keyboard waits. Whoever dictates with another app talks for longer
    /// than ``defaultIdleTimeout`` before the words are pasted.
    public static let defaultTypingTimeout: Duration = .seconds(120)

    /// Screen-reader announcement strings for opening states.
    public enum Announcements {
        public static let unifiedReady = appText("Pronto. Fale ou digite.", "Ready. Speak or type.", chinese: "已就绪，请说话或输入文字。")
        public static let voiceOnlyReady = appText("Pronto. Fale.", "Ready. Speak.", chinese: "已就绪，请说话。")
        public static let textOnlyReady = appText("Pronto. Digite.", "Ready. Type.", chinese: "已就绪，请输入文字。")
    }

    public var mode: InvocationMode
    public var voiceSkippedInOnboarding: Bool
    public var idleTimeout: Duration
    /// Takes the place of ``idleTimeout`` in ``InvocationState/text`` while the field has the keyboard.
    public var typingTimeout: Duration

    public init(
        mode: InvocationMode = .unified,
        voiceSkippedInOnboarding: Bool = false,
        idleTimeout: Duration = Self.defaultIdleTimeout,
        typingTimeout: Duration = Self.defaultTypingTimeout
    ) {
        self.mode = mode
        self.voiceSkippedInOnboarding = voiceSkippedInOnboarding
        self.idleTimeout = idleTimeout > .zero ? idleTimeout : .zero
        self.typingTimeout = typingTimeout > .zero ? typingTimeout : .zero
    }
}

/// Pure, synchronous state machine for one global-shortcut invocation (issue #9 / #10).
///
/// Key invariants:
/// - **Typing always wins:** in ``InvocationMode/unified``, any key press or text change
///   before submission transitions to ``InvocationState/text``, discards captured audio,
///   and closes the microphone. Late speech events are ignored.
/// - **Voice skipped or text-only:** the microphone is never requested and the session
///   opens directly in ``InvocationState/text``.
/// - **Voice-only:** typing inputs are ignored; speech drives submission.
/// - **Stale-timer safe:** ``InvocationEvent/timeoutElapsed`` and ``checkTimeout()``
///   compare ``InvocationClock/now`` against ``timeoutDeadline``.
/// - **A draft is never timed out:** in ``InvocationState/text`` the idle timeout runs only
///   while the field is empty. Words, an `@` being filtered or an app tag keep the field
///   open until the person sends, erases or dismisses it.
/// - **The empty field waits for whoever is at it:** with the keyboard it waits
///   ``InvocationConfiguration/typingTimeout``; without it, ``InvocationConfiguration/idleTimeout`` from the moment
///   it was lost. An open microphone always has the short one.
/// - **Terminal close:** once in ``InvocationState/closed(_:)``, all events are no-ops.
public struct InvocationSession: Sendable {
    public let configuration: InvocationConfiguration
    public private(set) var state: InvocationState = .idle
    public private(set) var isMicrophoneOpen: Bool = false
    public private(set) var draftText: String = ""
    public private(set) var timeoutDeadline: ContinuousClock.Instant?
    /// Whether the typing field has the keyboard. False until told so: a field that never got it has the short wait.
    public private(set) var hasKeyboardFocus: Bool = false

    /// The one the speech took away.
    private var deadlineBeforeSpeech: ContinuousClock.Instant?

    private let clock: any InvocationClock

    public init(
        configuration: InvocationConfiguration = InvocationConfiguration(),
        clock: any InvocationClock = ContinuousInvocationClock()
    ) {
        self.configuration = configuration
        self.clock = clock
    }

    /// Remaining time until the idle timeout expires, or `nil` when no idle timer is armed.
    public var remainingTimeout: Duration? {
        guard let deadline = timeoutDeadline else { return nil }
        let remaining = clock.now.duration(to: deadline)
        return remaining > .zero ? remaining : .zero
    }

    private var acceptsText: Bool {
        if configuration.mode == .voiceOnly {
            return configuration.voiceSkippedInOnboarding
        }
        return true
    }

    private var opensWithVoice: Bool {
        configuration.mode != .textOnly && !configuration.voiceSkippedInOnboarding
    }

    /// Opens the invocation and returns initial side effects. Idempotent after the first call.
    public mutating func start() -> [InvocationEffect] {
        guard state == .idle else { return [] }
        armIdleTimeout()

        if !opensWithVoice {
            state = .text
            isMicrophoneOpen = false
            return [.announce(InvocationConfiguration.Announcements.textOnlyReady)]
        }

        state = .ready
        isMicrophoneOpen = true
        let announcement = configuration.mode == .voiceOnly
            ? InvocationConfiguration.Announcements.voiceOnlyReady
            : InvocationConfiguration.Announcements.unifiedReady
        return [.openMicrophone, .announce(announcement)]
    }

    /// Checks whether the idle timeout has expired according to the injected clock.
    public mutating func checkTimeout() -> [InvocationEffect] {
        handle(.timeoutElapsed)
    }

    /// Processes one event and returns the explicit side effects to execute.
    public mutating func handle(_ event: InvocationEvent) -> [InvocationEffect] {
        guard state != .idle else { return [] }
        if case .closed = state { return [] }

        switch event {
        case .userSpeechStarted:
            return handleUserSpeechStarted()
        case .endpointReached:
            return handleEndpointReached()
        case .speechSetAside:
            return handleSpeechSetAside()
        case .keyPressed:
            return handleKeyPressed()
        case let .textChanged(newText):
            return handleTextChanged(newText)
        case let .keyboardFocusChanged(focused):
            return handleKeyboardFocusChanged(focused)
        case .submitPressed:
            return handleSubmitPressed()
        case .escapePressed:
            return close(reason: .escaped)
        case .shortcutPressed:
            return close(reason: .interrupted)
        case .timeoutElapsed:
            return handleTimeoutElapsed()
        case .submissionFinished:
            return handleSubmissionFinished()
        }
    }

    // MARK: - Transitions

    private mutating func handleUserSpeechStarted() -> [InvocationEffect] {
        guard state == .ready, isMicrophoneOpen else { return [] }
        state = .voice
        deadlineBeforeSpeech = timeoutDeadline
        timeoutDeadline = nil
        return []
    }

    /// Back to waiting, for as long as was left: a video that goes on talking does not keep the microphone open.
    private mutating func handleSpeechSetAside() -> [InvocationEffect] {
        guard state == .voice, isMicrophoneOpen else { return [] }
        state = .ready
        timeoutDeadline = deadlineBeforeSpeech
        return []
    }

    private mutating func handleEndpointReached() -> [InvocationEffect] {
        guard state == .voice else { return [] }
        state = .submitting(.voice)
        timeoutDeadline = nil
        var effects: [InvocationEffect] = []
        if isMicrophoneOpen {
            isMicrophoneOpen = false
            effects.append(.closeMicrophone)
        }
        effects.append(.submitVoice)
        return effects
    }

    private mutating func handleKeyPressed() -> [InvocationEffect] {
        guard acceptsText else { return [] }
        switch state {
        case .ready, .voice:
            return switchToText()
        case .text:
            armTextIdleTimeout()
            return []
        case .idle, .submitting, .closed:
            return []
        }
    }

    private mutating func handleTextChanged(_ newText: String) -> [InvocationEffect] {
        guard acceptsText else { return [] }
        guard newText != draftText else { return [] }
        switch state {
        case .ready, .voice:
            draftText = newText
            return switchToText()
        case .text:
            draftText = newText
            armTextIdleTimeout()
            return []
        case .idle, .submitting, .closed:
            return []
        }
    }

    /// Remembered in every state, since the unified pill has the keyboard before it is typed into; it moves the
    /// deadline only in the typing field.
    private mutating func handleKeyboardFocusChanged(_ focused: Bool) -> [InvocationEffect] {
        guard focused != hasKeyboardFocus else { return [] }
        hasKeyboardFocus = focused
        if state == .text { armTextIdleTimeout() }
        return []
    }

    private mutating func handleSubmitPressed() -> [InvocationEffect] {
        guard acceptsText, state == .text else { return [] }
        let trimmed = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        state = .submitting(.text)
        timeoutDeadline = nil
        return [.submitText(trimmed)]
    }

    private mutating func handleTimeoutElapsed() -> [InvocationEffect] {
        guard state == .ready || state == .text else { return [] }
        // Closing would throw the draft away: a field with something in it waits for the person.
        if state == .text, draftHasContent { return [] }
        guard let deadline = timeoutDeadline, clock.now >= deadline else { return [] }
        return close(reason: .timedOut)
    }

    private mutating func handleSubmissionFinished() -> [InvocationEffect] {
        guard case .submitting = state else { return [] }
        state = .closed(.submitted)
        timeoutDeadline = nil
        return [.closePanel]
    }

    private mutating func switchToText() -> [InvocationEffect] {
        state = .text
        armTextIdleTimeout()
        guard isMicrophoneOpen else { return [] }
        isMicrophoneOpen = false
        return [.discardAudio, .closeMicrophone]
    }

    private mutating func close(reason: InvocationCloseReason) -> [InvocationEffect] {
        let previousState = state
        state = .closed(reason)
        timeoutDeadline = nil

        var effects: [InvocationEffect] = []
        switch previousState {
        case .ready, .voice, .text:
            if isMicrophoneOpen {
                isMicrophoneOpen = false
                effects.append(.discardAudio)
                effects.append(.closeMicrophone)
            }
        case let .submitting(kind):
            effects.append(.cancelSubmission)
            if kind == .voice {
                effects.append(.discardAudio)
            }
            if isMicrophoneOpen {
                isMicrophoneOpen = false
                effects.append(.closeMicrophone)
            }
        case .idle, .closed:
            return []
        }
        effects.append(.closePanel)
        return effects
    }

    private mutating func armIdleTimeout() {
        timeoutDeadline = clock.now.advanced(by: configuration.idleTimeout)
    }

    /// Whether the typing field holds something the person wrote: words, an `@` being filtered or an app
    /// tag (serialized as "@Name"). Spaces alone do not count.
    private var draftHasContent: Bool {
        !draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The typing field's idle count: armed while the field is empty, off while it holds a draft.
    private mutating func armTextIdleTimeout() {
        if draftHasContent {
            timeoutDeadline = nil
        } else if hasKeyboardFocus {
            timeoutDeadline = clock.now.advanced(by: configuration.typingTimeout)
        } else {
            armIdleTimeout()
        }
    }
}
