import AppKit
import Observation
import SwiftTerm

/// The embedded shell behind the bottom panel's Terminal tab.
///
/// The terminal view and its process live here rather than in a SwiftUI view, so the shell keeps
/// running (history, cwd, a running `tail -f`) while the panel is hidden or showing the console.
@Observable
@MainActor
final class TerminalSession: NSObject {
    /// Replaced on restart; the hosting view swaps it in.
    private(set) var view: LocalProcessTerminalView?
    private(set) var isRunning = false
    /// Window title set by the shell (usually `user@host: cwd`), shown in the panel header.
    private(set) var title = ""

    @ObservationIgnored private var appearanceIsDark: Bool?

    /// Returns the live terminal view, starting the shell the first time.
    func ensureStarted() -> LocalProcessTerminalView {
        if let view { return view }
        return start()
    }

    func restart() {
        view?.processDelegate = nil
        if isRunning, let view { Self.hangUp(view) }
        view = nil
        isRunning = false
        title = ""
        _ = start()
    }

    func terminate() {
        guard isRunning, let view else { return }
        view.processDelegate = nil
        Self.hangUp(view)
        isRunning = false
    }

    /// Ends the shell the way closing a Terminal window does. An interactive shell ignores the
    /// SIGTERM that `terminate()` sends; on SIGHUP it exits and hangs up its jobs, so `cmd &`
    /// started in it doesn't outlive a restart.
    private static func hangUp(_ view: LocalProcessTerminalView) {
        let pid = view.process.shellPid
        if pid > 0 { kill(pid, SIGHUP) }
        view.terminate() // marks the session as ending; releasing the view escalates to SIGKILL
    }

    /// Inserts text at the prompt without running it (bracketed paste), so the user can review it first.
    func paste(_ text: String) {
        let terminal = ensureStarted()
        #if compiler(>=6.2)
        terminal.pasteText(text)
        #else
        // Xcode 16 can only resolve SwiftTerm 1.21 (1.99 needs Swift 6.2), which has no `pasteText`:
        // send the text the way its clipboard paste does, bracketed when the shell asked for it.
        let clean = text.replacingOccurrences(of: "\u{1b}", with: "")
        let payload = terminal.getTerminal().bracketedPasteMode ? "\u{1b}[200~\(clean)\u{1b}[201~" : clean
        terminal.send(data: Array(payload.utf8)[...])
        #endif
        focus()
    }

    func focus() {
        guard let view, let window = view.window else { return }
        window.makeFirstResponder(view)
    }

    func applyAppearance(dark: Bool) {
        guard let view, appearanceIsDark != dark else { return }
        appearanceIsDark = dark
        if dark {
            view.nativeBackgroundColor = NSColor(srgbRed: 0.118, green: 0.118, blue: 0.137, alpha: 1)
            view.nativeForegroundColor = NSColor(calibratedWhite: 0.90, alpha: 1)
        } else {
            view.nativeBackgroundColor = NSColor(calibratedWhite: 0.995, alpha: 1)
            view.nativeForegroundColor = NSColor(calibratedWhite: 0.13, alpha: 1)
        }
        view.caretColor = .controlAccentColor
        view.selectedTextBackgroundColor = .selectedTextBackgroundColor
    }

    private func start() -> LocalProcessTerminalView {
        let terminal = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 240))
        terminal.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        terminal.optionAsMetaKey = false // keep ⌥ for typing characters like on a Mac keyboard
        terminal.processDelegate = self
        view = terminal
        appearanceIsDark = nil

        let shell = Self.userShell()
        var environment = Terminal.getEnvironmentVariables(termName: "xterm-256color", trueColor: true)
        environment.append("TERM_PROGRAM=RawdogHTTP")
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            // The login shell rebuilds PATH from /etc/paths; this only matters if it doesn't.
            environment.append("PATH=\(path)")
        }

        terminal.startProcess(
            executable: shell,
            args: [],
            environment: environment,
            execName: "-" + (shell as NSString).lastPathComponent, // leading "-" = login shell
            currentDirectory: FileManager.default.homeDirectoryForCurrentUser.path
        )
        isRunning = true
        return terminal
    }

    private static func userShell() -> String {
        if let shell = ProcessInfo.processInfo.environment["SHELL"], FileManager.default.isExecutableFile(atPath: shell) {
            return shell
        }
        if let entry = getpwuid(getuid()), let raw = entry.pointee.pw_shell {
            let shell = String(cString: raw)
            if FileManager.default.isExecutableFile(atPath: shell) { return shell }
        }
        return "/bin/zsh"
    }

    // MARK: - LocalProcessTerminalViewDelegate

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        guard source === view else { return }
        self.title = title
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        guard source === view else { return }
        isRunning = false
        let code = exitCode.map(String.init) ?? "signal"
        // Feed on the next turn: SwiftTerm asks hosts not to feed from inside its callbacks.
        Task { @MainActor in
            source.feed(text: "\r\n\u{1b}[2m[Process exited (\(code)). Press Restart to open a new shell.]\u{1b}[0m\r\n")
        }
    }
}

// SwiftTerm 1.99 marks the delegate @MainActor; 1.21, the newest Xcode 16 can resolve, does not.
#if compiler(>=6.2)
extension TerminalSession: LocalProcessTerminalViewDelegate {}
#else
extension TerminalSession: @preconcurrency LocalProcessTerminalViewDelegate {}
#endif
