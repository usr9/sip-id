import AppKit
import SwiftUI

final class LockOverlayPanel: NSPanel {
    var onSpacePressed: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 { // Space bar triggers manual sip capture
            onSpacePressed?()
            return
        }
        // Swallow other keystrokes while locked so user stays on the hydration check
    }
}

@MainActor
final class OverlayWindowController {
    static let shared = OverlayWindowController()
    private var panels: [LockOverlayPanel] = []

    private init() {}

    func show(appState: AppState) {
        hide()

        let mouseLocation = NSEvent.mouseLocation
        let screens = NSScreen.screens
        let primaryScreen = screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) })
            ?? NSScreen.main
            ?? screens.first

        for screen in screens {
            let isPrimary = (screen == primaryScreen)
            let panel = LockOverlayPanel(
                contentRect: screen.frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.setFrame(screen.frame, display: true)
            panel.level = .screenSaver
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = false
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [
                .canJoinAllSpaces,
                .fullScreenAuxiliary,
                .stationary,
                .ignoresCycle
            ]

            if isPrimary {
                panel.onSpacePressed = { [weak appState] in
                    Task { @MainActor in
                        appState?.triggerManualSipCapture()
                    }
                }
                let root = LockOverlayView(appState: appState, settings: appState.settings)
                panel.contentView = NSHostingView(rootView: root)
            } else {
                let root = SecondaryLockView(appState: appState)
                panel.contentView = NSHostingView(rootView: root)
            }

            panel.alphaValue = 0
            panel.makeKeyAndOrderFront(nil)
            panels.append(panel)

            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.28
                panel.animator().alphaValue = 1.0
            }
        }

        NSApp.activate(ignoringOtherApps: true)
        if let primaryPanel = panels.first(where: { $0.onSpacePressed != nil }) {
            primaryPanel.makeKeyAndOrderFront(nil)
        }
    }

    func hide() {
        let current = panels
        panels = []
        for panel in current {
            panel.orderOut(nil)
        }
    }
}
