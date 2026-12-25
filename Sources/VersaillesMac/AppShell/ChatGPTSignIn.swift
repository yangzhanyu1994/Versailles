import AppKit
import CryptoKit
import Network
import Security
import SwiftUI
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

// MARK: - Button

/// "Sign In with ChatGPT" / "Connected · Sign Out", for the ChatGPT provider in the Text group.
/// Place it where the other providers have the API key field.
struct ChatGPTSignInControl: View {
    let model: ChatGPTSignInModel
    private let planNotice = appText("Você está usando seu plano do ChatGPT", "You're using your ChatGPT plan", chinese: "你正在使用自己的 ChatGPT 套餐")
    @State private var showPlanNotice = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            switch model.phase {
            case .loading:
                progress(appText("Verificando conta…", "Checking account…", chinese: "正在检查账户…"))
            case let .signedOut(lastEmail):
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { signInButtons(hasAccount: lastEmail != nil) }
                    VStack(alignment: .leading, spacing: 6) { signInButtons(hasAccount: lastEmail != nil) }
                }
                Text(appText("O login abre no navegador. Use seu plano para gerar texto sem chave de API.", "Sign-in opens in your browser. Use your plan to generate text without an API key.", chinese: "登录会在浏览器中打开。使用你的套餐生成文本，无需 API 密钥。"))
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            case .waiting:
                HStack {
                    progress(appText("Continue no navegador…", "Continue in your browser…", chinese: "请在浏览器中继续…"))
                    Spacer(minLength: 4)
                    Button(appText("Cancelar login", "Cancel Sign-In", chinese: "取消登录")) { model.cancel() }
                        .accessibilityLabel(appText("Cancelar login do ChatGPT", "Cancel ChatGPT sign-in", chinese: "取消登录 ChatGPT"))
                }
            case let .connected(email):
                HStack(spacing: 9) {
                    DobraIcon(systemName: "checkmark.circle.fill").font(.title2)
                        .foregroundStyle(Color(dobra: scheme == .dark ? 0x63e4a4 : 0x087542))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(appText("Conectado", "Connected", chinese: "已连接")).font(.headline)
                        if let email {
                            Text(verbatim: email).lineLimit(1).truncationMode(.middle)
                                .help(email).privacySensitive()
                        }
                    }.accessibilityElement(children: .combine)
                    Spacer(minLength: 4)
                    Button(appText("Sair", "Sign Out", chinese: "退出登录")) { model.signOut() }.accessibilityLabel(appText("Sair do ChatGPT", "Sign out of ChatGPT", chinese: "退出 ChatGPT 账户"))
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { usage }
                    VStack(alignment: .leading, spacing: 5) { usage }
                }.font(.callout)
            }
            if let message = model.message {
                SetupWarning(message: message)
            }
            if case .signedOut = model.phase {
                Link(appText("Disponível para planos elegíveis do ChatGPT", "Available for eligible ChatGPT plans", chinese: "适用于符合条件的 ChatGPT 套餐"), destination: ChatGPTSubscriptionError.eligibilityURL)
                    .font(.callout).buttonStyle(.link)
            }
        }
        .buttonStyle(SetupButtonStyle())
        .task { await model.load() }
        .onChange(of: announcement, initial: true) { _, text in
            showPlanNotice = model.takePlanNotice()
            let spoken = showPlanNotice ? text + " " + planNotice : text
            AccessibilityNotification.Announcement(spoken).post()
        }
    }

    private func progress(_ text: String) -> some View {
        HStack(spacing: 8) {
            MareProgress().accessibilityHidden(true)
            Text(text).font(.callout.weight(.medium))
        }
    }

    @ViewBuilder private func signInButtons(hasAccount: Bool) -> some View {
        Button(model.message == nil ? appText("Entrar com ChatGPT", "Sign In with ChatGPT", chinese: "使用 ChatGPT 登录") : appText("Tente de novo", "Try Again", chinese: "重试")) {
            model.signIn(newAccount: model.retryNewAccount)
        }.buttonStyle(SetupButtonStyle(prominent: true))
        if hasAccount {
            Button(model.retryNewAccount ? appText("Usar conta anterior", "Use Previous Account", chinese: "使用上次的账户") : appText("Usar outra conta", "Use Another Account", chinese: "使用其他账户")) {
                model.signIn(newAccount: !model.retryNewAccount)
            }
        }
    }

    @ViewBuilder private var usage: some View {
        if showPlanNotice {
            Text(planNotice).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
        }
        Link(appText("Gerenciar uso", "Manage Usage", chinese: "管理用量"), destination: ChatGPTSubscriptionError.manageUsageURL).buttonStyle(.link)
    }

    private var announcement: String {
        if let message = model.message { return message }
        switch model.phase {
        case .loading: return appText("Verificando conta do ChatGPT.", "Checking ChatGPT account.", chinese: "正在检查 ChatGPT 账户。")
        case .signedOut: return appText("ChatGPT desconectado. Entrar com ChatGPT.", "ChatGPT disconnected. Sign in with ChatGPT.", chinese: "ChatGPT 未连接。请使用 ChatGPT 登录。")
        case .waiting: return appText("Continue o login do ChatGPT no navegador.", "Continue the ChatGPT sign-in in your browser.", chinese: "请在浏览器中继续登录 ChatGPT。")
        case let .connected(email):
            return email.map { appText("ChatGPT conectado como \($0).", "ChatGPT connected as \($0).", chinese: "已以 \($0) 连接 ChatGPT。") }
                ?? appText("ChatGPT conectado.", "ChatGPT connected.", chinese: "已连接 ChatGPT。")
        }
    }
}

