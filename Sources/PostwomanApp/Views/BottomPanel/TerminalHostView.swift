import SwiftUI
import AppKit
import SwiftTerm

/// Hosts the session's long-lived terminal view. The view is re-parented, never recreated, so
/// hiding the panel or switching to the console leaves the shell running.
struct TerminalHostView: NSViewRepresentable {
    let session: TerminalSession
    @Environment(\.colorScheme) private var colorScheme

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        container.wantsLayer = true
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        let terminal = session.ensureStarted() // reading `view` here also re-runs this after a restart
        if terminal.superview !== container {
            container.subviews.forEach { $0.removeFromSuperview() }
            terminal.removeFromSuperview()
            // Constraints, not a frame: the container is still zero-sized on the first update.
            terminal.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(terminal)
            NSLayoutConstraint.activate([
                terminal.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 6),
                terminal.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -6),
                terminal.topAnchor.constraint(equalTo: container.topAnchor, constant: 4),
                terminal.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -4),
            ])
            DispatchQueue.main.async { session.focus() }
        }
        session.applyAppearance(dark: colorScheme == .dark)
        container.layer?.backgroundColor = terminal.nativeBackgroundColor.cgColor
    }

    static func dismantleNSView(_ container: NSView, coordinator: ()) {
        container.subviews.forEach { $0.removeFromSuperview() }
    }
}
