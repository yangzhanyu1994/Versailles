import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// Presentation-only translation of canonical action details for the pill.
public enum HumanActionPresentation: Sendable {
    public static func detail(state: AgentState, technicalDetail: String?) -> String? {
        guard state == .acting, let technicalDetail else { return technicalDetail }
        if technicalDetail.range(of: #"^type \([0-9]+ chars\)( @\S+)?$"#, options: .regularExpression) != nil {
            return appText("Digitando", "Typing", chinese: "正在输入")
        }
        if technicalDetail.range(of: #"^set-value @\S+ \([0-9]+ chars\)$"#, options: .regularExpression) != nil {
            return appText("Preenchendo um campo", "Filling in a field", chinese: "正在填写字段")
        }
        guard let action = Action(line: technicalDetail) else { return technicalDetail }
        return label(for: action)
    }

    private static func label(for action: Action) -> String {
        switch action {
        case let .openApplication(name):
            return appText("Abrindo \(name)", "Opening \(name)")
        case let .activate(app):
            return appText("Ativando \(app.name)", "Switching to \(app.name)")
        case let .click(_, button, count):
            switch (button, count) {
            case (.left, 1): return appText("Clicando", "Clicking", chinese: "正在单击")
            case (.left, 2): return appText("Clicando duas vezes", "Double-clicking", chinese: "正在双击")
            case (.right, _): return appText("Clicando com o botão direito", "Right-clicking", chinese: "正在右击")
            case (.middle, _): return appText("Clicando com o botão do meio", "Middle-clicking", chinese: "正在按鼠标中键")
            default: return appText("Clicando \(count) vezes", "Clicking \(count) times")
            }
        case .moveMouse:
            return appText("Movendo o cursor", "Moving the pointer", chinese: "正在移动指针")
        case .drag:
            return appText("Arrastando", "Dragging", chinese: "正在拖动")
        case .scroll:
            return appText("Rolando a tela", "Scrolling the screen", chinese: "正在滚动屏幕")
        case .typeText:
            return appText("Digitando", "Typing", chinese: "正在输入")
        case .press:
            return appText("Pressionando uma tecla", "Pressing a key", chinese: "正在按键")
        case .openURL:
            return appText("Abrindo um link", "Opening a link", chinese: "正在打开链接")
        case .performElementAction:
            return appText("Clicando em um controle", "Clicking a control", chinese: "正在点击控件")
        case .setValue:
            return appText("Preenchendo um campo", "Filling in a field", chinese: "正在填写字段")
        case .wait:
            return appText("Aguardando", "Waiting", chinese: "等待中")
        }
    }
}

/// Keeps technical action details in the coordinator and journal; the pill gets plain words, in the system language.
public struct HumanOverlay: Overlay {
    let base: any Overlay

    public init(base: any Overlay) {
        self.base = base
    }

    public func show(state: AgentState, detail: String?) async {
        await base.show(state: state, detail: HumanActionPresentation.detail(state: state, technicalDetail: detail))
    }

    public func highlight(_ rect: Rect, style: HighlightStyle) async {
        await base.highlight(rect, style: style)
    }

    public func showPointerIntent(at point: Point) async {
        await base.showPointerIntent(at: point)
    }

    public func requestConfirmation(_ request: ConfirmationRequest) async -> Bool {
        await base.requestConfirmation(request)
    }

    public func showConfirmationHint(_ text: String) async {
        await base.showConfirmationHint(text)
    }

    public func inviteSpokenAnswer(_ text: String?, to question: UUID) async {
        await base.inviteSpokenAnswer(text, to: question)
    }

    public func showAnswer(_ text: String, isComplete: Bool) async {
        await base.showAnswer(text, isComplete: isComplete)
    }

    public func showCourtesy(_ text: String) async {
        await base.showCourtesy(text)
    }

    public func hide() async {
        await base.hide()
    }
}
