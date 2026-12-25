import Foundation
import Testing
@testable import VersaillesRuntime

@Suite("What the pill of the open window shows of what it hears")
struct OpenWindowHearingTests {
    private let until = ContinuousClock.now + .seconds(60)
    private let pt = ["pt-BR"]

    private func window() -> OpenWindowHearing {
        var hearing = OpenWindowHearing()
        hearing.windowOpened(until: until)
        return hearing
    }

    @discardableResult
    private func hear(_ window: inout OpenWindowHearing, _ hearing: WakeHearing) -> Bool {
        window.hear(hearing, name: "Versailles", preferredLanguages: pt)
    }

    @Test func aVoiceMovesTheMicrophoneAndSilenceStopsIt() {
        var window = window()
        hear(&window, .voice(level: 0.05))
        #expect(window.level > 0.3 && window.face == .ready)
        hear(&window, .quiet)
        #expect(window.level == 0 && window.face == .ready)
    }

    @Test func aLevelNobodyWouldSeeChangesNothing() {
        var window = window()
        hear(&window, .voice(level: 0.05))
        let before = window
        hear(&window, .voice(level: 0.0501))
        #expect(window == before)
        #expect(OpenWindowHearing.shown(.nan) == 0 && OpenWindowHearing.shown(-1) == 0 && OpenWindowHearing.shown(7) == 1)
    }

    @Test func wordsTakeThePlaceOfTheInvitation() {
        var window = window()
        hear(&window, .words("que horas são"))
        #expect(window.face == .words("que horas são"))
        hear(&window, .quiet)
        #expect(window.face == .ready)
    }

    @Test(arguments: [(WakeSetAsideReason.notARequest, "Não entendi como um pedido"),
                      (.soundPlaying, "Com som tocando, diga Versailles antes")])
    func shortWordsLeftAloneGetTheirReason(reason: WakeSetAsideReason, line: String) {
        var window = window()
        hear(&window, .words("aquela lá"))
        #expect(hear(&window, .setAside("aquela lá", reason)))
        #expect(window.face == .explanation(line))
        window.explanationRead()
        #expect(window.face == .ready)
    }

    @Test func longTalkAndReasonsNobodyCanUseAreNotExplained() {
        var window = window()
        #expect(!hear(&window, .setAside("eu falei para ela que a gente ia amanhã", .notARequest)))
        #expect(!hear(&window, .setAside("aquela lá", .nameNotRecognized)))
        #expect(!hear(&window, .setAside("", .noWords)))
        #expect(window.face == .ready)
    }

    @Test func aConversationGetsTwoReasonsAndThenOnlyTheMicrophone() {
        var window = window()
        var explained = 0
        for _ in 0..<6 {
            hear(&window, .words("pois é"))
            if hear(&window, .setAside("pois é", .notARequest)) { explained += 1 }
            window.explanationRead()
            // The window comes back after each refusal, with the same end.
            window.windowOpened(until: until)
        }
        #expect(explained == OpenWindowHearing.maximumExplanations)
        hear(&window, .words("você viu"))
        #expect(window.face == .ready, "no words of a conversation")
        #expect(window.level > 0, "the microphone still answers")
    }

    @Test func anotherWindowStartsOver() {
        var window = window()
        for _ in 0..<3 { hear(&window, .setAside("pois é", .notARequest)) }
        window.windowOpened(until: until + .seconds(20))
        #expect(window.face == .ready)
        #expect(hear(&window, .setAside("pois é", .notARequest)))
    }

    /// The reason is read whole; what was said meanwhile comes after it.
    @Test func wordsWaitForTheReasonToBeRead() {
        var window = window()
        hear(&window, .setAside("pois é", .notARequest))
        hear(&window, .words("abre o"))
        #expect(window.face == .explanation("Não entendi como um pedido"))
        hear(&window, .words("abre o Safari"))
        window.explanationRead()
        #expect(window.face == .words("abre o Safari"))
    }

    @Test func noiseWithoutWordsDoesNotSpendThePatience() {
        var window = window()
        for _ in 0..<5 { hear(&window, .setAside("", .noWords)) }
        hear(&window, .words("abre o Safari"))
        #expect(window.face == .words("abre o Safari"))
    }
}

