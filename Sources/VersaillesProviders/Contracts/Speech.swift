import Foundation
import VersaillesCore

/// A live speech-to-text session receiving audio chunks and emitting transcript updates.
public protocol SpeechToTextSession: Sendable {
    /// Partial and final transcript updates.
    ///
    /// This is the single session-owned stream: every access returns the same stream, so consumers
    /// should subscribe once rather than create competing iterators. The stream stays open across
    /// utterances; `finishInput()` ends only the current utterance, while `cancel()` finishes it.
    var transcripts: AsyncThrowingStream<Transcript, Error> { get }
    /// Appends one chunk of audio input.
    func append(_ chunk: AudioChunk) async throws
    /// Marks the end of user input for the current utterance.
    ///
    /// Final updates for that utterance are emitted on `transcripts`, but the stream remains open so
    /// a subsequent `append` can start the next utterance.
    func finishInput() async throws
    /// Cancels recognition and releases session resources.
    func cancel() async
    /// Whether this session says where the person paused (`Transcript.endsSegment`). One that does not can only be judged
    /// by how long its words stay the same.
    var marksPauses: Bool { get }
}

extension SpeechToTextSession {
    public var marksPauses: Bool { false }
}

/// A provider of speech-to-text sessions.
public protocol SpeechToTextProvider: Provider {
    /// Returns BCP-47 locales supported by the provider.
    func supportedLocales() async -> [String]
    /// Creates a recognition session for a locale and input format.
    func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession
}

/// A recognizer that can get ready while the person is still pressing the shortcut or speaking,
/// so the first audio does not wait for model loading. Best effort: never throws, safe to call
/// repeatedly and concurrently with `makeSession`.
public protocol SpeechPrewarming: SpeechToTextProvider {
    func prepareForListening(locale: String) async
}

/// A provider that synthesizes speech audio from text.
public protocol TextToSpeechProvider: Provider {
    /// Streams synthesized audio chunks for text, optionally selecting a voice.
    func synthesize(_ text: String, voice: String?, locale: String) -> AsyncThrowingStream<AudioChunk, Error>
}

/// An utterance whose text can grow while earlier audio is already playing.
public protocol IncrementalSpeechProvider: TextToSpeechProvider {
    func synthesize(_ pieces: AsyncThrowingStream<String, Error>, voice: String?) -> AsyncThrowingStream<AudioChunk, Error>
}