/// State behind `ChatGPTSignInControl`. Runs one operation at a time.
@MainActor @Observable
final class ChatGPTSignInModel {
    enum Phase: Equatable {
        case loading
        case signedOut(lastEmail: String?)
        case waiting
        case connected(email: String?)
    }

    private(set) var phase: Phase = .loading
    var isConnected: Bool {
        if case .connected = phase { return true }
        return false
    }

    /// Outcome worth telling the person, in their language. Never contains codes or tokens.
    private(set) var message: String?

    private let defaults: UserDefaults
    private let session: ChatGPTSession
    private let flow: ChatGPTSignInFlow
    private let onChange: @MainActor (ChatGPTAccountState) -> Void
    private var work: Task<Void, Never>?
    private(set) var retryNewAccount = false

    /// `onChange` fires after a sign-in or sign-out, so the settings can refresh the provider.
    init(
        secretStore: any SecretStore,
        transport: any HTTPTransport,
        gate: ChatGPTSessionGate = .shared,
        defaults: UserDefaults = .standard,
        openBrowser: @escaping @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) },
        onChange: @escaping @MainActor (ChatGPTAccountState) -> Void = { _ in }
    ) {
        self.defaults = defaults
        session = ChatGPTSession(secretStore: secretStore, transport: transport, gate: gate)
        flow = ChatGPTSignInFlow(session: session, transport: transport, openBrowser: openBrowser)
        self.onChange = onChange
    }

    /// Reads the saved account. Does nothing during a sign-in or sign-out.
    func load() async {
        guard work == nil else { return }
        do {
            let account = try await session.account()
            guard work == nil else { return }
            if case .connected = account { message = nil }
            show(account)
        } catch {
            guard work == nil else { return }
            phase = .signedOut(lastEmail: nil)
            message = Self.text(for: error)
        }
    }

    // Consume only when a connected control is visible, even if login finished on another tab.
    func takePlanNotice() -> Bool {
        let key = "Versailles.chatGPT.planNoticeShown"
        guard case .connected = phase, !defaults.bool(forKey: key) else { return false }
        defaults.set(true, forKey: key)
        return true
    }

    func signIn(newAccount: Bool = false) {
        guard work == nil else { return }
        retryNewAccount = newAccount
        start(phase: .waiting) { [flow] in try await flow.signIn(newAccount: newAccount) }
    }

    func cancel() { work?.cancel() }

    func signOut() {
        retryNewAccount = false
        start(phase: .loading) { [session, weak self] in
            if try await !session.signOut() {
                self?.message = appText("Você saiu neste Mac, mas o ChatGPT não confirmou o encerramento. Se quiser garantir, desconecte o Versailles nos ajustes do ChatGPT.", "You signed out on this Mac, but ChatGPT didn't confirm it. To be sure, disconnect Versailles in ChatGPT's settings.")
            }
            return try await session.account()
        }
    }

    /// Waits for the current operation; used by tests.
    func settle() async { await work?.value }

    private func start(phase: Phase, _ operation: @escaping @MainActor () async throws -> ChatGPTAccountState) {
        guard work == nil else { return }
        self.phase = phase
        message = nil
        work = Task {
            var changed: ChatGPTAccountState?
            do {
                let account = try await operation()
                show(account)
                changed = account
            } catch {
                message = Self.text(for: error)
                // The attempt failed, but an earlier session may still be there.
                if let account = try? await session.account() { show(account) } else { self.phase = .signedOut(lastEmail: nil) }
            }
            work = nil
            if let changed { onChange(changed) }
        }
    }

    private func show(_ account: ChatGPTAccountState) {
        switch account {
        case let .connected(email): phase = .connected(email: email)
        case let .signedOut(lastEmail): phase = .signedOut(lastEmail: lastEmail)
        }
    }

    private static func text(for error: any Error) -> String {
        (error as? ChatGPTSignInError)?.messagePtBR
            ?? (error as? ChatGPTSubscriptionError)?.messagePtBR
            ?? ChatGPTSignInError.exchangeFailed.messagePtBR
    }
}

