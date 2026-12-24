import AppKit
import SwiftUI
import VersaillesCore
import VersaillesRuntime

/// Quits and opens the app again. A small shell waits for this process to end first: two copies at once would
/// dispute the shortcut.
@MainActor
enum AppReopening {
    /// Waits up to ten seconds for `$0` to end, then runs `$2` on `$1`. The path is an argument, never part of the script.
    nonisolated static let script = "i=0; while kill -0 \"$0\" 2>/dev/null && [ $i -lt 100 ]; do sleep 0.1; i=$((i+1)); done; exec \"$2\" \"$1\""

    nonisolated static func waiter(pid: Int32, bundle: URL, opener: String = "/usr/bin/open") -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, String(pid), bundle.path(percentEncoded: false), opener]
        return process
    }

    /// False when it cannot be done, and then nothing was closed.
    static func reopen() -> Bool {
        let bundle = Bundle.main.bundleURL
        guard bundle.pathExtension == "app",
              (try? waiter(pid: ProcessInfo.processInfo.processIdentifier, bundle: bundle).run()) != nil else { return false }
        quit()
        return true
    }

    /// Quitting may wait for an update to go in, and that needs the main queue. A task runs on that very queue and would
    /// hold it for ever, so the run loop does it, right after.
    static func quit(_ leave: @escaping @MainActor @Sendable () -> Void = { NSApp.terminate(nil) }) {
        RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated(leave) }
    }
}

/// What a permission that is off needs from the person.
enum PermissionHelp {
    static func text(for item: PermissionItemState, asked: Bool,
                     preferredLanguages: [String] = Locale.preferredLanguages) -> String? {
        func say(_ pt: String, _ en: String) -> String { appText(pt, en, preferredLanguages: preferredLanguages) }
        let turnOn = say("Ligue o Versailles em Privacidade e Segurança › \(item.panelName).",
                         "Turn on Versailles in Privacy & Security › \(item.panelName).")
        switch item.status {
        case .granted: return nil
        case .restricted: return say("Bloqueada por quem administra este Mac.", "Blocked by whoever manages this Mac.")
        case .denied: return say("Negada. ", "Denied. ") + turnOn
        case .notDetermined, .unknown:
            if asked { return turnOn }
            guard item.permission == .screenRecording else { return nil }
            return say("Sem ela, ele não vê imagens, só os textos e botões que os apps informam.",
                       "Without it, Versailles cannot see images, only the text and buttons apps report.")
        }
    }
}

extension PermissionHelp {
    /// What macOS may still ask with the permission given (`ShellModel.firstPicture`). Only in the setup.
    static func question(for item: PermissionItemState, onboarding: Bool,
                         preferredLanguages: [String] = Locale.preferredLanguages) -> String? {
        guard onboarding, item.permission == .screenRecording, item.status == .granted else { return nil }
        return appText("Se o macOS perguntar mais uma vez sobre a tela, clique em Permitir.",
                       "If macOS asks once more about the screen, click Allow.", preferredLanguages: preferredLanguages)
    }
}

struct PermissionHelpText: View {
    let item: PermissionItemState
    let asked: Bool
    let onboarding: Bool

    var body: some View {
        if let text = PermissionHelp.text(for: item, asked: asked) ?? PermissionHelp.question(for: item, onboarding: onboarding) {
            Text(text).font(.caption).foregroundStyle(Color.setupSecondary)
        }
    }
}

/// The sound of the Mac alone, for whoever does not want to allow Screen Recording.
enum SystemAudioOffer: Equatable {
    case offered
    /// The question of macOS may be on the screen.
    case asking
    /// Whatever the answer: macOS does not say it, and asks only once.
    case asked

    func text(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        switch self {
        case .offered: appText("Só para ouvir você com música tocando, basta o som do Mac.",
                               "Just to hear you over music, your Mac's sound is enough.",
                               preferredLanguages: preferredLanguages)
        case .asking: appText("Se o macOS perguntar, clique em Permitir.", "If macOS asks, click Allow.",
                              preferredLanguages: preferredLanguages)
        case .asked: appText("Som do Mac: já pedido. Para mudar, abra os Ajustes.",
                             "Mac sound: already asked. To change it, open Settings.",
                             preferredLanguages: preferredLanguages)
        }
    }
}

struct SystemAudioOfferRow: View {
    let model: ShellModel

    var body: some View {
        if let offer = model.systemAudioOffer {
            HStack(spacing: 8) {
                Text(offer.text()).font(.caption).foregroundStyle(Color.setupSecondary)
                if offer == .offered {
                    Button(appText("Permitir", "Allow", chinese: "允许")) { Task { await model.allowSystemAudio() } }
                        .controlSize(.small).fixedSize()
                        .accessibilityLabel(appText("Permitir o som do Mac", "Allow Mac sound", chinese: "允许访问 Mac 音频"))
                }
            }
        }
    }
}

/// Shown once a permission macOS may only apply to a new process was asked for and still reads as off.
struct ReopenAppRow: View {
    let model: ShellModel

    var body: some View {
        if model.mayNeedReopening {
            HStack(spacing: 12) {
                Text(appText("Já ligou e continua pendente? O macOS pode exigir reabrir o app.",
                             "Turned it on and it still shows as pending? macOS may need the app to reopen."))
                    .font(.callout).foregroundStyle(Color.setupSecondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button(appText("Reabrir o Versailles", "Reopen Versailles", chinese: "重新打开 Versailles")) { Task { await model.reopenApp() } }
                    .fixedSize()
            }
        }
    }
}