@Suite("Saying that it is not listening")
struct NotListeningNoticeTests {
    @Test func onceForEachReasonAfterARequest() {
        var notice = NotListeningNotice()
        #expect(notice.reason(.speechModelNotInstalled, isSolvingItself: false) == nil, "nobody asked for anything yet")
        notice.aRequestEnded()
        #expect(notice.reason(.speechModelNotInstalled, isSolvingItself: false) == .speechModelNotInstalled)
        notice.wasSaid(.speechModelNotInstalled)
        notice.aRequestEnded()
        #expect(notice.reason(.speechModelNotInstalled, isSolvingItself: false) == nil)
        #expect(notice.reason(.microphonePermission, isSolvingItself: false) == .microphonePermission)
    }

    @Test func solvedAndBrokenAgainIsSaidAgain() {
        var notice = NotListeningNotice()
        notice.wasSaid(.microphonePermission)
        #expect(notice.reason(nil, isSolvingItself: false) == nil)
        notice.aRequestEnded()
        #expect(notice.reason(.microphonePermission, isSolvingItself: false) == .microphonePermission)
    }

    @Test func notWhileItSolvesItself() {
        var notice = NotListeningNotice()
        notice.aRequestEnded()
        #expect(notice.reason(.speechModelNotInstalled, isSolvingItself: true) == nil)
        #expect(notice.reason(.microphoneUnavailable, isSolvingItself: false) == nil)
    }

    @Test(arguments: [["pt-BR"], ["en"]]) func everyReasonHasAShortLine(languages: [String]) {
        for reason in [WakeUnavailability.microphonePermission, .speechModelNotInstalled, .languageNotSupported,
                       .requiresNewerSystem, .microphoneUnavailable, .recognizerFailed] {
            #expect(WakeSettingsText.notListening(reason, preferredLanguages: languages).count <= 60)
        }
        #expect(WakeSettingsText.notListening(.speechModelNotInstalled, preferredLanguages: ["pt-BR"])
                == "Não estou ouvindo: falta o modelo de voz")
        #expect(WakeSettingsText.notListening(.speechModelNotInstalled, downloading: 0.429, preferredLanguages: ["pt-BR"]).contains("42%"))
        #expect(WakeSettingsText.downloading(.nan, preferredLanguages: languages).contains("0%"))
    }
}

@Suite("The test of the voice")
struct WakeVoiceTestTests {
    private let settings = WakeSettings(isEnabled: true, phrases: ["Versailles", "Oi Versailles"])

    private func test(_ heard: [WakeHearing], minimum: Float? = 0.01, common: Set<String> = []) -> WakeVoiceTest {
        var test = WakeVoiceTest()
        for hearing in heard { test.hear(hearing, minimum: minimum, settings: settings) { common.contains($0.lowercased()) } }
        return test
    }

    @Test func aVoiceBelowTheMinimumIsLowOnlyAfterAWhile() {
        var low = test([.voice(level: 0.004)])
        #expect(!low.isHeard && !low.isTooLow)
        low.patienceEnded()
        #expect(low.isTooLow)
        #expect(low.level < low.minimum ?? 0)
        low.hear(.voice(level: 0.02), minimum: 0.01, settings: settings) { _ in false }
        #expect(low.isHeard && !low.isTooLow)
    }

    @Test func nobodySpokeIsNotALowVoice() {
        var silent = test([.quiet])
        #expect(!silent.isStillWaiting)
        silent.patienceEnded()
        #expect(silent.isStillWaiting && !silent.isTooLow)
        silent.hear(.voice(level: 0.004), minimum: 0.01, settings: settings) { _ in false }
        #expect(!silent.isStillWaiting && silent.isTooLow)
        #expect(WakeSettingsText.noVoiceYet(preferredLanguages: ["pt-BR"]) == "Ainda não ouvi sua voz.")
        #expect(WakeSettingsText.noVoiceYet(preferredLanguages: ["en"]) == "I haven't heard your voice yet.")
        #expect(WakeSettingsText.noVoiceYet(preferredLanguages: ["zh-Hans"]) == "还没有听到你的声音。")
        #expect(WakeSettingsText.title(preferredLanguages: ["zh-Hans"]) == "语音唤醒")
    }

