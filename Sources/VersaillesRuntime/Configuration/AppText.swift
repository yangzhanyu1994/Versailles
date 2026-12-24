import Foundation
import VersaillesCore

public func appText(_ portuguese: String, _ english: String, chinese: String? = nil,
                    preferredLanguages: [String] = Locale.preferredLanguages) -> String {
    localizedText(portuguese, english, preferredLanguages, chinese: chinese)
}
