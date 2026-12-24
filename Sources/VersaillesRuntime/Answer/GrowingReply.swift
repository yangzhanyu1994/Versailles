import Foundation

/// Only append new, complete sentences from the same sanitized answer. An
/// interrupted or revised answer must not restart a player or repeat its prefix.
struct GrowingReply: Sendable {
    var sent: String
    let input: AsyncThrowingStream<String, Error>.Continuation
    let playback: Task<Void, Never>

    static func settledPrefix(_ visible: String) -> String? {
        guard let end = visible.lastIndex(where: { "。！？!?".contains($0) }) else { return nil }
        return String(visible[...end])
    }

    mutating func extend(_ visible: String) {
        guard visible.hasPrefix(sent) else { cancel(); return }
        let suffix = visible.dropFirst(sent.count)
        guard !suffix.isEmpty else { return }
        input.yield(String(suffix))
        sent = visible
    }

    func finish() async {
        input.finish()
        await withTaskCancellationHandler {
            await playback.value
        } onCancel: {
            playback.cancel()
        }
    }

    func cancel() {
        playback.cancel()
        input.finish(throwing: CancellationError())
    }
}