// MARK: - Flow

/// Runs one sign-in: opens the loopback callback and the browser, waits, and finishes the exchange.
/// The port is closed before this returns or throws, whatever happened.
struct ChatGPTSignInFlow: Sendable {
    static let defaultTimeout: Duration = .seconds(300)

    private let signIn: ChatGPTSignIn
    private let timeout: Duration
    private let clock: any Clock<Duration>
    private let openBrowser: @MainActor @Sendable (URL) -> Bool

    init(
        session: ChatGPTSession,
        transport: any HTTPTransport,
        timeout: Duration = ChatGPTSignInFlow.defaultTimeout,
        clock: any Clock<Duration> = ContinuousClock(),
        openBrowser: @escaping @MainActor @Sendable (URL) -> Bool
    ) {
        signIn = ChatGPTSignIn(session: session, transport: transport, checkSignature: RS256.isValid)
        self.timeout = timeout
        self.clock = clock
        self.openBrowser = openBrowser
    }

    @discardableResult
    func signIn(newAccount: Bool = false) async throws -> ChatGPTAccountState {
        do {
            let (attempt, callback) = try await authorize(newAccount: newAccount)
            return try await signIn.finish(attempt, callback: callback)
        } catch {
            throw Task.isCancelled || error is CancellationError ? ChatGPTSignInError.cancelled : error
        }
    }

    private func authorize(newAccount: Bool) async throws -> (ChatGPTSignInAttempt, [URLQueryItem]) {
        let listener = try LoopbackCallbackListener(path: ChatGPTSignIn.callbackPath)
        do {
            let redirectURI = try await listener.start()
            let verifier = PKCE.randomToken()
            let attempt = try await signIn.prepare(
                redirectURI: redirectURI,
                secrets: ChatGPTSignInSecrets(
                    state: PKCE.randomToken(), nonce: PKCE.randomToken(),
                    verifier: verifier, challenge: PKCE.challenge(for: verifier)
                ),
                newAccount: newAccount
            )
            guard await openBrowser(attempt.authorizationURL) else { throw ChatGPTSignInError.browserUnavailable }
            let timeout = self.timeout
            let clock = self.clock
            let callback = try await withThrowingTaskGroup(of: [URLQueryItem].self) { group in
                group.addTask { try await listener.callback(where: attempt.accepts) }
                group.addTask {
                    try await clock.sleep(for: timeout)
                    throw ChatGPTSignInError.timedOut
                }
                defer { group.cancelAll() }
                guard let first = try await group.next() else { throw ChatGPTSignInError.cancelled }
                return first
            }
            await listener.close()
            return (attempt, callback)
        } catch {
            await listener.close()
            throw error
        }
    }
}

