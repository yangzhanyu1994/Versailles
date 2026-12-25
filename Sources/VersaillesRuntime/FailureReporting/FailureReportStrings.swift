import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import VersaillesCore

/// User-facing failure-reporting copy, for the setup and the report window.
/// Portuguese is used when the first preferred system language is Portuguese; otherwise English.
public enum FailureReportStrings: Sendable {
    public static func isPortuguese(_ preferredLanguages: [String] = Locale.preferredLanguages) -> Bool {
        preferredLanguages.first?.lowercased().hasPrefix("pt") ?? false
    }

    public static func consentTitle(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        localized("Guardar um registro de erros neste Mac?", "Keep an error log on this Mac?",
                  chinese: "要在这台 Mac 上保留错误日志吗？", preferredLanguages)
    }

    public static func consentBody(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        localized(
            "Só detalhes técnicos. Nada sai do Mac sozinho.",
            "Technical details only. Nothing leaves this Mac on its own.",
            chinese: "只保存技术细节。这些内容不会自行离开这台 Mac。",
            preferredLanguages
        )
    }

    public static func reportAction(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        localized("Relatar falha", "Report a problem", chinese: "报告问题", preferredLanguages)
    }

    public static func sentConfirmation(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        localized("Relato enviado. Obrigado.", "Report sent. Thank you.", chinese: "报告已发送。谢谢。", preferredLanguages)
    }

    /// What happened to a send, and what the person can still do with the report.
    public static func sendFailure(_ error: any Error, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        let (portuguese, english, chinese) = sendFailureReason(error)
        return localized(portuguese, english, chinese: chinese, preferredLanguages) + " " + localized(
            "Você pode copiar ou salvar o relatório.", "You can copy or save the report.",
            chinese: "你可以复制或保存这份报告。", preferredLanguages)
    }

    private static func sendFailureReason(_ error: any Error) -> (String, String, String) {
        let tookTooLong = ("O serviço demorou demais para responder.", "The service took too long to answer.", "服务响应超时。")
        switch error {
        case let error as URLError:
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff:
                return ("Sem conexão com a internet.", "No internet connection.", "没有网络连接。")
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                return ("Não foi possível alcançar o serviço. Confira a internet.",
                        "Could not reach the service. Check your internet connection.",
                        "无法连接到服务。请检查网络。")
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid:
                return ("A conexão segura com o serviço falhou.", "The secure connection to the service failed.", "与服务的安全连接失败。")
            case .timedOut:
                return tookTooLong
            default: break
            }
        case VersaillesError.timeout:
            return tookTooLong
        case VersaillesError.http(status: 429, bodyPreview: _):
            return ("O limite de relatos foi atingido. Tente amanhã.", "The report limit was reached. Try again tomorrow.", "报告次数已达上限，请明天再试。")
        case VersaillesError.http(status: 500..<600, bodyPreview: _):
            return ("O serviço não conseguiu registrar o relato agora.", "The service couldn't record the report right now.", "服务暂时无法记录这份报告。")
        case VersaillesError.http(status: let status, bodyPreview: _):
            return ("O serviço recusou o relato (erro \(status)).", "The service refused the report (error \(status)).", "服务拒绝了这份报告（错误 \(status)）。")
        default: break
        }
        return ("Não foi possível enviar.", "Could not send.", "无法发送。")
    }

    private static func localized(
        _ portuguese: String,
        _ english: String,
        chinese: String,
        _ preferredLanguages: [String]
    ) -> String {
        localizedText(portuguese, english, preferredLanguages, chinese: chinese)
    }
}
