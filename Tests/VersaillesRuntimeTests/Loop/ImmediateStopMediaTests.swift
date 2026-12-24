import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// "para o vídeo" said while a turn runs pauses the media; it is not "para" (stop the assistant). Uses only what
/// existed before, so the same file runs on the code before the fix (the red proof).
@Suite("Immediate stop: a media pause is not the assistant's stop")
struct ImmediateStopMediaTests {
    /// A turn that stays busy in routing until cancelled, then everything after it is ignored.
    static func busyHarness() -> LoopTestHarness {
        let calls = CallCount()
        let router = FakeTurnRouter(routeHandler: { _, _ in
            if calls.next() == 1 {
                while !Task.isCancelled { await Task.yield() }
                throw CancellationError()
            }
            return .ignore
        })
        return LoopTestHarness(router: router)
    }

    static func voiceInterrupted(_ harness: LoopTestHarness) async -> Bool {
        await harness.overlay.states.contains { $0.0 == .interrupted && $0.1 == appText("Interrompido (voz)", "Interrupted (voice)", chinese: "已中断（语音）") }
    }

    static func say(_ text: String, to harness: LoopTestHarness) async {
        let coordinator = harness.coordinator
        let busy = Task { await coordinator.runTurn(transcript: LoopTestFixtures.transcript("faz alguma coisa")) }
        while await harness.router.routedTranscripts.isEmpty { await Task.yield() }
        await coordinator.handleVoiceEvent(.transcript(LoopTestFixtures.transcript(text)))
        await coordinator.interrupt(source: .escapeKey)
        await busy.value
    }

    @Test("'para o vídeo', 'pare o vídeo', 'stop the video' do not interrupt the assistant",
          arguments: ["para o vídeo", "pare o vídeo", "stop the video", "para a música"])
    func mediaPauseIsNoInterrupt(_ text: String) async {
        let harness = Self.busyHarness()
        await Self.say(text, to: harness)
        #expect(await !Self.voiceInterrupted(harness), "\(text)")
    }

    @Test("'para', 'pare', 'stop' alone still interrupt at once", arguments: ["para", "pare", "stop", "para tudo"])
    func bareStopInterrupts(_ text: String) async {
        let harness = Self.busyHarness()
        await Self.say(text, to: harness)
        #expect(await Self.voiceInterrupted(harness), "\(text)")
    }
}

private final class CallCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int { lock.withLock { count += 1; return count } }
}