// MARK: - PKCE and RS256

enum PKCE {
    /// 256 random bits as 43 unreserved characters; serves as verifier, state and nonce.
    static func randomToken() -> Secret {
        Secret(SymmetricKey(size: .bits256).withUnsafeBytes { base64URL(Data($0)) })
    }

    /// RFC 7636 §4.2, method S256.
    static func challenge(for verifier: Secret) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.reveal().utf8))))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

/// RSASSA-PKCS1-v1_5 with SHA-256 through Security.framework; CryptoKit has no RSA.
enum RS256 {
    static func isValid(_ message: Data, _ signature: Data, _ key: ChatGPTSigningKey) -> Bool {
        let modulus = key.modulus.drop { $0 == 0 }
        guard modulus.count >= 256 else { return false } // 2048 bits, the RFC 7518 §3.3 minimum.
        let attributes = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic]
        let der = sequence(integer(modulus) + integer(key.exponent.drop { $0 == 0 }))
        guard let publicKey = SecKeyCreateWithData(der as CFData, attributes as CFDictionary, nil) else { return false }
        return SecKeyVerifySignature(
            publicKey, .rsaSignatureMessagePKCS1v15SHA256, message as CFData, signature as CFData, nil
        )
    }

    // DER for PKCS#1 `RSAPublicKey ::= SEQUENCE { modulus INTEGER, publicExponent INTEGER }`.
    private static func sequence(_ content: Data) -> Data { Data([0x30]) + length(content.count) + content }

    private static func integer(_ bytes: Data.SubSequence) -> Data {
        // A leading zero keeps a value with the high bit set positive.
        let body = (bytes.first ?? 0) >= 0x80 ? Data([0]) + bytes : Data(bytes)
        return Data([0x02]) + length(body.count) + body
    }

    private static func length(_ count: Int) -> Data {
        guard count >= 0x80 else { return Data([UInt8(count)]) }
        let bytes = withUnsafeBytes(of: count.bigEndian) { Data($0.drop { $0 == 0 }) }
        return Data([0x80 | UInt8(bytes.count)]) + bytes
    }
}

// MARK: - Loopback callback

/// A one-purpose HTTP listener on a free port of 127.0.0.1. Answers the sign-in callback and
/// refuses everything else. Mutable state is confined to `queue`.
final class LoopbackCallbackListener: @unchecked Sendable {
    private struct Request: Sendable {
        var callback: [URLQueryItem]
        var connection: NWConnection
    }

    private static let maximumRequestBytes = 16_384

    private let path: String
    private let listener: NWListener
    private let queue = DispatchQueue(label: "dev.versailles.chatgpt-callback")
    private let states: AsyncStream<NWListener.State>
    private let requests: AsyncStream<Request>
    private let received: AsyncStream<Request>.Continuation
    private var connections: [ObjectIdentifier: NWConnection] = [:]

    init(path: String) throws {
        self.path = path
        let parameters = NWParameters.tcp
        // Binds to loopback only: no other machine can reach the port.
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        do { listener = try NWListener(using: parameters) } catch { throw ChatGPTSignInError.callbackUnavailable }
        let (states, stateChanged) = AsyncStream<NWListener.State>.makeStream()
        self.states = states
        (requests, received) = AsyncStream<Request>.makeStream()
        listener.stateUpdateHandler = { state in
            stateChanged.yield(state)
            if case .cancelled = state { stateChanged.finish() }
        }
        listener.newConnectionHandler = { [weak self] in self?.accept($0) }
    }

    /// Starts listening and returns the redirect URI with the chosen port.
    func start() async throws -> String {
        listener.start(queue: queue)
        // Own task: a cancelled consumer ends an `AsyncStream` for good, and `close()` still needs
        // this one to learn that the port was released.
        let isReady = await Task { [states] in
            for await state in states {
                switch state {
                case .ready: return true
                case .failed, .waiting, .cancelled: return false
                default: continue
                }
            }
            return false
        }.value
        try Task.checkCancellation()
        guard isReady, let port else { throw ChatGPTSignInError.callbackUnavailable }
        return "http://127.0.0.1:\(port)\(path)"
    }

