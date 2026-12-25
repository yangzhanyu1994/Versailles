import Foundation

/// The destination decided for one utterance by the local FastPath.
public enum FastPathRoute: String, Sendable, Hashable, Codable, CaseIterable {
    case local
    case decision
    case planner
    case ignore
}

/// Why the FastPath reached its route; diagnostics for logs and tests.
public enum FastPathReason: String, Sendable, Hashable, Codable, CaseIterable {
    case stopPhrase
    case wakeWord
    case openSessionCommand
    case uniqueCommand
    case repeatLastAction
    case noMatch
    case multipleMatches
    case noReferent
    case compositeCommand
    case unresolvedTarget
    case incompleteUtterance
    case trivialFragment
    case notAddressed
    case openEndedTask
    /// Volume intent that the current `KeyName` enum cannot yet serialize
    /// (no volume keys exist — corpus drift, a known contract gap). Routed `.local`
    /// with no canonical action until the contract gains volume keys.
    case volumeUp
    case volumeDown
    case volumeMute
}

/// The outcome of one local FastPath evaluation.
public struct FastPathDecision: Sendable, Hashable {
    /// Whether the utterance is addressed to the assistant.
    public var addressed: Bool
    /// Whether the utterance is a stop/pause command (route stays `.local`, actions empty).
    public var stop: Bool
    /// The destination decided locally.
    public var route: FastPathRoute
    /// Canonical actions already parsed: the whole command for `.local` non-stop decisions, or the
    /// local first step of a compound `.planner` request (see `remainder`).
    public var actions: [Action]
    /// Diagnostic reason for the route.
    public var reason: FastPathReason?
    /// Set when the request must be answered with a question instead of an action (route stays `.local`
    /// with no actions, so nothing downstream asks a model or clicks).
    public var clarification: FastPathClarification?
    /// For a compound request whose first step closes locally ("abre o <navegador>, entra no <site> e…"):
    /// the rest of the request, in the person's own words. The route is then `.planner` and `actions`
    /// holds only that first step; the model does the rest from the screen the first step leaves.
    public var remainder: String?
    /// Explicit title attached to a new-item step in a compound request (for example
    /// "abre o Notas, cria uma nota com o título Compras e escreve …"). Only set when the title introducer
    /// appeared right after the new item, never inferred from inside a writing instruction.
    public var directWriteTitle: String?
    /// Generic item kind requested for each local action when known (parallel to `actions`, or `nil` for
    /// non-new-item actions). Used to check whether an app's Command-N menu item matches the requested kind.
    public var actionItemKinds: [NewItemKind?]
    /// A screen command closed locally but resolved on the screen by the caller (full screen, media, seek,
    /// continuous scroll). Set only with `route == .local`, `stop == false` and no `actions`.
    public var intent: ScreenIntent?

    public init(
        addressed: Bool,
        stop: Bool,
        route: FastPathRoute,
        actions: [Action] = [],
        reason: FastPathReason? = nil,
        clarification: FastPathClarification? = nil,
        remainder: String? = nil,
        directWriteTitle: String? = nil,
        actionItemKinds: [NewItemKind?] = [],
        intent: ScreenIntent? = nil
    ) {
        self.addressed = addressed
        self.stop = stop
        self.route = route
        self.actions = actions
        self.reason = reason
        self.clarification = clarification
        self.remainder = remainder
        self.directWriteTitle = directWriteTitle
        self.actionItemKinds = actionItemKinds
        self.intent = intent
    }

    /// The canonical lines for `actions`, or empty when an action cannot serialize.
    public var actionLines: [String] {
        actions.compactMap { try? $0.line }
    }
}

