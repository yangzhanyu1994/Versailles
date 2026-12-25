import AppKit
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit
import VersaillesCore
import VersaillesPlatform

/// A ScreenCaptureKit-backed implementation of the portable screen source contract.
///
/// Display geometry is emitted in global points with a top-left origin. `CaptureConfiguration.maxDimension`
/// is interpreted as an output pixel budget, and `ScreenFrame.scale` is the effective pixels-per-point
/// scale of the encoded image after that budget is applied.
public final class ScreenCaptureKitSource: ScreenSource, @unchecked Sendable {
    private struct State {
        var activity: CaptureActivity = .active
        var sessions: [UUID: ScreenStreamSession] = [:]
    }

    private let state = MacLockedState(State())
    private let ids = ScreenFrameIDAllocator()
    private let oneShotProcessor: ScreenFrameProcessor
    /// What a picture on its own is taken with. Streams make their own.
    private struct OneShot {
        var display: SCDisplay
        var filter: SCContentFilter
    }
    private let oneShots: KeptCaptureFilter<OneShot>

    public init() {
        self.oneShotProcessor = ScreenFrameProcessor(ids: ids)
        oneShots = KeptCaptureFilter(surroundings: CaptureSurroundings.now) { request in
            let content = try await Self.shareableContent()
            let display = try Self.selectDisplay(from: content, requested: request.display)
            let (filter, leftOut) = Self.makeContentFilter(
                display: display, content: content, excludeOwnWindows: request.excludeOwnWindows)
            let windows = content.windows.filter { $0.owningApplication.map { leftOut.contains($0.processID) } ?? false }
            return .init(filter: OneShot(display: display, filter: filter), windows: Set(windows.map(\.windowID)), processes: leftOut)
        }
    }

    public var isCaptureAllowed: Bool { CGPreflightScreenCaptureAccess() }

    public func prepareCapture(_ config: CaptureConfiguration) async {
        guard isCaptureAllowed else { return }
        await oneShots.renewIfNeeded(for: Self.request(config))
    }

    private static func request(_ config: CaptureConfiguration) -> CaptureFilterRequest {
        CaptureFilterRequest(display: config.display, excludeOwnWindows: config.excludeOwnWindows)
    }

    public func displays() async throws -> [DisplayInfo] {
        let content = try await Self.shareableContent()
        let mainDisplayID = CGMainDisplayID()
        return content.displays.compactMap { display in
            guard let frame = displayFrameInPoints(for: display) else { return nil }
            let filter = SCContentFilter(display: display, excludingWindows: [])
            return DisplayInfo(
                id: DisplayID(rawValue: display.displayID),
                frame: frame,
                scale: nativeScale(for: filter),
                isMain: display.displayID == mainDisplayID
            )
        }.sorted { lhs, rhs in
            if lhs.isMain != rhs.isMain { return lhs.isMain && !rhs.isMain }
            return lhs.id.rawValue < rhs.id.rawValue
        }
    }

    public func capture(_ config: CaptureConfiguration) async throws -> ScreenFrame {
        try validate(config)
        guard CGPreflightScreenCaptureAccess() else { throw VersaillesError.permissionDenied(.screenRecording) }
        return try await oneShots.capture(Self.request(config)) { try await capture(config, with: $0) }
    }

    private func capture(_ config: CaptureConfiguration, with shot: OneShot) async throws -> ScreenFrame {
        let (display, filter) = (shot.display, shot.filter)
        guard let frameInPoints = displayFrameInPoints(for: display) else {
            throw VersaillesError.unsupported("The selected display has invalid geometry")
        }
        guard let outputSize = outputSize(for: display, filter: filter, maxDimension: config.maxDimension) else {
            throw VersaillesError.invalidInput("CaptureConfiguration.maxDimension must produce a positive output size")
        }

        let configuration = streamConfiguration(
            outputSize: outputSize,
            fps: fpsValue(for: currentActivity(), config: config),
            showsCursor: config.showsCursor
        )
        let image = try await captureImage(contentFilter: filter, configuration: configuration)
        return try oneShotProcessor.makeOneShotFrame(
            image: image,
            display: DisplayID(rawValue: display.displayID),
            frameInPoints: frameInPoints,
            format: config.format,
            maxDimension: config.maxDimension
        )
    }