    /// A surname said once is somebody's name.
    @Test func aFormIsOfferedOnlyWhenHeardInTwoTries() {
        let versurras: [WakeHearing] = [.voice(level: 0.05), .words("Versurras"), .setAside("Versurras que horas são", .nameNotRecognized)]
        var once = test(versurras)
        #expect(once.name != .missed(form: nil) && once.formToAccept == nil)
        once.hear(.setAside("Versurras que horas são", .nameNotRecognized), minimum: 0.01, settings: settings) { _ in false }
        #expect(once.formToAccept == nil, "the same try, told twice")
        #expect(test(versurras + versurras).formToAccept == "Versurras")
        let other: [WakeHearing] = [.voice(level: 0.05), .setAside("Versales que horas são", .nameNotRecognized)]
        #expect(test(versurras + other).formToAccept == nil)
        #expect(test(versurras + other + versurras).formToAccept == "Versurras")
        #expect(test(versurras + versurras + [.voice(level: 0.05), .setAside("que horas são", .nameNotRecognized)]).formToAccept == nil)
    }

    @Test func theShortcutIsNotNeededUntilThePersonSpeaks() {
        var test = test([.voice(level: 0.05)])
        #expect(!test.saysNoShortcut)
        test.shortcutPressed()
        #expect(test.saysNoShortcut)
        test.hear(.words("Versailles"), minimum: 0.01, settings: settings) { _ in false }
        #expect(!test.saysNoShortcut)
        #expect(WakeSettingsText.noShortcutInTheTest(preferredLanguages: ["pt-BR"]) == "Aqui não precisa segurar o atalho.")
        #expect(WakeSettingsText.noShortcutInTheTest(preferredLanguages: ["en"]) == "No need to hold the shortcut here.")
    }

    @Test func theNameIsRecognizedAsTheListenerDoes() {
        #expect(test([.words("Versailles, que horas são?")]).name == .recognized)
        #expect(test([.setAside("que horas são", .nameNotRecognized)]).name == .missed(form: nil))
    }

    @Test func theNameWrittenAnotherWayMayBeAccepted() {
        #expect(test([.setAside("Versales que horas são", .nameNotRecognized)]).name != .missed(form: nil))
        #expect(WakeNameForm.form(in: "Oi, Versurras, abre o Safari", settings: settings) { _ in false } != nil)
    }

    @Test(arguments: ["verdade", "vestido"]) func anOrdinaryWordIsNeverAName(word: String) {
        #expect(WakeNameForm.form(in: "\(word) que horas são", settings: settings) { $0.lowercased() == word } == nil)
    }

    @Test func whatDoesNotSoundLikeTheNameIsNotOffered() {
        for text in ["Marcelo que horas são", "que horas são", "Ver", "", "abre o Safari Versales"] {
            #expect(WakeNameForm.form(in: text, settings: settings) { _ in false } == nil, "\(text)")
        }
    }

    @Test func aFullListTakesNoOther() {
        let full = WakeSettings(isEnabled: true, phrases: (0..<WakeSettings.maximumPhrases).map {
            "Versailles " + String(repeating: "a", count: $0 + 1)
        })
        #expect(full.phrases.count == WakeSettings.maximumPhrases)
        #expect(WakeNameForm.form(in: "Versurras", settings: full) { _ in false } == nil)
    }

    @Test func acceptedTheSameWordsCall() {
        var test = test([.setAside("Versurras que horas são", .nameNotRecognized)])
        guard case .missed(let form?) = test.name else { Issue.record("\(test.name)"); return }
        let accepted = WakeSettings(isEnabled: true, phrases: settings.phrases + [form])
        test.settingsChanged(accepted) { _ in false }
        #expect(test.name == .recognized)
    }
}

@Suite("The line that teaches the shortcut")
struct TalkHintTests {
    @Test func itLeavesForGoodOnceThePersonTalksWithIt() throws {
        let name = "TalkHintTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(TalkHint.line(shortcut: "⌥V", defaults: defaults, preferredLanguages: ["pt-BR"]) == "Segure ⌥V para falar")
        #expect(TalkHint.line(shortcut: "⌃Space", defaults: defaults, preferredLanguages: ["en"]) == "Hold ⌃Space to talk")
        #expect(TalkHint.line(shortcut: nil, defaults: defaults) == nil)
        TalkHint.learned(defaults: defaults)
        #expect(TalkHint.line(shortcut: "⌥V", defaults: defaults) == nil)
    }
}
