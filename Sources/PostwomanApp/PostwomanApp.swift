import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct PostwomanApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var appState = AppState()

    init() {
        // AppKit's AutoFill heuristics launch a per-app "AutoFill" XPC helper
        // (SafariPlatformSupport.Helper) as soon as an NSTextView takes focus, to offer
        // passwords and contacts. URLs, headers and JSON bodies never need that, so turn
        // the heuristics off. Registered (not set) so `defaults write` can still override it.
        UserDefaults.standard.register(defaults: ["NSAutoFillHeuristicsEnabled": false])
    }

    var body: some Scene {
        WindowGroup("Postwoman") {
            MainWindowView()
                .environment(appState)
                .frame(minWidth: 960, minHeight: 620)
        }
        .defaultSize(width: 1240, height: 780)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Request Tab") {
                    appState.newTab()
                    appState.urlFocusTrigger += 1
                }
                .keyboardShortcut("t", modifiers: .command)

                Button("Close Tab") {
                    if let id = appState.activeTabID {
                        appState.closeTab(id)
                    }
                }
                .keyboardShortcut("w", modifiers: .command)

                Divider()

                Button("Save Request") {
                    appState.saveActiveRequest()
                }
                .keyboardShortcut("s", modifiers: .command)

                Button("Import cURL or Postman…") {
                    appState.showImportSheet = true
                }
                .keyboardShortcut("i", modifiers: .command)
            }

            CommandMenu("Request") {
                Button(appState.isActiveTabLoading ? "Cancel Request" : "Send Request") {
                    appState.sendOrCancelActiveRequest()
                }
                .keyboardShortcut(.return, modifiers: .command)

                Button("Focus URL Bar") {
                    appState.urlFocusTrigger += 1
                }
                .keyboardShortcut("l", modifiers: .command)

                Button("Quick Switcher") {
                    appState.showQuickSwitcher = true
                }
                .keyboardShortcut("k", modifiers: .command)

                Divider()

                Button("Manage Environments…") {
                    appState.showEnvironmentsSheet = true
                }
                .keyboardShortcut("e", modifiers: .command)

                Button("Toggle Split Layout") {
                    appState.toggleLayout()
                }
                .keyboardShortcut("\\", modifiers: .command)
            }

            CommandGroup(after: .toolbar) {
                Button(appState.isBottomPanelVisible && appState.bottomPanelTab == .console ? "Hide Console" : "Show Console") {
                    appState.toggleBottomPanel(.console)
                }
                .keyboardShortcut("c", modifiers: [.command, .option])

                Button(appState.isBottomPanelVisible && appState.bottomPanelTab == .terminal ? "Hide Terminal" : "Show Terminal") {
                    appState.toggleBottomPanel(.terminal)
                }
                .keyboardShortcut("`", modifiers: .control)

                Button("Clear Console") {
                    appState.console.clear()
                }
                .keyboardShortcut("k", modifiers: [.command, .option])

                Divider()
            }
        }
    }
}
