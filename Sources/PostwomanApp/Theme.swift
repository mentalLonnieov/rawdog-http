import SwiftUI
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
