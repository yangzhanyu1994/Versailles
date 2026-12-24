import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

/// Field report, 21/12/2026: a tap on the shortcut during a request was logged as
/// `interrupted source=escapeKey`. The shortcut is its own source, in the event and in the pill.
@Suite("Interrupt from the shortcut", .serialized)
struct ShortcutInterruptTests {
    @Test("The shortcut pressed during a turn is reported as the shortcut, not as Escape")
    func theShortcutIsItsOwnInterruptSource() async {
        let router = FakeTurnRouter { _, _ in .local(steps: [LoopTestFixtures.step(.wait(milliseconds: 20))]) }
        let overlay = FakeOverlay()
        let eventBus = EventBus()
        let coordinator = SessionCoordinator(
            dependencies: SessionCoordinator.Dependencies(
                router: router,
                gate: FakeStepGate(),
                executor: FakeStepExecutor(stepDelay: .seconds(60)),
                observer: FakeObserver(),
                voice: FakeVoiceIO(),
                overlay: overlay,
                journal: ActionJournal(),
                eventBus: eventBus
            ),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(80)),
            timeSource: ManualTimeSource().source
        )
        let collector = await EventCollector(bus: eventBus)

        await coordinator.handleTranscript(LoopTestFixtures.transcript("devagar"))
        #expect(await waitUntil { await coordinator.state == .acting })

        await coordinator.interrupt(source: .shortcut)
        // The collector appends after the interrupt returns; the pause after it gives a duplicate time to show.
        #expect(await waitUntil { await !collector.interrupts().isEmpty })
        try? await Task.sleep(for: .milliseconds(50))

        #expect(await collector.interrupts() == [.shortcut])
        #expect(overlay.recordedStates().contains(OverlayStateRecord(state: .interrupted, detail: appText("Interrompido (atalho)", "Interrupted (shortcut)", chinese: "已中断（快捷键）"))))
        #expect(!overlay.recordedStates().contains { $0.detail == appText("Interrompido (Esc×2)", "Interrupted (Esc×2)", chinese: "已中断（连按两次 Esc）") })
        await collector.stop()
        await coordinator.stop()
    }
}
