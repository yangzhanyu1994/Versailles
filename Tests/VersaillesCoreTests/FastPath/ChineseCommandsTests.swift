import Foundation
import Testing
@testable import VersaillesCore

struct ChineseCommandsTests {
    func decision(_ phrase: String) -> FastPathDecision {
        var config = FastPathConfig.default
        config.appAliases["计算器"] = "com.apple.calculator"
        config.appAliases["example"] = "example.app"
        let now = Date(timeIntervalSince1970: 100)
        let transcript = Transcript(id: UUID(), text: phrase, isFinal: true, locale: "zh-CN",
                                    startedAt: now, updatedAt: now, providerID: "keyboard")
        return FastPathEngine(config: config).evaluate(transcript: transcript, sessionOpen: true,
                                                       snapshot: nil, lastActionLine: nil)
    }

    @Test func chineseCommands() {
        for phrase in ["打开计算器", "请帮我打开计算器。", "启动 计算器"] {
            #expect(decision(phrase).actions == [.openApplication(name: "com.apple.calculator")])
        }
        #expect(decision("请打开 Example").actions == [.openApplication(name: "example.app")])
        #expect(decision("帮我打开谷歌浏览器").actions == [.openApplication(name: "Google Chrome")])
        #expect(decision("打开谷歌浏览器").actions == [.openApplication(name: "Google Chrome")])
        #expect(decision("别打开谷歌浏览器").actions.isEmpty)
        #expect(decision("停一下").stop)
        for phrase in ["别打开计算器", "不要打开计算器", "打开计算器再付款", "输入停一下", "他说打开计算器"] {
            #expect(decision(phrase).actions.isEmpty)
            #expect(!decision(phrase).stop)
        }
    }
}
