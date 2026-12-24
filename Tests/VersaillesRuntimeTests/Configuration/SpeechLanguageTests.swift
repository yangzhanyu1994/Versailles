import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

@Suite("Language of the app and of the speech")
struct SpeechLanguageTests {
    @Test func simplifiedChineseLabels() {
        for tag in ["zh", "zh-Hans", "zh_CN", "zh-SG"] {
            #expect(SpeechLanguage.settingTitle(preferredLanguages: [tag]) == "语音语言")
            #expect(SpeechLanguage.automatic.title(preferredLanguages: [tag]) == "自动")
        }
        #expect(SpeechLanguage.simplifiedChinese.locale(preferredLanguages: ["en"]) == "zh-CN")
    }

    @Test func sentencesArePortugueseOnlyWhenItIsTheFirstLanguage() {
        func text(_ languages: [String]) -> String { appText("Ajustes", "Settings", preferredLanguages: languages) }
        #expect(text(["pt-BR"]) == "Ajustes")
        #expect(text(["pt-PT", "en-US"]) == "Ajustes")
        #expect(text(["en-US", "pt-BR"]) == "Settings")
        #expect(text(["de-DE"]) == "Settings")
        #expect(text([]) == "Settings")
        #expect(OnboardingLocale.system(preferredLanguages: ["pt-BR"]) == .ptBR)
        #expect(OnboardingLocale.system(preferredLanguages: ["fr-FR", "pt-BR"]) == .en)
    }

    @Test(arguments: [
        (["zh-Hans-SG"], "SG", "zh-CN"),
        (["zh-CN"], "BR", "zh-CN"),
        (["pt-BR"], "US", "pt-BR"),
        (["en-US", "pt-PT"], "US", "pt-BR"),
        (["en-US"], "BR", "pt-BR"),
        (["en-GB"], "PT", "pt-BR"),
        (["en-US"], "US", "en-US"),
        (["de-DE"], nil, "en-US"),
        ([], nil, "en-US"),
    ] as [([String], String?, String)])
    func automaticSpeechFollowsAnyLanguageOrTheRegion(languages: [String], region: String?, expected: String) {
        #expect(SpeechLanguage.automatic.locale(preferredLanguages: languages, region: region) == expected)
        #expect(SpeechLanguage.portuguese.locale(preferredLanguages: languages, region: region) == "pt-BR")
        #expect(SpeechLanguage.english.locale(preferredLanguages: languages, region: region) == "en-US")
        #expect(WakeSettings.recognizerLocale(language: .automatic, preferredLanguages: languages, region: region) == expected)
    }

    @Test func theChoiceIsKept() throws {
        let name = "SpeechLanguageTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(SpeechLanguage.current(in: defaults) == .automatic)
        defaults.set(SpeechLanguage.english.rawValue, forKey: SpeechLanguage.defaultsKey)
        #expect(SpeechLanguage.current(in: defaults) == .english)
        #expect(SpeechLanguage.currentLocale(in: defaults) == "en-US")
        defaults.set("klingon", forKey: SpeechLanguage.defaultsKey)
        #expect(SpeechLanguage.current(in: defaults) == .automatic)
    }

    @Test func theSelectorReadsInBothLanguages() {
        #expect(SpeechLanguage.settingTitle(preferredLanguages: ["pt-BR"]) == "Idioma da fala")
        #expect(SpeechLanguage.settingTitle(preferredLanguages: ["en-US"]) == "Speech language")
        #expect(SpeechLanguage.allCases.map { $0.title(preferredLanguages: ["pt-BR"]) } == ["Automático", "Português", "English", "简体中文"])
        #expect(SpeechLanguage.allCases.map { $0.title(preferredLanguages: ["en-US"]) } == ["Automatic", "Português", "English", "简体中文"])
    }

    /// Setup saved in one language opens in the language of the system.
    @Test func everySetupTextExistsInBothLanguages() {
        for step in OnboardingStep.allCases {
            #expect(OnboardingStrings.stepTitle(step, locale: .en) != OnboardingStrings.stepTitle(step, locale: .ptBR))
            #expect(OnboardingStrings.stepBody(step, locale: .en) != OnboardingStrings.stepBody(step, locale: .ptBR))
            #expect(OnboardingStrings.primaryActionLabel(step, locale: .en) != OnboardingStrings.primaryActionLabel(step, locale: .ptBR))
            #expect((OnboardingStrings.skipActionLabel(step, locale: .en) == nil) == (OnboardingStrings.skipActionLabel(step, locale: .ptBR) == nil))
        }
        #expect(OnboardingStrings.permissionTitle(.screenRecording, locale: .en) == "Screen & System Audio Recording")
    }

    /// The code in the log does not depend on the language the refusal was said in.
    @Test(arguments: [
        (SafetyReason.controlCharacter, "controlCharacter"), (.selfApproval, "selfApproval"), (.permissionDialog, "permissionDialog"),
        (.paymentOrIdentityData, "paymentOrIdentityData"), (.suspiciousScreenText, "suspiciousScreenText"),
        (.secureField, "secureField"), (.dangerousURLScheme, "dangerousURL"), (.catastrophicDestruction, "destructive"),
        (.unknownTarget, "unknownTarget"),
    ])
    func aRefusalHasTheSameCodeInBothLanguages(reason: SafetyReason, code: String) {
        let evaluation = SafetyEvaluation(
            verdict: .block, risk: .high, reasons: [reason], summary: "",
            requiresPhysicalConfirmation: false, voiceConfirmationAllowed: false, sessionRememberAllowed: false)
        let step = ActionStep(id: UUID(), action: .typeText(text: "oi", into: nil), origin: .planner)
        let portuguese = SafetyBlockMessage.message(for: evaluation, step: step, preferredLanguages: ["pt-BR"])
        let english = SafetyBlockMessage.message(for: evaluation, step: step, preferredLanguages: ["en-US"])
        #expect(portuguese != english)
        #expect(LoopDiagnostics.blockCode(forMessage: portuguese) == code)
        #expect(LoopDiagnostics.blockCode(forMessage: english) == code)
    }

    /// Whoever asked for a click with a macOS permission request on screen is told what is in the way and what to do.
    @Test func aPermissionRequestOnScreenSaysWhatToDo() {
        let evaluation = SafetyEvaluation(
            verdict: .block, risk: .high, reasons: [.permissionDialog], summary: "",
            requiresPhysicalConfirmation: false, voiceConfirmationAllowed: false, sessionRememberAllowed: false)
        let step = ActionStep(id: UUID(), action: .typeText(text: "oi", into: nil), origin: .planner)
        let said = { SafetyBlockMessage.message(for: evaluation, step: step, preferredLanguages: [$0]) }
        #expect(said("pt-BR") == "O macOS está mostrando um pedido de permissão do sistema. Responda a ele e peça de novo.")
        #expect(said("en-US") == "macOS is showing a system permission request. Answer it, then ask me again.")
    }
}

@Test func chineseOnboarding() {
    let locale = OnboardingLocale.system(preferredLanguages: ["zh-Hans-SG"])
    #expect(locale == .zhHans)
    #expect(OnboardingStrings.stepTitle(.permissions, locale: locale) == "权限")
    #expect(OnboardingStrings.demoCommand(locale: locale) == "打开计算器")
    #expect(OnboardingStrings.testConnectionLabel(locale: locale) == "测试连接")
}
