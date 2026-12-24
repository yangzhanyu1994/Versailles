import AppKit
import SwiftUI
import Testing
@testable import VersaillesMac
import VersaillesRuntime

@Suite("ActionStyleSettingsView")
@MainActor
struct ActionStyleSettingsViewTests {
    private func makeDefaults() throws -> (UserDefaults, String) {
        let suite = "Versailles.ActionStyleSettingsViewTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        return (defaults, suite)
    }

    @Test func resolvesDefaultsWhenMissingOrInvalid() throws {
        let (defaults, suite) = try makeDefaults()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        let initial = ActionStyleSettingsView(store: defaults)
        #expect(initial.selectedTypingMode == .fastTyping)
        #expect(initial.selectedVisibility == .foreground)

        defaults.set("unknown-mode", forKey: TypingSettings.typingModeKey)
        defaults.set("unknown-visibility", forKey: ActionVisibilitySettings.actionVisibilityKey)
        let invalid = ActionStyleSettingsView(store: defaults)
        #expect(invalid.selectedTypingMode == .fastTyping)
        #expect(invalid.selectedVisibility == .foreground)
    }

    @Test func reflectsSavedUserDefaultsValuesImmediately() throws {
        let (defaults, suite) = try makeDefaults()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        TypingSettings(mode: .paste).save(to: defaults)
        ActionVisibilitySettings(visibility: .background).save(to: defaults)

        let updated = ActionStyleSettingsView(store: defaults)
        #expect(updated.selectedTypingMode == .paste)
        #expect(updated.selectedVisibility == .background)
    }

    @Test func optionCopyMatchesExpectedLabelsAndShortDescriptions() {
        #expect(TypingMode.fastTyping.settingsTitlePtBR == appText("Digitar rápido", "Type Quickly", chinese: "快速输入"))
        #expect(TypingMode.paste.settingsTitlePtBR == appText("Só colar", "Paste Only", chinese: "仅粘贴"))
        #expect(ActionVisibility.foreground.settingsTitlePtBR == appText("Agir na frente da tela", "Act in the Foreground", chinese: "在前台操作"))
        #expect(ActionVisibility.background.settingsTitlePtBR == appText("Preferir segundo plano", "Prefer the Background", chinese: "优先在后台操作"))

        for mode in TypingMode.allCases {
            #expect(!mode.settingsSummaryPtBR.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        for visibility in ActionVisibility.allCases {
            #expect(!visibility.settingsSummaryPtBR.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    @Test func laysOutCompactlyInsideSettingsWindow() throws {
        let (defaults, suite) = try makeDefaults()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        let host = NSHostingView(rootView: ActionStyleSettingsView(store: defaults).frame(width: 540))
        let fitting = host.fittingSize
        #expect(fitting.width > 0)
        #expect(fitting.height > 200 && fitting.height < 460)
    }
}
