import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport

@Suite("FailureReport")
struct FailureReportTests {
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("versailles-failure-report-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func environment() -> FailureReportEnvironment {
        FailureReportEnvironment(
            appVersion: "2.0.0",
            systemName: "macOS",
            systemVersion: "27.3.0",
            localeIdentifier: "pt-BR",
            macModel: "Mac16,1"
        )
    }

    @Test func packageContainsMetadataLatestErrorsCleanCommentAndAttachment() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FailureLogStore(directoryURL: directory, appVersion: "2.0.0", isEnabled: true)
        for index in 0..<5 {
            try await store.record(area: .planner, code: "error_\(index)", message: "Failure \(index)")
        }
        let builder = FailureReportBuilder(store: store, environment: environment(), maximumErrorCount: 3)

        let package = try await builder.makePackage(comment: "Contato pessoa@example.com /Users/maria/privado.txt")
        #expect(package.environment.appVersion == "2.0.0")
        #expect(package.environment.systemVersion == "27.3.0")
        #expect(package.environment.localeIdentifier == "pt-BR")
        #expect(package.environment.macModel == "Mac16,1")
        #expect(package.errors.map(\.code) == ["error_2", "error_3", "error_4"])
        #expect(package.comment?.contains("pessoa@example.com") == false)
        #expect(package.comment?.contains("maria") == false)
        #expect(package.logAttachment?.text.contains("error_4") == true)
        #expect(package.logAttachment?.byteCount ?? .max <= FailureLogAttachment.maximumBytes)

