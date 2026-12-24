import Foundation
import Testing
@testable import VersaillesPlatform
import VersaillesCore
import VersaillesTestSupport

@Test func fakeOverlayRecordsStatesAndAnswersScriptedConfirmations() async {
    let overlay = FakeOverlay(confirmationResponses: [true, false], defaultConfirmationResponse: true)
    let step = ActionStep(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000020")!,
        action: .wait(milliseconds: 1),
        origin: .planner
    )
    let request = ConfirmationRequest(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000021")!,
        summary: "Executar passo",
        risk: .medium,
        step: step,
        expiresAt: Date().addingTimeInterval(5)
    )

    await overlay.show(state: .listening, detail: "Ouvindo")
    await overlay.highlight(Rect(x: 1, y: 2, width: 3, height: 4), style: .pulse)
    await overlay.showPointerIntent(at: Point(x: 5, y: 6))
    #expect(await overlay.requestConfirmation(request))
    #expect(await overlay.requestConfirmation(request) == false)
    await overlay.hide()

    #expect(overlay.recordedStates() == [OverlayStateRecord(state: .listening, detail: "Ouvindo")])
    #expect(overlay.recordedHighlights() == [OverlayHighlightRecord(rect: Rect(x: 1, y: 2, width: 3, height: 4), style: .pulse)])
    #expect(overlay.recordedPointerIntents() == [Point(x: 5, y: 6)])
    #expect(overlay.recordedConfirmationRequests().count == 2)
    #expect(overlay.hideCount() == 1)
}

@Test func environmentAndInMemorySecretStoresFollowTheContract() async throws {
    let ref = SecretRef(name: "provider.jev.apiKey")
    let environment = EnvironmentSecretStore(environment: ["VERSAILLES_TYPESAFE_API_KEY": "fake-test-value"])

    #expect(try await environment.secret(for: ref)?.reveal() == "fake-test-value")
    #expect(try await environment.secret(for: SecretRef(name: "unknown")) == nil)
    do {
        try await environment.setSecret(Secret("x"), for: ref)
        Issue.record("Expected environment secret writes to be unsupported")
    } catch {
        #expect(error is VersaillesError)
    }

    let memory = InMemorySecretStore()
    try await memory.setSecret(Secret("stored"), for: ref)
    #expect(try await memory.secret(for: ref)?.reveal() == "stored")
    #expect(await memory.allRefs() == [ref])
    try await memory.removeSecret(for: ref)
    #expect(try await memory.secret(for: ref) == nil)
}

@Test func fakeHardwareProfileAndPermissionsProviderExerciseTheirProtocols() async {
    let info = HardwareInfo(
        chip: "Apple M1",
        architecture: "arm64",
        physicalMemoryBytes: 8_589_934_592,
        performanceCores: 4,
        efficiencyCores: 4,
        hasNeuralEngine: true,
        osName: "macOS",
        osVersion: OSVersion(major: 27, minor: 3, patch: 0)
    )
    #expect(await FakeHardwareProfile(hardwareInfo: info).current() == info)

    let permissions = FakePermissionsProvider(
        statuses: [.screenRecording: .denied],
        requestResults: [.microphone: .granted]
    )
    #expect(await permissions.status(.screenRecording) == .denied)
    #expect(await permissions.status(.accessibility) == .unknown)
    #expect(await permissions.status(.inputMonitoring) == .unknown)
    #expect(await permissions.status(.microphone) == .notDetermined)
    #expect(await permissions.status(.speechRecognition) == .notDetermined)
    #expect(await permissions.request(.microphone) == .granted)
    #expect(await permissions.status(.microphone) == .granted)
    await permissions.openSystemSettings(for: .screenRecording)
    #expect(permissions.recordedRequests() == [.microphone])
    #expect(permissions.recordedOpenedSettings() == [.screenRecording])
}

