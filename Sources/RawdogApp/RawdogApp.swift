import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Set by scripted debug runs (screenshots): open behind everything without stealing focus.
    private let launchesInBackground = ProcessInfo.processInfo.environment["RAWDOG_BACKGROUND_LAUNCH"] == "1"

    func applicationDidFinishLaunching(_ notification: Notification) {
        if launchesInBackground {
            NSApp.setActivationPolicy(.accessory) // no Dock icon, no activation
            // SwiftUI shows the window around launch; keep pushing it behind other apps' windows
            // until it has settled. `screencapture -l` still captures a covered window.
            Task { @MainActor in
                for _ in 0..<10 {
                    NSApp.windows.filter(\.isVisible).forEach { $0.orderBack(nil) }
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
            return
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct RawdogApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var appState: AppState

    init() {
        // `build_app.sh` renders the app icon with the app's own mascot drawing.
        let arguments = CommandLine.arguments
        if let flag = arguments.firstIndex(of: "--render-icon"), flag + 1 < arguments.count {
            do {
                try IconRenderer.writeICNS(to: arguments[flag + 1])
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("Couldn't write the icon: \(error.localizedDescription)\n".utf8))
                exit(1)
            }
        }

        // Before the first window creates its scroll views.
        ThinScroller.installAppWide()

        // Before AppState reads its settings.
        LegacySettings.migrateIfNeeded()
        _appState = State(initialValue: AppState())

        // AppKit's AutoFill heuristics launch a per-app "AutoFill" XPC helper
        // (SafariPlatformSupport.Helper) as soon as an NSTextView takes focus, to offer
        // passwords and contacts. URLs, headers and JSON bodies never need that, so turn
        // the heuristics off. Registered (not set) so `defaults write` can still override it.
        UserDefaults.standard.register(defaults: [
            "NSAutoFillHeuristicsEnabled": false,
            // The View menu has our own full-screen item (⌃⌘F); don't let AppKit add a second one.
            "NSFullScreenMenuItemEverywhere": false,
        ])
    }

    var body: some Scene {
        WindowGroup("Rawdog HTTP") {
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

                Button("New WebSocket Tab") {
                    appState.newWebSocketTab()
                }
                .keyboardShortcut("t", modifiers: [.command, .option])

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
                    appState.presentedSheet = .importRequest
                }
                .keyboardShortcut("i", modifiers: .command)
            }

            CommandGroup(after: .pasteboard) {
                Divider()
                Menu("Find") {
                    Button("Find…") { CodeFind.perform(.showFindInterface) }
                        .keyboardShortcut("f", modifiers: .command)
                    Button("Find and Replace…") { CodeFind.perform(.showReplaceInterface) }
                        .keyboardShortcut("f", modifiers: [.command, .option])
                    Button("Find Next") { CodeFind.perform(.nextMatch) }
                        .keyboardShortcut("g", modifiers: .command)
                    Button("Find Previous") { CodeFind.perform(.previousMatch) }
                        .keyboardShortcut("g", modifiers: [.command, .shift])
                    Button("Use Selection for Find") { CodeFind.perform(.setSearchString) }
                }
            }

            CommandMenu("Request") {
                Button(appState.primaryActionTitle) {
                    appState.sendOrCancelActiveRequest()
                }
                .keyboardShortcut(.return, modifiers: .command)

                Button("Focus URL Bar") {
                    appState.urlFocusTrigger += 1
                }
                .keyboardShortcut("l", modifiers: .command)

                Button("Quick Switcher") {
                    appState.presentedSheet = .quickSwitcher
                }
                .keyboardShortcut("k", modifiers: .command)

                Divider()

                Button("Manage Environments…") {
                    appState.presentedSheet = .environments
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

                Button("Toggle Full Screen") {
                    guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
                    window.collectionBehavior.insert(.fullScreenPrimary)
                    window.toggleFullScreen(nil)
                }
                .keyboardShortcut("f", modifiers: [.command, .control])

                Divider()
            }
        }

        Settings {
            SettingsView()
                .environment(appState)
        }
    }
}
