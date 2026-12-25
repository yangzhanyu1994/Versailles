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

    @Test func desktopFinderTurnsStillReachThePlanner() async throws {
        let finder = AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 7)
        let desktopIcon = ScreenElement(
            id: ElementID(rawValue: "e1"), role: .image, rawRole: "AXImage",
            title: "Macintosh HD", label: "Macintosh HD",
            frame: Rect(origin: Point(x: 20, y: 20), size: Size(width: 64, height: 64)),
            isEnabled: true, isFocused: false, isSelected: false, actions: ["AXPress"],
            depth: 1, app: finder
        )
        // Closing Settings leaves an empty tree: either Finder's desktop or Versailles itself.
        let snapshots: [AccessibilitySnapshot] = [
            AccessibilitySnapshot(app: finder, windowTitle: nil, elements: [], capturedAt: Date(), truncated: false, focusedElement: nil),
            AccessibilitySnapshot(app: finder, windowTitle: nil, elements: [desktopIcon], capturedAt: Date(), truncated: false, focusedElement: nil),
            AccessibilitySnapshot(app: finder, windowTitle: "Desktop", elements: [desktopIcon, desktopIcon, desktopIcon], capturedAt: Date(), truncated: false, focusedElement: nil),
            AccessibilitySnapshot(app: AppRef(bundleID: "dev.versailles.app", name: "Versailles", pid: 9),
                                  windowTitle: nil, elements: [], capturedAt: Date(), truncated: false, focusedElement: nil),
        ]
        for snapshot in snapshots {
            for words in ["帮我打开谷歌浏览器", "打开桌面右上角的北鱼智控官网"] {
                let generator = FakeGeneratorProvider(
                    fallbackEvents: [
                        .textDelta("open \"Google Chrome\"\ndone\n"),
                        .finished(GenerationUsage(model: "fake", total: .zero)),
                    ]
                )
                var config = FastPathConfig.default
                config.appAliases["谷歌浏览器"] = "Google Chrome"
                let engine = TurnRouterEngine(
                    fastPath: FastPathEngine(config: config), generator: generator, plannerSpeculationEnabled: false)
                let transcript = MiniCPMDesktopTools.addressedTranscript(request: words, locale: "zh-CN")
                let observer = FakeObserver(snapshot: snapshot)
                await observer.setObservation(ObservationUpdate(
                    snapshot: snapshot,
                    image: ImagePayload(data: Data([1]), mimeType: "image/jpeg", pixelWidth: 64, pixelHeight: 64),
                    generation: 1
                ))
                let executor = FakeStepExecutor()
                let coordinator = SessionCoordinator(dependencies: .init(
                    router: FakeTurnRouter { asked, context in
                        try await engine.route(transcript: asked, context: context)
                    },
                    gate: FakeStepGate(), executor: executor, observer: observer,
                    voice: FakeVoiceIO(), overlay: LoopFakeOverlay(), journal: ActionJournal(), eventBus: EventBus()
                ))
                await coordinator.start(monitorVoice: false)
                await coordinator.runTurn(transcript: transcript)
                let openedChrome = await executor.executedSteps.contains { $0.action == .openApplication(name: "Google Chrome") }
                if words.contains("谷歌浏览器") {
                    #expect(openedChrome, "\(words) on \(snapshot.app.name) tree=\(snapshot.elements.count)")
                } else {
                    #expect(!generator.recordedRequests().isEmpty, "\(words) on \(snapshot.app.name) tree=\(snapshot.elements.count)")
                    #expect(await !executor.executedSteps.isEmpty)
                }
                await coordinator.stop()
            }
        }
    }

    @Test func missingSnapshotDoesNotPlanADesktopRequest() async throws {
        let generator = FakeGeneratorProvider(
            fallbackEvents: [
                .textDelta("open \"Google Chrome\"\ndone\n"),
                .finished(GenerationUsage(model: "fake", total: .zero)),
            ]
        )
        let engine = TurnRouterEngine(generator: generator, plannerSpeculationEnabled: false)
        let transcript = MiniCPMDesktopTools.addressedTranscript(request: "打开桌面右上角的北鱼智控官网", locale: "zh-CN")
        let route = try await engine.route(
            transcript: transcript,
            context: RoutingContext(snapshot: nil, sessionOpen: true)
        )
        #expect(generator.recordedRequests().isEmpty)
        if case .planner = route {
            Issue.record("a missing snapshot must not start the planner")
        }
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