    public func frames(_ config: CaptureConfiguration) -> AsyncThrowingStream<ScreenFrame, Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(8)) { continuation in
            let emitter = ScreenStreamEmitter(continuation: continuation)
            let sessionBox = MacLockedState<ScreenStreamSession?>(nil)

            let startupTask = Task {
                do {
                    let session = try await self.makeStreamSession(config: config, emitter: emitter)
                    sessionBox.withValue { $0 = session }
                    self.register(session)

                    if Task.isCancelled {
                        await session.stop()
                        self.unregisterSession(session.id)
                        return
                    }

                    do {
                        try await session.start(activity: self.currentActivity())
                    } catch {
                        self.unregisterSession(session.id)
                        await session.stop()
                        throw error
                    }
                } catch is CancellationError {
                    emitter.finish()
                } catch {
                    emitter.finish(throwing: error)
                }
            }

            continuation.onTermination = { _ in
                startupTask.cancel()
                Task {
                    if let session = sessionBox.read({ $0 }) {
                        let id = session.id
                        await session.stop()
                        self.unregisterSession(id)
                    } else {
                        emitter.finish()
                    }
                }
            }
        }
    }

    public func setActivity(_ level: CaptureActivity) async {
        let sessions = state.withValue { value -> [ScreenStreamSession] in
            value.activity = level
            return Array(value.sessions.values)
        }
        for session in sessions {
            await session.updateActivity(level)
        }
    }

    private func currentActivity() -> CaptureActivity {
        state.read { $0.activity }
    }

    var testingActiveSessionCount: Int {
        state.read { $0.sessions.count }
    }

    private func register(_ session: ScreenStreamSession) {
        state.withValue { $0.sessions[session.id] = session }
    }

    private func unregisterSession(_ id: UUID) {
        state.withValue { _ = $0.sessions.removeValue(forKey: id) }
    }

    private func makeStreamSession(
        config: CaptureConfiguration,
        emitter: ScreenStreamEmitter
    ) async throws -> ScreenStreamSession {
        try validate(config)
        let content = try await Self.shareableContent()
        let display = try Self.selectDisplay(from: content, requested: config.display)
        guard let frameInPoints = displayFrameInPoints(for: display) else {
            throw VersaillesError.unsupported("The selected display has invalid geometry")
        }
        let (filter, leftOut) = Self.makeContentFilter(
            display: display, content: content, excludeOwnWindows: config.excludeOwnWindows)
        guard let outputSize = outputSize(for: display, filter: filter, maxDimension: config.maxDimension) else {
            throw VersaillesError.invalidInput("CaptureConfiguration.maxDimension must produce a positive output size")
        }

        return ScreenStreamSession(
            filter: filter,
            outputSize: outputSize,
            config: config,
            display: DisplayID(rawValue: display.displayID),
            frameInPoints: frameInPoints,
            processor: ScreenFrameProcessor(ids: ids),
            emitter: emitter,
            showsPasswordManager: { PasswordManagerWindows.areOnScreen(besides: leftOut) }
        )
    }

    private static func shareableContent() async throws -> SCShareableContent {
        guard CGPreflightScreenCaptureAccess() else {
            throw VersaillesError.permissionDenied(.screenRecording)
        }
        do {
            return try await SCShareableContent.current
        } catch {
            throw ScreenCaptureErrorMapper.map(error)
        }
    }

    private func validate(_ config: CaptureConfiguration) throws {
        guard config.maxDimension > 0 else {
            throw VersaillesError.invalidInput("CaptureConfiguration.maxDimension must be greater than zero")
        }
        guard config.idleFPS.isFinite, config.idleFPS >= 0 else {
            throw VersaillesError.invalidInput("CaptureConfiguration.idleFPS must be finite and non-negative")
        }
        guard config.activeFPS.isFinite, config.activeFPS > 0 else {
            throw VersaillesError.invalidInput("CaptureConfiguration.activeFPS must be finite and greater than zero")
        }
        guard config.changeThreshold.isFinite,
              config.changeThreshold >= 0,
              config.changeThreshold <= 1 else {
            throw VersaillesError.invalidInput("CaptureConfiguration.changeThreshold must be between 0 and 1")
        }
        if case .jpeg(let quality) = config.format, !quality.isFinite {
            throw VersaillesError.invalidInput("CaptureConfiguration JPEG quality must be finite")
        }
    }

    private static func selectDisplay(from content: SCShareableContent, requested: DisplayID?) throws -> SCDisplay {
        if let requested {
            guard let display = content.displays.first(where: { $0.displayID == requested.rawValue }) else {
                throw VersaillesError.invalidInput("No captured display matches DisplayID \(requested.rawValue)")
            }
            return display
        }
        let mainDisplayID = CGMainDisplayID()
        if let main = content.displays.first(where: { $0.displayID == mainDisplayID }) {
            return main
        }
        guard let first = content.displays.first else {
            throw VersaillesError.unsupported("ScreenCaptureKit reported no capturable displays")
        }
        return first
    }

    /// The whole display without the windows of `CaptureExclusion`, and the processes left out.
    private static func makeContentFilter(
        display: SCDisplay,
        content: SCShareableContent,
        excludeOwnWindows: Bool
    ) -> (filter: SCContentFilter, leftOut: Set<pid_t>) {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownBundleID = Bundle.main.bundleIdentifier
        // An application listed only as the owner of a window counts too.
        var leftOut: [pid_t: SCRunningApplication] = [:]
        for application in content.applications + content.windows.compactMap(\.owningApplication)
        where CaptureExclusion.leavesOut(
            processID: application.processID, bundleIdentifier: application.bundleIdentifier,
            name: application.applicationName, ownProcessID: ownPID, ownBundleIdentifier: ownBundleID,
            excludeOwnWindows: excludeOwnWindows
        ) {
            leftOut[application.processID] = application
        }
        guard !leftOut.isEmpty else { return (SCContentFilter(display: display, excludingWindows: []), []) }
        let filter = SCContentFilter(display: display, excludingApplications: Array(leftOut.values), exceptingWindows: [])
        return (filter, Set(leftOut.keys))
    }

    private func outputSize(
        for display: SCDisplay,
        filter: SCContentFilter,
        maxDimension: Int
    ) -> (width: Int, height: Int)? {
        ScreenImageProcessing.outputSize(
            pointWidth: Double(display.width),
            pointHeight: Double(display.height),
            nativeScale: nativeScale(for: filter),
            maxDimension: maxDimension
        )
    }

    private func nativeScale(for filter: SCContentFilter) -> Double {
        let scale = Double(SCShareableContent.info(for: filter).pointPixelScale)
        guard scale.isFinite, scale > 0 else { return 1.0 }
        return scale
    }

    private func displayFrameInPoints(for display: SCDisplay) -> Rect? {
        ScreenCoordinateConverter.displayRect(
            cgBounds: CGDisplayBounds(display.displayID),
            screenCaptureKitFrame: display.frame,
            widthPoints: display.width,
            heightPoints: display.height
        )
    }

    private func fpsValue(for activity: CaptureActivity, config: CaptureConfiguration) -> Double {
        switch activity {
        case .active:
            return config.activeFPS
        case .idle:
            // ScreenCaptureKit has no zero-FPS interval. A non-positive idle rate means the
            // minimum practical refresh: one frame every five seconds.
            return config.idleFPS > 0 ? config.idleFPS : 0.2
        }
    }

    private func streamConfiguration(
        outputSize: (width: Int, height: Int),
        fps: Double,
        showsCursor: Bool
    ) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.width = outputSize.width
        configuration.height = outputSize.height
        configuration.minimumFrameInterval = minimumFrameInterval(fps: fps)
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.showsCursor = showsCursor
        configuration.scalesToFit = true
        configuration.preservesAspectRatio = true
        configuration.queueDepth = 4
        // Screenshots are pictures only. Leaving audio on makes ScreenCaptureKit open a device clock.
        configuration.capturesAudio = false
        return configuration
    }

    private func minimumFrameInterval(fps: Double) -> CMTime {
        let clamped = min(240.0, max(0.2, fps))
        return CMTime(value: 1_000, timescale: CMTimeScale((clamped * 1_000).rounded()))
    }

    private func captureImage(contentFilter: SCContentFilter, configuration: SCStreamConfiguration) async throws -> CGImage {
        try await withCheckedThrowingContinuation { continuation in
            SCScreenshotManager.captureImage(contentFilter: contentFilter, configuration: configuration) { image, error in
                if let error {
                    continuation.resume(throwing: ScreenCaptureErrorMapper.map(error))
                } else if let image {
                    continuation.resume(returning: image)
                } else {
                    continuation.resume(throwing: VersaillesError.unsupported("SCScreenshotManager returned neither an image nor an error"))
                }
            }
        }
    }
}

