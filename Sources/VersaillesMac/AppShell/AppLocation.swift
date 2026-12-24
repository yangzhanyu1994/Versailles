import AppKit
import VersaillesRuntime

/// Where the app was opened from. Inside the disk image, or from the temporary copy macOS makes of a download, it
/// disappears when the image is ejected and cannot be opened again by itself.
public enum AppLocation {
    static let translocation = "/AppTranslocation/"

    public static func mustMove(path: String = Bundle.main.bundlePath) -> Bool {
        if path.contains(translocation) { return true }
        let parts = path.split(separator: "/")
        guard parts.first == "Volumes" else { return false }
        // The Applications folder of another disk is a real installation.
        return !(parts.count > 3 && parts[2] == "Applications")
    }

    /// Says what to do; the caller quits afterwards, so the copy can be moved.
    @MainActor
    public static func askToMove() {
        let alert = NSAlert()
        alert.messageText = appText("Mova o Versailles para Aplicativos e abra de novo",
                                    "Move Versailles to Applications and open it again")
        alert.informativeText = appText("Daqui ele não consegue guardar as permissões nem reabrir sozinho.",
                                        "From here it cannot keep its permissions or reopen by itself.")
        alert.addButton(withTitle: appText("Abrir Aplicativos", "Open Applications", chinese: "打开“应用程序”"))
        alert.addButton(withTitle: appText("Sair", "Quit", chinese: "退出"))
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications", isDirectory: true))
    }
}

/// What opening the app again shows while it already runs in the menu bar.
public enum ReopenedApp: Equatable, Sendable {
    case settings, setup, nothing

    /// `loading`: the launch is still reading the settings, and shows its own window if one is needed.
    public static func window(ready: Bool, loading: Bool, step: OnboardingStep) -> ReopenedApp {
        if !ready && loading { return .nothing }
        return ready && step == .completed ? .settings : .setup
    }
}

public enum AppVersion {
    public static let releases = URL(string: "https://github.com/graseeel/Versailles/releases")

    public static var current: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    static func shown(_ version: AppVersionNumber?) -> String { version?.description ?? current }
}
