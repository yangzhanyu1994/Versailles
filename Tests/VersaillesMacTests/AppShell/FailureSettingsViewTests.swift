import AppKit
import SwiftUI
import Testing
import VersaillesRuntime
@testable import VersaillesMac

@MainActor
struct FailureSettingsViewTests {
    private let suite = "Versailles.FailureSettingsViewTests." + UUID().uuidString

    private func settings(_ defaults: UserDefaults, language: String = "pt-BR") -> FailureSettingsView {
        let model = FailureReportingModel(
            directory: FileManager.default.temporaryDirectory.appending(path: suite), defaults: defaults, version: "1"
        )
        let words = FailureCopy(preferredLanguages: [language])
        return FailureSettingsView(model: model, words: words, store: defaults)
    }

    @Test func browserHistoryStartsOnAndPersistsIndependentlyOfErrorLogging() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let view = settings(defaults)
        #expect(view.useBrowserHistory)
        view.useBrowserHistory = false
        #expect(!PrivacySettings.isUsingBrowserHistory(in: defaults))
        let reopened = settings(defaults)
        #expect(!reopened.useBrowserHistory)
        reopened.useBrowserHistory = true
        #expect(PrivacySettings.isUsingBrowserHistory(in: defaults))
        #expect(!settings(defaults).model.enabled)
    }

    @Test func rendersAtMinimumSettingsWidthInBothAppearances() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for language in ["pt-BR", "en"] {
            for scheme in [ColorScheme.light, .dark] {
                let view = settings(defaults, language: language)
                    .tint(Color.setupAccent)
                    .frame(width: 548)
                    .padding(24)
                    .background(scheme == .dark ? Color(dobra: 0x222328) : Color(dobra: 0xfbf9f5))
                    .environment(\.colorScheme, scheme)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
                #expect(bitmap.pixelsWide == 2 * (548 + 48))
                #expect(bitmap.pixelsHigh > 360 && bitmap.pixelsHigh < 720)
                if let path = ProcessInfo.processInfo.environment["VERSAILLES_SETTINGS_SNAPSHOTS"] {
                    let url = URL(fileURLWithPath: path).appendingPathComponent("privacy-\(language)-\(scheme).png")
                    try #require(bitmap.representation(using: .png, properties: [:])).write(to: url)
                }
            }
        }
    }
}