/// The filter of a stream is fixed when it starts: a password manager opened later is not in it.
enum PasswordManagerWindows {
    /// Whether one is on the screen now, of a process not in `leftOut`. Names and owners need no permission.
    static func areOnScreen(besides leftOut: Set<pid_t>) -> Bool {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return true }
        var owners: [pid_t: String] = [:]
        for window in windows {
            guard let owner = (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value else { continue }
            owners[owner] = window[kCGWindowOwnerName as String] as? String ?? ""
        }
        return owners.contains { owner, name in
            !leftOut.contains(owner) && KnownApplications.isPasswordManager(
                NSRunningApplication(processIdentifier: owner)?.bundleIdentifier, name: name)
        }
    }
}

/// A finish-once box around a throwing stream continuation.
final class ScreenStreamEmitter: @unchecked Sendable {
    private let continuation: AsyncThrowingStream<ScreenFrame, Error>.Continuation
    private let finished = MacLockedState(false)
    private let startupFailure = MacLockedState<VersaillesError?>(nil)

    init(continuation: AsyncThrowingStream<ScreenFrame, Error>.Continuation) {
        self.continuation = continuation
    }

    func yield(_ frame: ScreenFrame) {
        guard !finished.read({ $0 }) else { return }
        continuation.yield(frame)
    }

