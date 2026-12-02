import AppKit
import SwiftUI

final class SipIDAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)

        if CommandLine.arguments.contains("--lock-now") {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 250_000_000)
                AppState.shared.triggerLockNow()
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

@main
struct SipIDApp: App {
    @NSApplicationDelegateAdaptor(SipIDAppDelegate.self) var appDelegate
    @StateObject private var appState = AppState.shared

    var body: some Scene {
        Window("SipID", id: "dashboard") {
            DashboardWindowView(appState: appState)
        }
        .windowResizability(.contentSize)
        .defaultSize(width: 420, height: 500)

        MenuBarExtra {
            MenuBarPopoverView(appState: appState)
        } label: {
            Image(systemName: appState.isLocked ? "drop.fill" : "drop.circle.fill")
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class SettingsWindowController {
    static let shared = SettingsWindowController()
    private var window: NSWindow?

    private init() {}

    func show() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let hosting = NSHostingController(rootView: SettingsView(settings: SettingsStore.shared))
        let window = NSWindow(contentViewController: hosting)
        window.title = "SipID Settings"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.setContentSize(NSSize(width: 500, height: 560))
        window.center()
        window.isReleasedWhenClosed = false
        window.level = .floating
        self.window = window

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
