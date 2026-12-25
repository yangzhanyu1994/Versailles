import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

@Suite("MiniCPM desktop tool turn", .serialized, .timeLimit(.minutes(2)))
struct MiniCPMDesktopTurnTests {
    @Test func desktopToolRunsALocalActionThroughTheCoordinator() async throws {
        let open = LoopTestFixtures.step(.openApplication(name: "Calculator"), origin: .fastPath)
        let router = FakeTurnRouter { transcript, _ in
            #expect(transcript.origin == .shortcut)
            #expect(transcript.providerID == MiniCPMDesktopTools.providerID)
            return .local(steps: [open])
        }
        let executor = FakeStepExecutor()
        let journal = ActionJournal()
        let coordinator = SessionCoordinator(dependencies: .init(
            router: router, gate: FakeStepGate(), executor: executor, observer: FakeObserver(),
            voice: FakeVoiceIO(), overlay: LoopFakeOverlay(), journal: journal, eventBus: EventBus()
        ))
        await coordinator.start(monitorVoice: false)

        let tools = MiniCPMDesktopToolExecutor { request in
            let transcript = MiniCPMDesktopTools.addressedTranscript(request: request, locale: "zh-CN")
            let before = Set(await journal.entries().map(\.id))
            await coordinator.runTurn(transcript: transcript)
            let added = await journal.entries().filter { !before.contains($0.id) }
            return added.isEmpty ? "none" : "acted"
        }
        let result = await tools.execute(MiniCPMToolCall(
            id: "tc1", name: "perform_desktop_request",
            argumentsJSON: #"{"request":"open Calculator"}"#
        ))
        #expect(result == "acted")
        #expect(await executor.executedSteps.map(\.action) == [.openApplication(name: "Calculator")])
        await coordinator.stop()
    }

    @Test func addressedChineseOpenRequestReachesThePlannerOrALocalStep() async throws {
        let generator = FakeGeneratorProvider(
            fallbackEvents: [
                .textDelta("open Calculator\ndone\n"),
                .finished(GenerationUsage(model: "fake", total: .zero)),
            ]
        )
        let router = TurnRouterEngine(generator: generator, plannerSpeculationEnabled: false)
        let transcript = MiniCPMDesktopTools.addressedTranscript(request: "打开计算器", locale: "zh-CN")
        let route = try await router.route(
            transcript: transcript,
            context: RoutingContext(
                snapshot: LoopTestFixtures.snapshot(),
                screenImage: ImagePayload(data: Data([1]), mimeType: "image/jpeg", pixelWidth: 64, pixelHeight: 64),
                sessionOpen: true
            )
        )
        switch route {
        case .local(let steps, _):
            #expect(!steps.isEmpty)
        case .planner:
            break
        case .decision(let steps, _):
            #expect(!steps.isEmpty)
        default:
            Issue.record("MiniCPM desktop request was not routed to an action: \(route)")
        }
    }

    @Test func realRouterDesktopToolExecutesThePlannedAction() async throws {
        let generator = FakeGeneratorProvider(
            fallbackEvents: [
                .textDelta("open Calculator\ndone\n"),
                .finished(GenerationUsage(model: "fake", total: .zero)),
            ]
        )
        let engine = TurnRouterEngine(generator: generator, plannerSpeculationEnabled: false)
        let router = FakeTurnRouter { transcript, context in
            try await engine.route(transcript: transcript, context: context)
        }
        let executor = FakeStepExecutor()
        let journal = ActionJournal()
        let coordinator = SessionCoordinator(dependencies: .init(
            router: router, gate: FakeStepGate(), executor: executor, observer: FakeObserver(),
            voice: FakeVoiceIO(), overlay: LoopFakeOverlay(), journal: journal, eventBus: EventBus()
        ))
        await coordinator.start(monitorVoice: false)
        let tools = MiniCPMDesktopToolExecutor { request in
            let transcript = MiniCPMDesktopTools.addressedTranscript(request: request, locale: "zh-CN")
            await coordinator.runTurn(transcript: transcript)
            return await executor.executedSteps.isEmpty ? "none" : "acted"
        }
        let result = await tools.execute(MiniCPMToolCall(
            id: "tc2", name: "run_desktop_action",
            argumentsJSON: #"{"request":"打开计算器"}"#
        ))
        #expect(result == "acted")
        #expect(await !executor.executedSteps.isEmpty)
        await coordinator.stop()
    }

    @Test func fastPathReadsCommonMiniCPMDesktopRequests() {
        let engine = FastPathEngine()
        for words in ["打开计算器", "open Calculator", "click the button", "请帮我打开 Safari"] {
            let transcript = MiniCPMDesktopTools.addressedTranscript(request: words, locale: "zh-CN")
            let decision = engine.evaluate(
                transcript: transcript, sessionOpen: true, snapshot: nil, lastActionLine: nil)
            #expect(decision.addressed, "\(words)")
            #expect(decision.route != .ignore, "\(words) route=\(decision.route) stop=\(decision.stop) actions=\(decision.actions.count)")
            #expect(!decision.stop, "\(words)")
        }
    }
}
