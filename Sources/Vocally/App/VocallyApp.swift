import AppKit
import SwiftUI

@main
struct VocallyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var controller = DictationController()

    var body: some Scene {
        Window("Vocally", id: "main") {
            MainWindowView()
                .environmentObject(controller)
                .environmentObject(controller.history)
                .frame(minWidth: 720, minHeight: 480)
        }
        .defaultSize(width: 860, height: 560)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(before: .appTermination) {
                Button("Restart Vocally") { controller.restart() }
                    .disabled(controller.isDownloadingModel)
            }
            CommandMenu("Dictation") {
                Button(controller.phase == .recording ? "Stop Dictation" : "Start Dictation") {
                    controller.toggleRecording(from: .window)
                }
                .keyboardShortcut("r", modifiers: [.command])
            }
        }

        MenuBarExtra {
            MenuBarView()
                .environmentObject(controller)
                .environmentObject(controller.history)
        } label: {
            Image(systemName: controller.menuBarSymbol)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsWindow()
                .environmentObject(controller)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Only one copy may run: two copies both answer the hotkey, both paste, and both pause and resume the music.
    /// The newest copy wins (e.g. a fresh build started while the installed app is running), so the others are
    /// asked to quit, and made to if they don't.
    func applicationWillFinishLaunching(_ notification: Notification) {
        let me = ProcessInfo.processInfo.processIdentifier
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .filter { $0.processIdentifier != me }
        guard !others.isEmpty else { return }
        others.forEach { $0.terminate() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            others.filter { !$0.isTerminated }.forEach { $0.forceTerminate() }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if UserDefaults.standard.bool(forKey: PrefKey.showInDock) {
            MainActor.assumeIsolated { DictationController.applyDockPolicy() }
        }
    }

    /// Keep running in the menu bar after the main window is closed.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Opening Vocally again, e.g. from Finder or Spotlight, shows the main window. Without a Dock icon there's nothing else to click.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        sender.activate(ignoringOtherApps: true)
        if !flag {
            for window in sender.windows where window.identifier?.rawValue == "main" {
                window.makeKeyAndOrderFront(nil)
                return false
            }
        }
        return true
    }
}
