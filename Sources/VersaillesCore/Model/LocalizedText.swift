import Foundation

package func usesSimplifiedChinese(_ languages: [String]) -> Bool {
    guard let first = languages.first else { return false }
    let parts = first.lowercased().split { $0 == "-" || $0 == "_" }
    guard parts.first == "zh" else { return false }
    if parts.contains("hans") { return true }
    return !parts.contains { ["hant", "tw", "hk", "mo"].contains($0) }
}

package func localizedText(_ portuguese: String, _ english: String,
                           _ preferredLanguages: [String] = Locale.preferredLanguages,
                           chinese: String? = nil) -> String {
    if let chinese, usesSimplifiedChinese(preferredLanguages) { return chinese }
    return (preferredLanguages.first?.lowercased().hasPrefix("pt") ?? false) ? portuguese : english
}
