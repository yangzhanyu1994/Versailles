import Testing
import VersaillesCore
@testable import VersaillesRuntime

struct ChineseFeedbackTests {
    @Test func approvalRequiresExactWords() {
        for text in ["确认", "确认。", "确认！"] {
            #expect(ConfirmationMatcher.classify(text, evaluation: nil, voiceAllowed: true, expectedTerms: []) == .approve)
            #expect(ConfirmationMatcher.classify(text, evaluation: nil, voiceAllowed: false, expectedTerms: []) != .approve)
        }
        for text in ["不要确认", "确认？", "他说确认", "“确认”", "确认并付款", "不确认", "确认，取消"] {
            #expect(ConfirmationMatcher.classify(text, evaluation: nil, voiceAllowed: true, expectedTerms: []) != .approve)
            #expect(!ConfirmationMatcher.isAnswerAlone(text) || ConfirmationMatcher.isRefusal(text))
        }
        for text in ["取消", "别发了", "停止", "不确认"] {
            #expect(ConfirmationMatcher.classify(text, evaluation: nil, voiceAllowed: true, expectedTerms: []) == .reject)
        }
    }

    @Test func chineseFeedback() {
        let zh = ["zh-Hans"]
        #expect(SpokenMessages.withheldData([.password, .card], preferredLanguages: zh) == "我不会填写密码、银行卡信息。")
        #expect(SpokenMessages.decisionUnavailable(.timedOut, preferredLanguages: zh).contains("超时"))
        #expect(SpokenMessages.playing(title: "示例", preferredLanguages: zh) == "正在播放：示例")
        #expect(SpokenMessages.answerByVoice(preferredLanguages: zh).contains("取消"))
        #expect(SpokenMessages.requestNotFinished(reason: "未能写入", preferredLanguages: zh) == "未能写入")
    }
}

@Test func chineseApprovalRespectsPhysicalOnlyAndPermanentDeletion() {
    for physical in [true, false] {
        let evaluation = SafetyEvaluation(verdict: .confirm, risk: .high, reasons: [.permanentDelete],
            summary: "删除示例", requiresPhysicalConfirmation: physical, voiceConfirmationAllowed: true,
            sessionRememberAllowed: false)
        #expect(ConfirmationMatcher.classify("确认", evaluation: evaluation, voiceAllowed: true,
                                              expectedTerms: ["apagar"]) != .approve)
    }
}
