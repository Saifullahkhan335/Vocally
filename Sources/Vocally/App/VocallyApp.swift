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
            SettingsView()
                .environmentObject(controller)
                .frame(width: 520)
                .padding(20)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Keep running in the menu bar after the main window is closed.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            for window in sender.windows where window.identifier?.rawValue == "main" {
                window.makeKeyAndOrderFront(nil)
                return false
            }
        }
        return true
    }
}
