import Foundation
import VersaillesCore
import VersaillesProviders

/// Persisted outcome of the last real connection check of ONE provider.
/// Holds only the provider id and a closed status code (see
/// `OnboardingStateValidator.allowedConnectionTestCodes`): no free text, no secrets.
public struct ProviderConnectionRecord: Hashable, Codable, Sendable {
    public enum Outcome: String, Hashable, Codable, Sendable {
        case passed
        case failed
    }

    public var providerID: ProviderID
    public var outcome: Outcome
    public var code: String

    public init(providerID: ProviderID, outcome: Outcome, code: String) {
        self.providerID = providerID
        self.outcome = outcome
        self.code = code
    }

    static let allowedKeys: Set<String> = ["providerID", "outcome", "code"]

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case providerID, outcome, code
    }

    public init(from decoder: any Decoder) throws {
        try StrictDecoding.rejectUnknownKeys(in: decoder, allowed: CodingKeys.allCases.map(\.rawValue), path: "$.providerConnectionRecords[]")
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.providerID = try container.decode(ProviderID.self, forKey: .providerID)
        self.outcome = try container.decode(Outcome.self, forKey: .outcome)
        self.code = try container.decode(String.self, forKey: .code)
    }
}

/// What the UI should say about a provider's connection, replacing the old "Configured"
/// badge (which only meant "a key was saved"). Three honest states:
/// - `keySaved`: nothing was tested yet (or the key/settings changed since the last test);
/// - `verified`: the last real test succeeded;
/// - `failed`: the last real test failed (`detailPtBR` says why, from a closed code).
public struct ProviderConnectionStatus: Hashable, Sendable {
    public enum State: String, Hashable, Sendable {
        case keySaved
        case verified
        case failed
    }

    public var providerID: ProviderID
    public var state: State
    /// Closed status code of the last test (`nil` for `.keySaved`).
    public var code: String?

    public init(providerID: ProviderID, state: State, code: String? = nil) {
        self.providerID = providerID
        self.state = state
        self.code = code
    }

    /// Short badge text in the person's language.
    public var labelPtBR: String {
        switch state {
        case .keySaved: return appText("Chave salva", "Key saved", chinese: "已保存密钥")
        case .verified: return appText("Testado e funcionando", "Tested and working", chinese: "测试通过")
        case .failed: return appText("Falhou no último teste", "Failed the last test", chinese: "上次测试失败")
        }
    }

    /// Optional one-line explanation (tooltip/subtitle) derived from the closed code.
    public var detailPtBR: String? {
        switch state {
        case .keySaved:
            return appText("A chave está guardada, mas ainda não foi testada.", "The key is saved but hasn't been tested yet.", chinese: "密钥已保存，尚未测试。")
        case .verified:
            switch code {
            case "paid_call_ok": return appText("Funcionou numa chamada real.", "It worked in a real call.", chinese: "实际调用成功。")
            case "local_only": return appText("Roda no próprio Mac.", "Runs on your Mac.", chinese: "在你的 Mac 上运行。")
            default: return appText("A conexão respondeu.", "The connection responded.", chinese: "连接已响应。")
            }
        case .failed:
            switch code {
            case "rejected_key": return appText("O provedor recusou a chave.", "The provider rejected the key.", chinese: "服务商拒绝了密钥。")
            case "insufficient_balance": return appText("Sem saldo no provedor.", "No balance with the provider.", chinese: "服务商账户余额不足。")
            case "request_rejected": return appText("O provedor recusou o pedido de teste.", "The provider rejected the test request.", chinese: "服务商拒绝了测试请求。")
            case "rate_limited": return appText("O provedor pediu para esperar. Tente de novo.", "The provider asked to wait. Try again.", chinese: "请求过于频繁，请稍后重试。")
            case "server_error": return appText("O servidor do provedor falhou. Tente de novo.", "The provider's server failed. Try again.", chinese: "服务商的服务器出错，请重试。")
            case "timeout": return appText("O provedor demorou demais para responder.", "The provider took too long to respond.", chinese: "服务商响应超时。")
            case "unreachable": return appText("Não foi possível falar com o servidor.", "Couldn't reach the server.", chinese: "无法连接服务器。")
            case "endpoint_not_found": return appText("O endereço do provedor não foi encontrado.", "The provider's address wasn't found.", chinese: "找不到服务商地址。")
            case "invalid_configuration": return appText("A configuração do provedor está inválida.", "The provider's settings are invalid.", chinese: "服务商配置无效。")
            case "missing_secret": return appText("Falta a chave.", "The key is missing.", chinese: "缺少密钥。")
            default: return appText("O teste não passou.", "The test didn't pass.", chinese: "测试未通过。")
            }
        }
    }
}

public extension ProviderConnectionStatus {
    /// Badge text for `entry`. For the ChatGPT plan it names the account instead of a key;
    /// `account` comes from `ChatGPTSession.account()`. When signed out (including after a 401
    /// or `invalid_grant`), it asks the person to sign in again instead of claiming "Connected".
    /// Other providers keep `labelPtBR`.
    func labelPtBR(for entry: ConfiguredProvider, account: ChatGPTAccountState) -> String {
        guard entry.type == .chatGPTSubscription else { return labelPtBR }
        if case .signedOut = account { return appText("Entre com o ChatGPT", "Sign In with ChatGPT", chinese: "使用 ChatGPT 登录") }
        guard state != .failed else { return labelPtBR }
        if case let .connected(email) = account {
            return email.map { appText("Conectado como \($0)", "Connected as \($0)", chinese: "已登录 \($0)") } ?? appText("Conectado ao ChatGPT", "Connected to ChatGPT", chinese: "已连接 ChatGPT")
        }
        return labelPtBR
    }

    /// Tooltip text for `entry`, with the same substitution.
    func detailPtBR(for entry: ConfiguredProvider) -> String? {
        guard entry.type == .chatGPTSubscription else { return detailPtBR }
        switch (state, code) {
        case (.keySaved, _): return appText("Login feito, mas a conexão ainda não foi testada.", "You're signed in, but the connection hasn't been tested yet.", chinese: "已登录，尚未测试连接。")
        case (.failed, "rejected_key"): return ChatGPTSubscriptionError.signInRequired.messagePtBR
        case (.failed, "missing_secret"): return ChatGPTSubscriptionSupport.signInMessagePtBR
        case (.failed, "request_rejected"):
            return appText("O ChatGPT recusou o pedido. Confira o modelo, o seu plano e a região.", "ChatGPT rejected the request. Check the model, your plan, and your region.", chinese: "ChatGPT 拒绝了请求，请检查模型、套餐和所在地区。")
        case (.failed, "rate_limited"): return ChatGPTSubscriptionError.usageLimitReached.messagePtBR
        default: return detailPtBR
        }
    }
}
