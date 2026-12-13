import SwiftUI
import AppKit
import PostwomanCore

enum ThemePreference: String, CaseIterable, Identifiable {
    case system = "System"
    case light = "Light"
    case dark = "Dark"

    var id: String { rawValue }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    var iconName: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max"
        case .dark: return "moon"
        }
    }
}

extension HTTPMethod {
    var badgeColor: Color {
        switch self {
        case .get: return Color(red: 0.16, green: 0.67, blue: 0.44)
        case .post: return Color(red: 0.90, green: 0.56, blue: 0.15)
        case .put: return Color(red: 0.22, green: 0.52, blue: 0.92)
        case .patch: return Color(red: 0.62, green: 0.40, blue: 0.88)
        case .delete: return Color(red: 0.88, green: 0.29, blue: 0.29)
        case .head: return Color(red: 0.16, green: 0.65, blue: 0.72)
        case .options: return Color.secondary
        }
    }
}

extension RequestKind {
    /// Colour of the WS badge, apart from every HTTP method's.
    static let webSocketColor = Color(red: 0.85, green: 0.33, blue: 0.62)
}

extension APIRequest {
    /// "WS" for a WebSocket request, otherwise its method.
    var badgeText: String { kind == .webSocket ? "WS" : method.rawValue }
    var badgeColor: Color { kind == .webSocket ? RequestKind.webSocketColor : method.badgeColor }
}

extension HTTPResponse {
    var statusBadgeColor: Color {
        if isError { return Color(red: 0.88, green: 0.29, blue: 0.29) }
        switch statusCode {
        case 200..<300: return Color(red: 0.16, green: 0.67, blue: 0.44)
        case 300..<400: return Color(red: 0.22, green: 0.52, blue: 0.92)
        case 400..<500: return Color(red: 0.90, green: 0.56, blue: 0.15)
        case 500..<600: return Color(red: 0.88, green: 0.29, blue: 0.29)
        default: return Color.secondary
        }
    }
}

func statusCodeColor(_ code: Int) -> Color {
    switch code {
    case 200..<300: return Color(red: 0.16, green: 0.67, blue: 0.44)
    case 300..<400: return Color(red: 0.22, green: 0.52, blue: 0.92)
    case 400..<500: return Color(red: 0.90, green: 0.56, blue: 0.15)
    case 500..<600: return Color(red: 0.88, green: 0.29, blue: 0.29)
    default: return Color.secondary
    }
}

/// Background colours. Light mode keeps the system colours; dark mode is darker and slightly
/// cool, like Xcode, instead of AppKit's flat grey.
enum Palette {
    /// Where content is edited and read: request, response, console. Xcode's editor background.
    static let canvas = Color(nsColor: canvasNS)
    /// Bars and the window around the content: toolbar, tab bar.
    static let chrome = Color(nsColor: chromeNS)
    /// The collections and history list.
    static let sidebar = Color(nsColor: sidebarNS)

    static let canvasNS = dynamic(dark: NSColor(srgbRed: 0.118, green: 0.118, blue: 0.137, alpha: 1),
                                  light: .windowBackgroundColor)
    static let chromeNS = dynamic(dark: NSColor(srgbRed: 0.149, green: 0.149, blue: 0.169, alpha: 1),
                                  light: .windowBackgroundColor)
    static let sidebarNS = dynamic(dark: NSColor(srgbRed: 0.133, green: 0.133, blue: 0.153, alpha: 1),
                                   light: .windowBackgroundColor)

    private static func dynamic(dark: NSColor, light: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }
}