    /// Records a startup failure so a later clean `stop()` cannot swallow it (finish is once-only).
    func recordStartupFailure(_ error: VersaillesError) {
        startupFailure.withValue { value in
            if value == nil { value = error }
        }
    }

    /// Finishes the stream for a stop: with the recorded startup failure when there is one,
    /// otherwise cleanly.
    func finishForStop() {
        if let failure = startupFailure.read({ $0 }) {
            finish(throwing: failure)
        } else {
            finish()
        }
    }

    func finish(throwing error: (any Error)? = nil) {
        let shouldFinish = finished.withValue { value -> Bool in
            guard !value else { return false }
            value = true
            return true
        }
        guard shouldFinish else { return }
        if let error {
            continuation.finish(throwing: error)
        } else {
            continuation.finish()
        }
    }
}

/// Receives compressed ScreenCaptureKit sample callbacks and emits portable frames.
final class ScreenStreamOutputHandler: NSObject, SCStreamOutput, @unchecked Sendable {
    private let processor: ScreenFrameProcessor
    private let display: DisplayID
    private let frameInPoints: Rect
    private let format: CaptureFormat
    private let changeThreshold: Double
    private let emitter: ScreenStreamEmitter
    private let showsPasswordManager: @Sendable () -> Bool

    init(
        processor: ScreenFrameProcessor,
        display: DisplayID,
        frameInPoints: Rect,
        format: CaptureFormat,
        changeThreshold: Double,
        emitter: ScreenStreamEmitter,
        showsPasswordManager: @escaping @Sendable () -> Bool = { false }
    ) {
        self.processor = processor
        self.display = display
        self.frameInPoints = frameInPoints
        self.format = format
        self.changeThreshold = changeThreshold
        self.emitter = emitter
        self.showsPasswordManager = showsPasswordManager
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen else { return }
        do {
            if let frame = try processor.makeStreamFrame(
                sampleBuffer: sampleBuffer,
                display: display,
                frameInPoints: frameInPoints,
                format: format,
                changeThreshold: changeThreshold
            ) {
                // The stream ends with an error, so that its last frame is not used either; the next picture is taken
                // on its own, with a filter made at that moment.
                guard !showsPasswordManager() else {
                    emitter.finish(throwing: VersaillesError.unsupported("A password manager opened during the capture"))
                    return
                }
                emitter.yield(frame)
            }
        } catch {
            emitter.finish(throwing: error)
        }
    }
}

/// Owns one SCStream and synchronizes cancellation, activity changes and delegate errors.
final class ScreenStreamSession: NSObject, SCStreamDelegate, @unchecked Sendable {
    struct State {
        var stream: SCStream?
        var output: ScreenStreamOutputHandler?
        var startInProgress = false
        var started = false
        var stopped = false
        var stopRequested = false
        var requestedActivity: CaptureActivity?
        var startWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]