/// An open request that is answered with a sentence instead of an action: nothing is clicked and no model is
/// asked, so nothing on the screen can be taken for what the person named.
///
/// Since 20/12/2026 an installed app opens without confirmation, so a name that only sounds like one opens the
/// closest app (`FastPathApplicationResolving.similarApplications`), and `confirmApplication` is no longer
/// produced (the router still reads it).
public enum FastPathClarification: Sendable, Hashable {
    /// One installed app sounds like the name heard. It opens only after the person confirms.
    case confirmApplication(heard: String, FastPathApplication)
    /// Several installed apps answer to the name equally well. Nothing happens until the person says which.
    case chooseApplication(heard: String, [FastPathApplication])
    /// The name asked for matches no installed app, not even by ear (issue #90). The name is as the person
    /// wrote or said it.
    case applicationNotFound(name: String)
    /// The app to close or quit is not running; it is not opened just to be closed.
    case applicationNotRunning(name: String)
    /// An address with a scheme other than http and https ("javascript:", "file:", "data:"): never opened.
    case unsupportedAddress(scheme: String)
}

/// Tunables for the local FastPath (docs/arquitetura/fastpath.md §1.2, §4, §7).
public struct FastPathConfig: Sendable, Hashable, Codable {
    /// Silence after which an open session expires; default 8 s.
    public var followUpTimeout: Duration
    /// Normalized wake-word variants accepted in wake position (pt-BR/en STT errors).
    public var wakeWordVariants: [String]
    /// Normalized spoken app name -> canonical app name (pt-BR/en aliases).
    public var appAliases: [String: String]
    /// Normalized stop phrases (verb position only, fastpath.md §2).
    public var stopPhrases: [String]

    public init(
        followUpTimeout: Duration = .seconds(8),
        wakeWordVariants: [String] = FastPathConfig.defaultWakeWordVariants,
        appAliases: [String: String] = FastPathConfig.defaultAppAliases,
        stopPhrases: [String] = FastPathConfig.defaultStopPhrases
    ) {
        self.followUpTimeout = followUpTimeout
        self.wakeWordVariants = wakeWordVariants
        self.appAliases = appAliases
        self.stopPhrases = stopPhrases
    }

    /// Default config proposed in fastpath.md.
    public static let `default` = FastPathConfig()

    /// Wake-word variants from fastpath.md §1.1, already normalized.
    public static let defaultWakeWordVariants: [String] = [
        "versailles", "versai", "versaie", "versalhes", "velsailles", "versalies",
        "versails", "fersailles"
    ]

    /// App aliases from fastpath.md §4.5, keyed by normalized spoken name.
    public static let defaultAppAliases: [String: String] = [
        "chrome": "Google Chrome",
        "google chrome": "Google Chrome",
        "chyrome": "Google Chrome",
        "谷歌浏览器": "Google Chrome",
        "谷歌": "Google Chrome",
        "safari": "Safari",
        "saafari": "Safari",
        "configuracoes": "System Settings",
        "configuracao": "System Settings",
        "ajustes": "System Settings",
        "ajustes do sistema": "System Settings",
        "preferencias do sistema": "System Settings",
        "settings": "System Settings",
        "system settings": "System Settings",
        "zap": "WhatsApp",
        "whatsapp": "WhatsApp",
        "terminal": "Terminal",
        "terninal": "Terminal",
        "termimal": "Terminal",
        "word": "Microsoft Word",
        "microsoft word": "Microsoft Word",
        "excel": "Microsoft Excel",
        "microsoft excel": "Microsoft Excel",
        "xcode": "Xcode",
        "finder": "Finder",
        "mail": "Mail",
        "correio": "Mail",
        "spotify": "Spotify"
    ]

    /// Stop phrases from fastpath.md §2 (normalized), verb position only.
    public static let defaultStopPhrases: [String] = [
        "para", "pare", "para tudo", "pare com isso", "para de agi", "para de agir",
        "chega", "chega de agir", "cancela", "cancela isso", "cancela tudo",
        "aborta", "interrompe", "interrompe isso",
        "pausa", "pausar", "espera", "espera ai", "espera um pouco", "aguenta ai", "segura ai",
        "pode parar", "pode parar agora",
        "stop", "stop it", "stop now", "halt", "cancel", "cancel that", "abort",
        "pause", "wait", "hold on", "hang on", "never mind"
    ]
}
