import Foundation
import Testing
import VersaillesRuntime
@testable import VersaillesMac

@MainActor
struct FailureReportingModelTests {
    @Test func consentAndPreview() async throws {
        let id = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: id))
        let directory = FileManager.default.temporaryDirectory.appending(path: id)
        defer {
            defaults.removePersistentDomain(forName: id)
            try? FileManager.default.removeItem(at: directory)
        }
        func makeModel() -> FailureReportingModel {
            FailureReportingModel(directory: directory, defaults: defaults, version: "1")
        }
        let model = makeModel()
        #expect(!model.enabled)
        await model.recordSettingsFailure(code: "settings.load")
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        await model.update(enabled: true)
        #expect(makeModel().enabled)
        await model.recordSettingsFailure(code: "settings.save")
        var draft = FailureDraft(environment: model.environment)
        draft.comment = "Test demo@example.com"
        draft.snapshot = try await FailureReportBuilder(store: model.store, environment: model.environment).makePackage()
        let clean = try draft.prepare()
        #expect(!clean.preview().contains("demo@example.com"))
        #expect(clean.package.errors.isEmpty)
        #expect(clean.package.logAttachment == nil)
        draft.includeLog = true
        let attached = try draft.prepare()
        #expect(attached.package.errors.count == 1)
        #expect(attached.package.logAttachment != nil)
        #expect(Data(attached.preview().utf8) == attached.body)
        await model.update()
        #expect(model.enabled)
        #expect(await model.store.existingLogFileURLs().isEmpty)
        await model.recordSettingsFailure(code: "settings.load")
        await model.update(enabled: false)
        #expect(!makeModel().enabled)
        #expect(await model.store.existingLogFileURLs().isEmpty)
    }

    @Test func packagedAddressDecidesWhetherSendingExists() {
        func endpoint(_ value: Any?) -> URL? {
            FailureReportWindow.configuredEndpoint(in: value.map { ["VersaillesReportURL": $0] } ?? [:])
        }
        #expect(endpoint("https://reports.example.com/") == URL(string: "https://reports.example.com/"))
        #expect(endpoint(nil) == nil)
        #expect(FailureReportWindow.configuredEndpoint(in: nil) == nil)
        let invalid: [Any] = [
            "", " ", "reports.example.com", "https://", "http://reports.example.com", "http://localhost:3000",
            "https://user:password@reports.example.com", "https://reports.example.com/?key=1",
            "https://reports.example.com/#top", "https://reports example.com", "file:///tmp/report", 42,
        ]
        for value in invalid { #expect(endpoint(value) == nil, "\(value)") }
    }

    @Test func onlyConfiguredHTTPSAllowsSending() {
        #expect(FailureDraft.sender(endpoint: nil) == nil)
        #expect(FailureDraft.sender(endpoint: URL(string: "http://example.com")) == nil)
        #expect(FailureDraft.sender(endpoint: URL(string: "https://example.com/report")) != nil)
        #expect(FailureCopy(preferredLanguages: ["pt-BR"]).error != FailureCopy(preferredLanguages: ["en"]).error)
        #expect(FailureCopy(preferredLanguages: ["zh-Hans"]).error == "无法完成该操作，请重试。")
    }
}