@Test func environmentSecretStoreDistinguishesUnmappedMissingAndPresentReferences() {
    let store = EnvironmentSecretStore(environment: [
        "VERSAILLES_TYPESAFE_API_KEY": "present-secret",
        "VERSAILLES_GEMINI_API_KEY": "",
    ])

    #expect(store.status(for: SecretRef(name: "provider.new.apiKey")) == .unmapped)
    #expect(store.status(for: SecretRef(name: "provider.gemini.apiKey")) == .missing(variable: "VERSAILLES_GEMINI_API_KEY"))
    #expect(store.status(for: SecretRef(name: "provider.jev.apiKey")) == .present(variable: "VERSAILLES_TYPESAFE_API_KEY"))
}

@Test func environmentSecretStoreMapsAllVersaillesKeysAndIgnoresLegacyNames() async throws {
    let references = [
        ("provider.jev.apiKey", "VERSAILLES_TYPESAFE_API_KEY"),
        ("provider.gemini.apiKey", "VERSAILLES_GEMINI_API_KEY"),
        ("provider.openrouter.apiKey", "VERSAILLES_OPENROUTER_API_KEY"),
        ("provider.quebragalho.apiKey", "VERSAILLES_QUEBRAGALHO_API_KEY"),
        ("provider.quebragalho-anthropic.apiKey", "VERSAILLES_QUEBRAGALHO_API_KEY"),
        ("provider.opencode.apiKey", "VERSAILLES_OPENCODE_API_KEY"),
        ("provider.minicpm-realtime.apiKey", "VERSAILLES_MINICPM_API_KEY"),
    ]
    var environment: [String: String] = [
        "TYPESAFE_API_KEY": "legacy-typesafe",
        "GEMINI_API_KEY": "legacy-gemini",
        "OPENROUTER_API_KEY": "legacy-openrouter",
        "QUEBRAGALHO_API_KEY": "legacy-quebragalho",
    ]
    for (_, variable) in references {
        environment[variable] = "value-for-\(variable)"
    }
    let store = EnvironmentSecretStore(environment: environment)

    for (name, variable) in references {
        let ref = SecretRef(name: name)
        #expect(EnvironmentSecretStore.environmentVariable(for: ref) == variable)
        #expect(store.status(for: ref) == .present(variable: variable))
        #expect(try await store.secret(for: ref)?.reveal() == "value-for-\(variable)")
    }

    let legacyOnly = EnvironmentSecretStore(environment: [
        "TYPESAFE_API_KEY": "legacy-typesafe",
        "GEMINI_API_KEY": "legacy-gemini",
        "OPENROUTER_API_KEY": "legacy-openrouter",
        "QUEBRAGALHO_API_KEY": "legacy-quebragalho",
    ])
    for (name, variable) in references {
        let ref = SecretRef(name: name)
        #expect(legacyOnly.status(for: ref) == .missing(variable: variable))
        #expect(try await legacyOnly.secret(for: ref) == nil)
    }
}

@Test func environmentSecretStoreMapsOpenAIAPIKey() async throws {
    let ref = SecretRef(name: "provider.openai.apiKey")
    let store = EnvironmentSecretStore(environment: ["OPENAI_API_KEY": "openai-test-value"])

    #expect(EnvironmentSecretStore.environmentVariable(for: ref) == "OPENAI_API_KEY")
    #expect(store.status(for: ref) == .present(variable: "OPENAI_API_KEY"))
    let secret = try await store.secret(for: ref)
    #expect(secret?.reveal() == "openai-test-value")
}

@Test func environmentSecretStoreMapsAnthropicAPIKey() async throws {
    let ref = SecretRef(name: "provider.anthropic.apiKey")
    let store = EnvironmentSecretStore(environment: ["ANTHROPIC_API_KEY": "anthropic-test-value"])

    #expect(EnvironmentSecretStore.environmentVariable(for: ref) == "ANTHROPIC_API_KEY")
    #expect(store.status(for: ref) == .present(variable: "ANTHROPIC_API_KEY"))
    let secret = try await store.secret(for: ref)
    #expect(secret?.reveal() == "anthropic-test-value")
}
