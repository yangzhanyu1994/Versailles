import SwiftUI
import UniformTypeIdentifiers
import VersaillesRuntime

struct FailureCopy {
    var preferredLanguages = Locale.preferredLanguages

    func text(_ pt: String, _ en: String, chinese: String) -> String {
        appText(pt, en, chinese: chinese, preferredLanguages: preferredLanguages)
    }

    var error: String {
        text("Não foi possível concluir a operação. Tente novamente.", "Could not complete the operation. Try again.", chinese: "无法完成该操作，请重试。")
    }
}

struct FailureSettingsView: View {
    let model: FailureReportingModel
    let words: FailureCopy
    @AppStorage var useBrowserHistory: Bool
    @State private var erased = false

    init(model: FailureReportingModel, words: FailureCopy = FailureCopy(), store: UserDefaults? = nil) {
        self.model = model
        self.words = words
        _useBrowserHistory = AppStorage(
            wrappedValue: PrivacySettings.defaultUseBrowserHistory,
            PrivacySettings.useBrowserHistoryKey,
            store: store
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(words.text("Privacidade e falhas", "Privacy and failures", chinese: "隐私与故障")).font(.headline)
            privacyRow(
                words.text("Guardar registro de erros neste Mac", "Keep an error log on this Mac", chinese: "在这台 Mac 上保留错误日志"),
                isOn: Binding(get: { model.enabled }, set: { value in
                    erased = false
                    Task { await model.update(enabled: value) }
                })
            ) {
                Button(words.text("Apagar registro", "Delete log", chinese: "删除日志")) {
                    Task {
                        await model.update()
                        erased = !model.failed
                    }
                }.buttonStyle(SetupButtonStyle()).disabled(!model.enabled)
            }
            .disabled(model.busy)
            Text(words.text(
                "Guarda data, versão e detalhes técnicos dos erros. Nada sai do Mac sozinho. Desligar apaga o registro.",
                "Keeps dates, versions and technical error details. Nothing leaves this Mac automatically. Turning this off deletes the log.",
                chinese: "保存错误的日期、版本和技术细节。这些内容不会自动离开这台 Mac。关闭后会删除日志。"
            )).font(.caption).foregroundStyle(.secondary)
            if model.failed {
                Text(words.error).foregroundStyle(.red)
            } else if erased {
                Text(words.text("Registro apagado.", "Log deleted.", chinese: "日志已删除。")).font(.caption)
            }

            privacyRow(words.text("Usar o histórico do navegador", "Use browser history", chinese: "使用浏览器历史记录"), isOn: $useBrowserHistory)
                .padding(.top, 8)
            Text(words.text(
                "Para abrir sites pelo nome (como \"abre o X\"), o Versailles lê no seu Mac os endereços que você mais visita. Nada sai do seu computador.",
                "To open sites by name (like \"open X\"), Versailles reads the addresses you visit most, on your Mac. Nothing leaves your computer.",
                chinese: "为了按名称打开网站（例如“打开某某”），Versailles 会在这台 Mac 上读取你最常访问的地址。这些内容不会离开你的电脑。"
            )).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func privacyRow(
        _ title: String, isOn: Binding<Bool>,
        @ViewBuilder accessory: () -> some View = { EmptyView() }
    ) -> some View {
        HStack(spacing: 12) {
            Toggle(title, isOn: isOn)
                .toggleStyle(SetupSwitch())
                .font(.system(size: 13.5, weight: .semibold))
            Spacer()
            accessory()
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
    }
}

@MainActor
public final class FailureReportWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let endpoint: URL?

    public init(endpoint: URL? = nil) { self.endpoint = endpoint }

    /// The address `scripts/package-app.sh` wrote into Info.plist, or nil when the app was packaged without a usable one.
    public static func configuredEndpoint(in info: [String: Any]? = Bundle.main.infoDictionary) -> URL? {
        guard let text = info?["VersaillesReportURL"] as? String,
              let url = URL(string: text, encodingInvalidCharacters: false)
        else { return nil }
        return FailureDraft.sender(endpoint: url)?.endpoint
    }

    public func windowWillClose(_ notification: Notification) {
        window = nil
    }

    public func show() {
        NSApp.activate()
        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let view = FailureReportView(model: .shared, sender: FailureDraft.sender(endpoint: endpoint))
        let panel = NSWindow(contentViewController: NSHostingController(rootView: view))
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.title = FailureReportStrings.reportAction()
        panel.styleMask = [.titled, .closable, .resizable, .miniaturizable]
        panel.setContentSize(NSSize(width: 720, height: 560))
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        window = panel
    }
}

struct FailureReportView: View {
    let model: FailureReportingModel
    let sender: (any FailureReportSending)?
    var words = FailureCopy()
    @State private var draft: FailureDraft
    @State private var loadedRevision = -1
    @State private var status = ""
    @State private var sending = false
    @State private var logFailed = false

    init(model: FailureReportingModel, sender: (any FailureReportSending)?, words: FailureCopy = FailureCopy()) {
        self.model = model
        self.sender = sender
        self.words = words
        _draft = State(initialValue: FailureDraft(environment: model.environment))
    }

    var body: some View {
        let report = try? draft.prepare()
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                let question = words.text("O que aconteceu?", "What happened?", chinese: "发生了什么？")
                Text(question).font(.headline)
                TextField(question, text: $draft.comment, prompt: Text(words.text(
                    "Opcional. Evite dados pessoais.", "Optional. Avoid personal information.", chinese: "可选。请避免填写个人信息。"
                )), axis: .vertical)
                .lineLimit(2...4).textFieldStyle(SetupFieldStyle())
                .onChange(of: draft.comment) { _, value in
                    status = ""
                    draft.comment = String(value.prefix(FailureReportRedaction.maximumCommentCharacters))
                }
            }
            if draft.snapshot?.logAttachment != nil && loadedRevision == model.revision {
                Toggle(words.text("Incluir registro", "Include log", chinese: "包含日志"), isOn: $draft.includeLog)
                    .toggleStyle(SetupSwitch()).onChange(of: draft.includeLog) { status = "" }
            } else if logFailed {
                Text(words.text("Não foi possível ler o registro.", "Could not read the log.", chinese: "无法读取日志。")).font(.caption)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(words.text("Prévia do relatório", "Report preview", chinese: "报告预览")).font(.headline)
                Text(sender == nil
                     ? words.text("Confira o conteúdo antes de copiar ou salvar.", "Review the contents before copying or saving.", chinese: "复制或保存前请先核对内容。")
                     : words.text("Ao enviar, você cria uma issue pública no GitHub.", "Sending creates a public GitHub issue.", chinese: "发送后会在 GitHub 上创建一条公开 issue。"))
                    .font(.caption).foregroundStyle(.secondary)
                ScrollView {
                    Text(verbatim: report?.preview() ?? words.error)
                        .font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
            }
            VStack(alignment: .leading, spacing: 8) {
                if !status.isEmpty {
                    Text(status).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Spacer()
                    Button(words.text("Copiar relatório", "Copy report", chinese: "复制报告")) {
                        guard let report else { return }
                        NSPasteboard.general.clearContents()
                        status = NSPasteboard.general.setString(report.preview(), forType: .string)
                            ? words.text("Copiado.", "Copied.", chinese: "已复制。") : words.error
                    }.buttonStyle(SetupButtonStyle())
                    Button(words.text("Salvar como arquivo…", "Save as file…", chinese: "保存为文件…")) {
                        if let report { save(report) }
                    }.buttonStyle(SetupButtonStyle())
                    if let sender {
                        Button(words.text("Enviar", "Send", chinese: "发送")) {
                            guard let report, !sending else { return }
                            sending = true
                            status = words.text("Enviando…", "Sending…", chinese: "正在发送…")
                            Task {
                                defer { sending = false }
                                do {
                                    let receipt = try await sender.send(report)
                                    status = FailureReportStrings.sentConfirmation() + " " + receipt.reference
                                } catch { status = FailureReportStrings.sendFailure(error) }
                            }
                        }.buttonStyle(SetupButtonStyle(prominent: true))
                    }
                }.disabled(report == nil || model.busy || (draft.includeLog && loadedRevision != model.revision))
            }
        }
        .disabled(sending)
        .padding(24).frame(minWidth: 620, minHeight: 480)
        .task(id: model.revision) { await loadLog() }
        .task { if let voice = model.voice { draft.voice = await voice() } }
    }

    private func loadLog() async {
        draft.includeLog = false
        draft.snapshot = nil
        logFailed = false
        guard model.enabled else { return }
        let revision = model.revision
        do {
            let builder = FailureReportBuilder(store: model.store, environment: model.environment)
            let snapshot = try await builder.makePackage()
            guard !Task.isCancelled, revision == model.revision else { return }
            draft.snapshot = snapshot
            loadedRevision = revision
        } catch {
            if !Task.isCancelled { logFailed = true }
        }
    }

    private func save(_ report: PreparedFailureReport) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Versailles.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try report.body.write(to: url, options: .atomic)
            status = words.text("Arquivo salvo.", "File saved.", chinese: "文件已保存。")
        } catch { status = words.error }
    }
}
