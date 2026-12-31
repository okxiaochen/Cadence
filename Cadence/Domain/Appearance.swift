import Foundation

/// What the window looks like behind its content.
struct BackgroundAppearance: Equatable {
    var style: BackgroundStyle
    /// 0 = clear glass, 1 = solid. Only meaningful when translucent.
    var opacity: Double

    var isTranslucent: Bool { style != .solid }

    /// Never fully clear: text over a bare desktop is unreadable, so the slider
    /// bottoms out at a thin wash rather than at nothing.
    var washOpacity: Double {
        let amount = min(1, max(0, opacity))
        return 0.12 + amount * 0.88
    }
}

enum BackgroundStyle: String, CaseIterable, Identifiable {
    case solid, frosted, vibrant, glass

    var id: String { rawValue }

    var title: String {
        switch self {
        case .solid: "Solid"
        case .frosted: "Frosted"
        case .vibrant: "Vibrant"
        case .glass: "Glass"
        }
    }
}

/// Whether the app follows the system appearance or pins one.
///
/// Applied to `NSApp` rather than to a view: a SwiftUI `.preferredColorScheme`
/// reaches the view tree but leaves the titlebar, menus and every panel we open
/// on the system setting, which looks broken rather than deliberate.
enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}
