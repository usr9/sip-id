import AppKit
import AVFoundation
import SwiftUI

@main
@MainActor
enum SipIDMain {
    static func main() {
        let args = CommandLine.arguments
        if args.contains(where: { $0.hasPrefix("--selftest") }) {
            exit(SelfTest.run(arguments: args))
        }
        SipIDApp.main()
    }
}

final class SipIDAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)

        // Ask for the camera up front (while nothing is covering the screen).
        if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .video) { _ in }
        }

        if CommandLine.arguments.contains("--lock-now") {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 300_000_000)
                AppState.shared.triggerLockNow()
            }
        } else {
            Task { @MainActor in _ = AppState.shared }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// While locked, refuse ⌘Q / Dock Quit. Logout, restart and shutdown still go through.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let locked = MainActor.assumeIsolated { AppState.shared.isLocked }
        guard locked else { return .terminateNow }
        let quitReasonKeyword: AEKeyword = 0x7768_793F // 'why?' (kAEQuitReason)
        if NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: quitReasonKeyword) != nil {
            return .terminateNow
        }
        return .terminateCancel
    }
}

struct SipIDApp: App {
    @NSApplicationDelegateAdaptor(SipIDAppDelegate.self) var appDelegate
    @StateObject private var appState = AppState.shared

    var body: some Scene {
        Window("SipID", id: "dashboard") {
            DashboardWindowView(appState: appState)
        }
        .windowResizability(.contentSize)
        .defaultSize(width: 440, height: 520)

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
        window.setContentSize(NSSize(width: 520, height: 640))
        window.center()
        window.isReleasedWhenClosed = false
        window.level = .floating
        self.window = window

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
