import AppKit
import SwiftUI
import VersaillesCore
import VersaillesRuntime

private final class SetupWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    var skip: (() -> Void)?
    var escape: (() -> Void)?
    override func cancelOperation(_ sender: Any?) {
        if let skip { skip() } else { escape?() }
    }

    var optionChanged: ((Bool) -> Void)?

    override func sendEvent(_ event: NSEvent) {
        if let skip {
            if event.type == .leftMouseDown || (event.type == .keyDown && event.keyCode == 53) {
                skip()
                return
            }
            if event.type == .keyDown && !event.modifierFlags.contains(.command) { return }
        }
        if event.type == .keyDown, event.keyCode == 53,
           event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           (firstResponder as? NSTextView)?.hasMarkedText() != true {
            if !event.isARepeat { cancelOperation(nil) }
            return
        }
        if event.type == .flagsChanged { optionChanged?(event.modifierFlags.contains(.option)) }
        super.sendEvent(event)
    }
}

/// Focusable setup and settings windows, separate from the nonactivating HUD.
@MainActor
public final class ShellWindow: NSObject, NSWindowDelegate {
    public let window: NSWindow
    private let model: ShellModel
    private let onboarding: Bool
    let scene = SetupPresentation()
    private var transition: Task<Void, Never>?

    public init(model: ShellModel, onboarding: Bool) {
        self.model = model
        self.onboarding = onboarding
        let rect = NSRect(x: 0, y: 0, width: 864, height: 554)
        if onboarding {
            let panel = SetupWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.isMovableByWindowBackground = true
            panel.animationBehavior = .none
            window = panel
        } else {
            window = SetupWindow(contentRect: rect, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        }
        super.init()
        window.delegate = self
        window.title = onboarding ? appText("Configurar Versailles", "Set Up Versailles", chinese: "设置 Versailles") : appText("Ajustes do Versailles", "Versailles Settings", chinese: "Versailles 设置")
        window.isReleasedWhenClosed = false
        window.hasShadow = true
        // Narrower, the names of the tabs would be cut.
        if !onboarding { window.contentMinSize = NSSize(width: 864, height: 445) }
        window.center()
        (window as? SetupWindow)?.escape = { [weak self] in
            guard let self else { return }
            if scene.providers.isEditing {
                scene.providers.custom = nil
                scene.providers.editing = nil
            } else if let clear = scene.clearDraft {
                clear()
            } else { dismiss() }
        }
        if onboarding { scene.demoShown = { [weak model] in model?.demoPageChanged(shown: $0) } }
        (window as? SetupWindow)?.optionChanged = { [weak scene] in scene?.optionDown = $0 }
    }

    /// The version and its updates.
    public func showGeneral() {
        scene.tab = .general
        show()
    }

    /// "Acionar pela voz", at the end of Ajustes › Voz.
    public func showWake() {
        scene.tab = .voice
        scene.showsWake = true
        show()
    }

    public func show(animate: Bool = false) {
        if window.contentView as? NSHostingView<ShellView> == nil {
            fitPanel()
            scene.showingDemo = false
            scene.providers = ProviderSelection()
            if !onboarding, let first = model.providerSections.first?.entries.first?.provider {
                scene.providers.open(first)
            }
            let host = NSHostingView(rootView: ShellView(model: model, onboarding: onboarding, scene: scene,
                close: { [weak self] in self?.dismiss() }))
            host.sizingOptions = []
            window.contentView = host
        }
        if onboarding && animate && !window.isVisible { present(closing: false) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        scene.visible = window.occlusionState.contains(.visible)
    }

    // Content never sizes this window. The editor scrolls between fixed chrome.
    static func fittedFrame(_ frame: CGRect, in area: CGRect) -> CGRect {
        let width = min(864, area.width)
        let height = min(554, area.height)
        return CGRect(x: min(max(frame.midX - width / 2, area.minX), area.maxX - width),
                      y: min(max(frame.midY - height / 2, area.minY), area.maxY - height),
                      width: width, height: height)
    }

    private func fitPanel() {
        guard onboarding, !scene.animating, let screen = window.screen ?? NSScreen.main else { return }
        let frame = Self.fittedFrame(window.frame, in: screen.visibleFrame)
        if frame != window.frame { window.setFrame(frame, display: false) }
    }

    public func windowDidChangeScreen(_ notification: Notification) { fitPanel() }
    public func windowDidChangeScreenProfile(_ notification: Notification) { fitPanel() }
    public func windowDidMove(_ notification: Notification) { fitPanel() }

    public func windowDidChangeOcclusionState(_ notification: Notification) {
        scene.visible = window.occlusionState.contains(.visible)
    }

    public func windowDidBecomeKey(_ notification: Notification) { scene.key = true }

    public func windowDidResignKey(_ notification: Notification) {
        scene.key = false
        scene.optionDown = false
    }

    private func dismiss() {
        guard onboarding, !scene.animating, window.isVisible else { window.close(); return }
        present(closing: true)
    }

    private func present(closing: Bool) {
        guard let screen = window.screen ?? NSScreen.main else {
            if closing { window.close() }
            return
        }
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let geometry = SetupGeometry(screen: screen, panel: window.frame)
        scene.closing = closing
        scene.start = CACurrentMediaTime()
        scene.expanded = closing || reduced
        scene.glassVisible = closing
        scene.contentVisible = closing
        if !reduced {
            scene.geometry = geometry
            window.hasShadow = false
            window.isMovable = false
            window.setFrame(geometry.stage, display: false)
        }
        (window as? SetupWindow)?.skip = { [weak self] in self?.settle() }
        transition = Task { [weak self] in
            do {
                try await self?.animate(closing: closing, reduced: reduced)
                try Task.checkCancellation()
                self?.settle()
            } catch { /* A click, Escape or close ended the presentation. */ }
        }
    }

    private func animate(closing: Bool, reduced: Bool) async throws {
        if reduced {
            try await Task.sleep(for: .milliseconds(16))
            withAnimation(.easeInOut(duration: 0.18)) {
                scene.contentVisible = !closing
                scene.glassVisible = !closing
            }
            try await Task.sleep(for: .milliseconds(185))
        } else if closing {
            withAnimation(.easeOut(duration: 0.14)) { scene.contentVisible = false }
            try await Task.sleep(for: .milliseconds(85))
            withAnimation(.spring(response: 0.52, dampingFraction: 0.90)) { scene.expanded = false }
            try await Task.sleep(for: .milliseconds(515))
            withAnimation(.linear(duration: 0.065)) { scene.glassVisible = false }
            try await Task.sleep(for: .milliseconds(500))
        } else {
            try await Task.sleep(for: .milliseconds(3440))
            withAnimation(.linear(duration: 0.08)) { scene.glassVisible = true }
            try await Task.sleep(for: .milliseconds(80))
            withAnimation(.spring(response: 0.82, dampingFraction: 0.84)) { scene.expanded = true }
            try await Task.sleep(for: .milliseconds(255))
            withAnimation(.easeOut(duration: 0.32)) { scene.contentVisible = true }
            try await Task.sleep(for: .milliseconds(554))
        }
    }

    private func settle() {
        if scene.closing { window.close() } else { resetStage() }
    }

    private func resetStage() {
        transition?.cancel()
        transition = nil
        (window as? SetupWindow)?.skip = nil
        if let geometry = scene.geometry {
            window.setFrame(geometry.destination, display: false)
            window.hasShadow = true
            window.isMovable = true
        }
        scene.reset()
        if window.isVisible { fitPanel() }
    }

    public func windowWillClose(_ notification: Notification) {
        scene.visible = false
        scene.showsWake = false
        scene.showingDemo = false
        if !onboarding { model.wake.isTesting = false }
        window.contentView = nil
        // The page is taken down at once, and its own `onChange` does not run.
        if onboarding { model.permissionsPageChanged(shown: false) }
        resetStage()
    }
}