        /// Marks a stop. While a start is in flight the caller must wait for it (`waitForStart`);
        /// otherwise the session is stopped now and its stream/output are handed over.
        mutating func requestStop() -> StopAction {
            guard !stopped else { return .none }
            stopRequested = true
            if startInProgress {
                return .waitForStart
            }
            stopped = true
            started = false
            let stream = self.stream
            let output = self.output
            self.stream = nil
            self.output = nil
            return .stop(stream, output)
        }

        /// Finishes a successful start. Returns activity requested *after* the caller read the
        /// desired activity (which must still be applied) and resumes start waiters. Activity
        /// equal to the applied one is consumed; newer activity is never discarded here.
        mutating func completeStart(appliedActivity: CaptureActivity) -> (pendingActivity: CaptureActivity?, waiters: [CheckedContinuation<Void, Never>]) {
            startInProgress = false
            started = !(stopRequested || stopped)
            let pendingActivity = requestedActivity != nil && requestedActivity != appliedActivity ? requestedActivity : nil
            if requestedActivity == appliedActivity {
                requestedActivity = nil
            }
            let waiters = Array(startWaiters.values)
            startWaiters.removeAll()
            return (pendingActivity, waiters)
        }

        /// Clears the pending activity only if it is still the one that was just applied.
        mutating func clearRequestedActivity(ifCurrent activity: CaptureActivity) {
            if requestedActivity == activity {
                requestedActivity = nil
            }
        }
    }

    enum StopAction {
        case none
        case waitForStart
        case stop(SCStream?, ScreenStreamOutputHandler?)
    }

    let id = UUID()

    private let filter: SCContentFilter
    private let outputSize: (width: Int, height: Int)
    private let config: CaptureConfiguration
    private let display: DisplayID
    private let frameInPoints: Rect
    private let processor: ScreenFrameProcessor
    private let emitter: ScreenStreamEmitter
    private let showsPasswordManager: @Sendable () -> Bool
    private let state = MacLockedState(State())
    private let sampleQueue: DispatchQueue

    init(
        filter: SCContentFilter,
        outputSize: (width: Int, height: Int),
        config: CaptureConfiguration,
        display: DisplayID,
        frameInPoints: Rect,
        processor: ScreenFrameProcessor,
        emitter: ScreenStreamEmitter,
        showsPasswordManager: @escaping @Sendable () -> Bool = { false }
    ) {
        self.filter = filter
        self.outputSize = outputSize
        self.config = config
        self.display = display
        self.frameInPoints = frameInPoints
        self.processor = processor
        self.emitter = emitter
        self.showsPasswordManager = showsPasswordManager
        self.sampleQueue = DispatchQueue(label: "versailles.screen.\(UUID().uuidString)")
    }

    func start(activity: CaptureActivity) async throws {
        let stream = SCStream(
            filter: filter,
            configuration: configuration(for: activity),
            delegate: self
        )
        let output = ScreenStreamOutputHandler(
            processor: processor,
            display: display,
            frameInPoints: frameInPoints,
            format: config.format,
            changeThreshold: config.changeThreshold,
            emitter: emitter,
            showsPasswordManager: showsPasswordManager
        )

        let canStart = state.withValue { value -> Bool in
            guard !value.stopped,
                  !value.stopRequested,
                  !value.startInProgress,
                  !value.started else {
                return false
            }
            value.stream = stream
            value.output = output
            value.startInProgress = true
            value.requestedActivity = activity
            return true
        }
        guard canStart else {
            throw CancellationError()
        }

        do {
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: sampleQueue)
        } catch {
            let mapped = ScreenCaptureErrorMapper.map(error)
            clearFailedStart(stream: stream, error: mapped, isCancellation: error is CancellationError)
            throw mapped
        }

        do {
            try await Self.startCapture(stream)
        } catch {
            let mapped = ScreenCaptureErrorMapper.map(error)
            clearFailedStart(stream: stream, error: mapped, isCancellation: error is CancellationError)
            throw mapped
        }

        let desiredActivity = state.read { $0.requestedActivity ?? activity }
        let stopRequestedBeforeConfiguration = state.read { $0.stopRequested || $0.stopped }
        if !stopRequestedBeforeConfiguration, desiredActivity != activity {
            try? await stream.updateConfiguration(configuration(for: desiredActivity))
        }

        let completion = state.withValue { value -> (pendingActivity: CaptureActivity?, waiters: [CheckedContinuation<Void, Never>], started: Bool) in
            let result = value.completeStart(appliedActivity: desiredActivity)
            return (result.pendingActivity, result.waiters, value.started)
        }
        for waiter in completion.waiters {
            waiter.resume()
        }
        // Activity requested between reading `desiredActivity` and completing the start was
        // not applied yet; apply it now instead of losing it.
        if let pendingActivity = completion.pendingActivity, completion.started {
            try? await stream.updateConfiguration(configuration(for: pendingActivity))
            state.withValue { value in
                value.clearRequestedActivity(ifCurrent: pendingActivity)
            }
        }
    }

    func updateActivity(_ activity: CaptureActivity) async {
        let stream = state.withValue { value -> SCStream? in
            value.requestedActivity = activity
            guard value.started,
                  !value.stopped,
                  !value.stopRequested else {
                return nil
            }
            return value.stream
        }
        guard let stream else { return }
        try? await stream.updateConfiguration(configuration(for: activity))
        state.withValue { value in
            value.clearRequestedActivity(ifCurrent: activity)
        }
    }

    func stop() async {
        while true {
            let action = state.withValue { value -> StopAction in
                value.requestStop()
            }

            switch action {
            case .none:
                emitter.finishForStop()
                return
            case .waitForStart:
                await waitForStartCompletion()
            case .stop(let stream, let output):
                if let stream, let output {
                    try? stream.removeStreamOutput(output, type: .screen)
                }
                if let stream {
                    try? await Self.stopCapture(stream)
                }
                emitter.finishForStop()
                return
            }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        let result = state.withValue { value -> (output: ScreenStreamOutputHandler?, waiters: [CheckedContinuation<Void, Never>]) in
            value.startInProgress = false
            value.started = false
            value.stopped = true
            value.stopRequested = true
            value.stream = nil
            let output = value.output
            value.output = nil
            let waiters = Array(value.startWaiters.values)
            value.startWaiters.removeAll()
            return (output, waiters)
        }
        if let output = result.output {
            try? stream.removeStreamOutput(output, type: .screen)
        }
        for waiter in result.waiters {
            waiter.resume()
        }
        emitter.finish(throwing: ScreenCaptureErrorMapper.map(error))
    }

    private func clearFailedStart(stream: SCStream, error: VersaillesError, isCancellation: Bool) {
        // A failed startup must surface to the consumer as a stream error, not a clean end:
        // record it on the emitter before any stop() can finish the stream cleanly.
        // Cancellation is not a failure; the consumer observes a clean end.
        if !isCancellation {
            emitter.recordStartupFailure(error)
        }
        let result = state.withValue { value -> (output: ScreenStreamOutputHandler?, waiters: [CheckedContinuation<Void, Never>]) in
            value.startInProgress = false
            value.started = false
            value.stream = nil
            let output = value.output
            value.output = nil
            let waiters = Array(value.startWaiters.values)
            value.startWaiters.removeAll()
            return (output, waiters)
        }
        if let output = result.output {
            try? stream.removeStreamOutput(output, type: .screen)
        }
        for waiter in result.waiters {
            waiter.resume()
        }
    }

    private func waitForStartCompletion() async {
        let id = UUID()
        await withCheckedContinuation { continuation in
            let shouldWait = state.withValue { value -> Bool in
                guard value.startInProgress else { return false }
                value.startWaiters[id] = continuation
                return true
            }
            if !shouldWait {
                continuation.resume()
            }
        }
    }

    private func configuration(for activity: CaptureActivity) -> SCStreamConfiguration {
        let fps: Double
        switch activity {
        case .active:
            fps = config.activeFPS
        case .idle:
            fps = config.idleFPS > 0 ? config.idleFPS : 0.2
        }

        let configuration = SCStreamConfiguration()
        configuration.width = outputSize.width
        configuration.height = outputSize.height
        configuration.minimumFrameInterval = CMTime(
            value: 1_000,
            timescale: CMTimeScale((min(240.0, max(0.2, fps)) * 1_000).rounded())
        )
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.showsCursor = config.showsCursor
        configuration.scalesToFit = true
        configuration.preservesAspectRatio = true
        configuration.queueDepth = 4
        configuration.capturesAudio = false
        return configuration
    }

    private static func startCapture(_ stream: SCStream) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            stream.startCapture { error in
                if let error {
                    continuation.resume(throwing: ScreenCaptureErrorMapper.map(error))
                } else {
                    continuation.resume()
                }
            }
        }
    }

    private static func stopCapture(_ stream: SCStream) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            stream.stopCapture { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }
}