        let preview = try package.preview()
        #expect(preview.contains("Mac16,1"))
        #expect(!preview.contains("pessoa@example.com"))
        #expect(!preview.contains("maria"))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(FailureReportPackage.self, from: package.encoded())
        #expect(decoded.environment == package.environment)
        #expect(decoded.errors.map(\.code) == package.errors.map(\.code))
        #expect(decoded.comment == package.comment)
        #expect(decoded.logAttachment == package.logAttachment)
        #expect(abs(decoded.createdAt.timeIntervalSince(package.createdAt)) < 1)
    }

    @Test func sendingWorksWithRealLoopbackHTTPServer() async throws {
        let server = try LocalHTTPServer { _ in
            LocalHTTPServer.StubResponse(
                status: 201,
                body: #"{"reference":"loopback-1","issueURL":"https://github.com/example/issues/2"}"#
            )
        }
        defer { server.stop() }
        let package = FailureReportPackage(
            createdAt: Date(timeIntervalSince1970: 0),
            environment: environment(),
            errors: [],
            comment: "Safe comment",
            logAttachment: nil
        )
        let sender = try HTTPFailureReportSender(endpoint: server.url("/failures"))

        let prepared = try PreparedFailureReport(package: package)
        let receipt = try await sender.send(prepared)
        #expect(receipt.reference == "loopback-1")
        #expect(receipt.issueURL?.absoluteString == "https://github.com/example/issues/2")
    }

    @Test func sendingPostsExactPreviewWithoutCredentials() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FailureLogStore(directoryURL: directory, appVersion: "2", isEnabled: true)
        try await store.record(area: .action, code: "failed", message: "Action failed")
        let package = try await FailureReportBuilder(store: store, environment: environment()).makePackage()
        let endpoint = URL(string: "https://reports.example.com/v1/failures")!
        let transport = MockHTTPTransport()
        transport.addResponse(
            HTTPResponse(
                statusCode: 201,
                body: Data(#"{"reference":"report-123","issueURL":"https://github.com/example/issues/1"}"#.utf8)
            ),
            for: endpoint
        )
        let sender = try HTTPFailureReportSender(endpoint: endpoint, transport: transport)

        let prepared = try PreparedFailureReport(package: package)
        let receipt = try await sender.send(prepared)
        #expect(receipt.reference == "report-123")
        let requests = transport.recordedRequests()
        let expectedBody = prepared.body
        let expectedPreview = prepared.preview()
        #expect(requests.count == 1)
        #expect(requests[0].method == "POST")
        #expect(requests[0].body == expectedBody)
        #expect(requests[0].headers["Authorization"] == nil)
        #expect(requests[0].headers.keys.allSatisfy { !$0.lowercased().contains("key") && !$0.lowercased().contains("token") })
        #expect(String(decoding: requests[0].body!, as: UTF8.self) == expectedPreview)
    }

    @Test func senderRejectsOversizeInsecureEndpointAndHTTPError() async throws {
        let package = FailureReportPackage(
            createdAt: Date(timeIntervalSince1970: 0),
            environment: environment(),
            errors: [],
            comment: nil,
            logAttachment: nil
        )
        #expect(throws: VersaillesError.self) {
            try HTTPFailureReportSender(
                endpoint: URL(string: "http://reports.example.com/failures")!,
                transport: MockHTTPTransport()
            )
        }
        #expect(throws: VersaillesError.self) {
            try HTTPFailureReportSender(
                endpoint: URL(string: "https://user:secret@reports.example.com/failures")!,
                transport: MockHTTPTransport()
            )
        }

        let endpoint = URL(string: "https://reports.example.com/v1/failures")!
        let smallSender = try HTTPFailureReportSender(
            endpoint: endpoint,
            transport: MockHTTPTransport(),
            maximumPackageBytes: 10
        )
        let prepared = try PreparedFailureReport(package: package)
        await #expect(throws: VersaillesError.self) { try await smallSender.send(prepared) }

        let transport = MockHTTPTransport()
        transport.addResponse(HTTPResponse(statusCode: 429, body: Data("too many".utf8)), for: endpoint)
        let sender = try HTTPFailureReportSender(endpoint: endpoint, transport: transport)
        await #expect(throws: VersaillesError.self) { try await sender.send(prepared) }
        #expect(transport.recordedRequests().count == 1)
    }

    @Test func decodingReappliesRedactionAndValidatesAttachmentAndReceipt() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let hostileEntry = Data(#"{"occurredAt":"2026-01-01T00:00:00Z","appVersion":"1","area":"other","code":"x","message":"pessoa@example.com /Users/maria/secret.txt"}"#.utf8)
        let entry = try decoder.decode(FailureLogEntry.self, from: hostileEntry)
        #expect(!entry.message.contains("pessoa@example.com"))
        #expect(!entry.message.contains("maria"))
        #expect(!entry.message.contains("secret.txt"))

        let hostileAttachment = Data(#"{"filename":"versailles-errors.log","mediaType":"application/x-ndjson","text":"pessoa@example.com /Users/maria/secret.txt"}"#.utf8)
        #expect(throws: Error.self) {
            try decoder.decode(FailureLogAttachment.self, from: hostileAttachment)
        }

        let wrongFilename = Data(#"{"filename":"/Users/maria/secret.txt","mediaType":"application/x-ndjson","text":"safe"}"#.utf8)
        #expect(throws: DecodingError.self) {
            try decoder.decode(FailureLogAttachment.self, from: wrongFilename)
        }
        let unsafeReceipt = Data(#"{"reference":"bad reference","issueURL":"http://example.com/issues/1"}"#.utf8)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(FailureReportReceipt.self, from: unsafeReceipt)
        }
    }

    @Test func stringsFollowSystemLanguage() {
        let portuguese = ["pt-BR", "en"]
        let english = ["en-US", "pt-BR"]
        #expect(FailureReportStrings.consentTitle(preferredLanguages: portuguese) == "Guardar um registro de erros neste Mac?")
        #expect(FailureReportStrings.consentTitle(preferredLanguages: english) == "Keep an error log on this Mac?")
        #expect(FailureReportStrings.consentTitle(preferredLanguages: ["zh-Hans"]) == "要在这台 Mac 上保留错误日志吗？")
        #expect(FailureReportStrings.consentBody(preferredLanguages: portuguese) == "Só detalhes técnicos. Nada sai do Mac sozinho.")
        #expect(FailureReportStrings.consentBody(preferredLanguages: english) == "Technical details only. Nothing leaves this Mac on its own.")
        #expect(FailureReportStrings.reportAction(preferredLanguages: english) == "Report a problem")
    }
}
