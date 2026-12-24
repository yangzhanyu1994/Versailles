import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesMac

@Suite("HumanOverlay")
struct HumanOverlayTests {
    @Test func actingActionBecomesPlainLanguageWithoutTechnicalLine() async {
        let base = FakeOverlay()
        let overlay = HumanOverlay(base: base)

        await overlay.show(state: .acting, detail: "open \"Calculator\"")
        await overlay.show(state: .acting, detail: "click @e12")
        await overlay.show(state: .acting, detail: "type (27 chars) @e7")

        #expect(base.recordedStates().map(\.detail) == [
            appText("Abrindo Calculator", "Opening Calculator"),
            appText("Clicando", "Clicking", chinese: "正在单击"),
            appText("Digitando", "Typing", chinese: "正在输入"),
        ])
    }

    @Test func theWritingWordOfTheDirectWriteReachesThePillAsIs() async {
        // The coordinator says "Escrevendo"/"Writing" itself (no action line): neither is read as an action.
        let base = FakeOverlay()
        let overlay = HumanOverlay(base: base)

        await overlay.show(state: .acting, detail: SpokenMessages.writing(preferredLanguages: ["pt-BR"]))
        await overlay.show(state: .acting, detail: SpokenMessages.writing(preferredLanguages: ["en-US"]))

        #expect(base.recordedStates().map(\.detail) == ["Escrevendo", "Writing"])
    }

    @Test func typedTextAndUnknownDetailsNeverLeakIntoPresentation() async throws {
        let base = FakeOverlay()
        let overlay = HumanOverlay(base: base)
        let privateText = "senha pessoal 123"
        let technicalLine = try Action.typeText(text: privateText, into: nil).line

        await overlay.show(state: .acting, detail: technicalLine)
        await overlay.show(state: .error, detail: appText("Não consegui concluir o pedido.", "I couldn't complete the request."))

        let details = base.recordedStates().map(\.detail)
        #expect(details == [appText("Digitando", "Typing", chinese: "正在输入"), appText("Não consegui concluir o pedido.", "I couldn't complete the request.")])
        #expect(!details.contains { $0?.contains(privateText) == true })
        #expect(!details.contains { $0?.contains("type") == true })
    }

    @Test func sanitizedTypeAndSetValueLinesHidePayloads() async {
        let base = FakeOverlay()
        let overlay = HumanOverlay(base: base)

        await overlay.show(state: .acting, detail: "type (12 chars)")
        await overlay.show(state: .acting, detail: "set-value @e9 (8 chars)")

        #expect(base.recordedStates().map(\.detail) == [appText("Digitando", "Typing", chinese: "正在输入"), appText("Preenchendo um campo", "Filling in a field", chinese: "正在填写字段")])
    }
}
