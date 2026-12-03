import AppKit
import SwiftUI

final class LockOverlayPanel: NSPanel {
    var onSpacePressed: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 { // Space: manual capture for unusual vessels
            onSpacePressed?()
            return
        }
        // Swallow everything else while locked.
    }
}

/// Full-screen lock across every display, plus the guards that make it an actual lock:
/// no Cmd+Tab, no Cmd+Q/H/W, hidden Dock and menu bar, focus re-asserted, new displays covered.
/// Force Quit (⌥⌘⎋) intentionally stays available as the last-resort escape hatch.
@MainActor
final class OverlayWindowController {
    static let shared = OverlayWindowController()

    private var panels: [LockOverlayPanel] = []
    private weak var appState: AppState?
    private(set) var isShowing = false
    private var previousApp: NSRunningApplication?
    private var observers: [NSObjectProtocol] = []
    private var keyMonitor: Any?
    private var refocusWork: DispatchWorkItem?

    private init() {}

    func show(appState: AppState) {
        self.appState = appState
        if !isShowing {
            let front = NSWorkspace.shared.frontmostApplication
            previousApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
        }
        isShowing = true
        buildPanels(animated: true)
        engageGuards()
    }

    func dismiss(completion: (() -> Void)? = nil) {
        releaseGuards()
        isShowing = false
        let closing = panels
        panels = []

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.42
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            for panel in closing { panel.animator().alphaValue = 0 }
        }, completionHandler: {
            Task { @MainActor in
                for panel in closing { panel.orderOut(nil) }
                completion?()
            }
        })

        // Hand focus straight back to whatever you were working in.
        if let previousApp, !previousApp.isTerminated {
            NSApp.yieldActivation(to: previousApp)
            _ = previousApp.activate(options: [])
        }
        previousApp = nil
    }

    // MARK: - Panels

    private func buildPanels(animated: Bool) {
        for panel in panels { panel.orderOut(nil) }
        panels = []
        guard let appState else { return }

        let screens = NSScreen.screens
        let mouse = NSEvent.mouseLocation
        let primary = screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main ?? screens.first

        for screen in screens {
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
            panel.isReleasedWhenClosed = false
            panel.animationBehavior = .none
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

            if screen == primary {
                panel.onSpacePressed = { [weak appState] in
                    appState?.triggerManualSipCapture()
                }
                panel.contentView = NSHostingView(rootView: LockOverlayView(appState: appState, settings: appState.settings))
            } else {
                panel.contentView = NSHostingView(rootView: SecondaryLockView(appState: appState))
            }

            panel.alphaValue = animated ? 0 : 1
            panel.orderFrontRegardless()
            panels.append(panel)
        }

        NSApp.activate(ignoringOtherApps: true)
        panels.first(where: { $0.onSpacePressed != nil })?.makeKeyAndOrderFront(nil)

        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.32
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                for panel in panels { panel.animator().alphaValue = 1 }
            }
        }
    }

    // MARK: - Guards

    private func engageGuards() {
        releaseGuards()

        // Valid combination: process switching / menu bar hiding both require hideDock.
        NSApp.presentationOptions = [.hideDock, .hideMenuBar, .disableProcessSwitching, .disableHideApplication]

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
            // Swallow every ⌘ shortcut (Quit, Hide, Close, Minimize, Settings…) while locked.
            if event.modifierFlags.contains(.command) { return nil }
            return event
        }

        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isShowing else { return }
                self.buildPanels(animated: false) // a display was plugged in or rearranged
            }
        })
        observers.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.scheduleRefocus()
            }
        })
    }

    private func releaseGuards() {
        refocusWork?.cancel()
        refocusWork = nil
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers.removeAll()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        NSApp.presentationOptions = []
    }

    private func scheduleRefocus() {
        guard isShowing else { return }
        refocusWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isShowing, !NSApp.isActive else { return }
            NSApp.activate(ignoringOtherApps: true)
            self.panels.first(where: { $0.onSpacePressed != nil })?.makeKeyAndOrderFront(nil)
            for panel in self.panels { panel.orderFrontRegardless() }
        }
        refocusWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }
}