    /// The chosen port, once listening.
    var port: UInt16? { listener.port?.rawValue }

    /// The local endpoint constraint enforced on the underlying `NWListener`.
    var requiredLocalEndpoint: NWEndpoint? { listener.parameters.requiredLocalEndpoint }

    /// The first callback that satisfies `isExpected`. Others get a refusal and the wait goes on, so
    /// another local page cannot end the sign-in.
    func callback(where isExpected: @Sendable ([URLQueryItem]) -> Bool) async throws -> [URLQueryItem] {
        for await request in requests {
            if isExpected(request.callback) {
                await respond(200, appText("Tudo certo. Pode fechar esta página e voltar ao Versailles.", "All set. You can close this page and return to Versailles."), on: request.connection)
                return request.callback
            }
            await respond(400, appText("Este pedido de login não é válido.", "This sign-in request isn't valid."), on: request.connection)
        }
        throw ChatGPTSignInError.cancelled
    }

    /// Closes the port and every open connection, and returns once the system released the port.
    func close() async {
        listener.cancel()
        queue.async { [self] in
            connections.values.forEach { $0.cancel() }
            connections = [:]
        }
        // Own task for the same reason as in `start()`: the caller is often already cancelled.
        await Task { [states] in
            for await state in states { if case .cancelled = state { break } }
        }.value
        received.finish()
    }

    private func accept(_ connection: NWConnection) {
        connections[ObjectIdentifier(connection)] = connection
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection else { return }
            switch state {
            case .failed, .cancelled:
                connections[ObjectIdentifier(connection)] = nil
            default:
                break
            }
        }
        connection.start(queue: queue)
        receive(on: connection, after: Data())
    }

    private func receive(on connection: NWConnection, after head: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            let head = head + (data ?? Data())
            if head.range(of: Data("\r\n\r\n".utf8)) != nil {
                handle(head, on: connection)
            } else if error != nil || isComplete || head.count > Self.maximumRequestBytes {
                connection.cancel()
            } else {
                receive(on: connection, after: head)
            }
        }
    }

    private func handle(_ head: Data, on connection: NWConnection) {
        let line = String(decoding: head.prefix { $0 != 0x0D }, as: UTF8.self).split(separator: " ")
        guard line.count == 3, line[0] == "GET",
              // In a form-encoded query "+" is a space; an encoded plus arrives as %2B.
              let target = URLComponents(string: line[1].replacingOccurrences(of: "+", with: "%20")),
              target.path == path else {
            Task { await respond(404, appText("Página não encontrada.", "Page not found.", chinese: "找不到页面。"), on: connection) }
            return
        }
        received.yield(Request(callback: target.queryItems ?? [], connection: connection))
    }

    private func respond(_ status: Int, _ text: String, on connection: NWConnection) async {
        let page = """
        <!doctype html><html lang="\(appText("pt-BR", "en"))"><meta charset="utf-8"><title>Versailles</title>\
        <body style="font:17px -apple-system,sans-serif;margin:20vh auto;max-width:28em;text-align:center">\
        <p>\(text)</p></body></html>
        """
        let reason = [200: "OK", 400: "Bad Request"][status] ?? "Not Found"
        let response = [
            "HTTP/1.1 \(status) \(reason)",
            "Content-Type: text/html; charset=utf-8",
            "Content-Length: \(page.utf8.count)",
            // The address carries the one-time code: keep it out of caches and referrers.
            "Cache-Control: no-store",
            "Referrer-Policy: no-referrer",
            "Connection: close",
        ].joined(separator: "\r\n") + "\r\n\r\n" + page
        await withCheckedContinuation { continuation in
            connection.send(
                content: Data(response.utf8), contentContext: .finalMessage, isComplete: true,
                completion: .contentProcessed { _ in continuation.resume() }
            )
        }
    }
}
