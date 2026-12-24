import Testing
@testable import VersaillesRuntime

struct GrowingReplyTests {
    @Test func sanitizedChineseSentences() {
        let partial = AnswerText.visible("先看第一步。下一步", isComplete: false)
        #expect(partial == "先看第一步。")
        #expect(GrowingReply.settledPrefix(partial) == partial)
        #expect(GrowingReply.settledPrefix("结果是 3.14") == nil)
        #expect(AnswerText.visible("验证码是123456。下一句", isComplete: false) == "••••。")
        #expect(AnswerText.visible("密码：测试数据。", isComplete: true) == "••••。")
    }

    @Test func incrementalTextDoesNotRepeat() async throws {
        let input = AsyncThrowingStream<String, Error>.makeStream()
        var reply = GrowingReply(sent: "第一句。", input: input.continuation, playback: Task {})
        reply.extend("第一句。")
        reply.extend("第一句。第二句。")
        reply.extend("第一句。第二句。尾句")
        await reply.finish()
        var actual: [String] = []
        for try await piece in input.stream { actual.append(piece) }
        #expect(actual == ["第二句。", "尾句"])
    }
}
