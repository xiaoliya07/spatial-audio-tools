import SwiftUI

enum AppAppearance: String, CaseIterable, Identifiable {
    static let storageKey = "appAppearance"
    case system, dark, light
    var id: Self { self }
    var title: String {
        switch self {
        case .system: "跟随系统"
        case .dark: "深色"
        case .light: "浅色"
        }
    }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .dark: .dark
        case .light: .light
        }
    }
}

enum AppThemeAccent: String, CaseIterable, Identifiable {
    static let storageKey = "appThemeAccent"

    case system, blue, purple, pink, red, orange, green, teal, graphite

    var id: Self { self }

    var title: String {
        switch self {
        case .system: "跟随系统"
        case .blue: "蓝色"
        case .purple: "紫色"
        case .pink: "粉色"
        case .red: "红色"
        case .orange: "橙色"
        case .green: "绿色"
        case .teal: "青色"
        case .graphite: "石墨色"
        }
    }

    var color: Color? {
        switch self {
        case .system: nil
        case .blue: .blue
        case .purple: .purple
        case .pink: .pink
        case .red: .red
        case .orange: .orange
        case .green: .green
        case .teal: .teal
        case .graphite: .gray
        }
    }
}

/// Apply at every hosting root so split columns and the expanded monitor share the preference.
struct AppThemeModifier: ViewModifier {
    var appliesAppearance = true
    @AppStorage(AppThemeAccent.storageKey) private var accent = AppThemeAccent.system
    @AppStorage(AppAppearance.storageKey) private var appearance = AppAppearance.system

    func body(content: Content) -> some View {
        content
            .accentColor(accent.color)
            .tint(accent.color ?? Color(nsColor: .controlAccentColor))
            .preferredColorScheme(appliesAppearance ? appearance.colorScheme : nil)
    }
}
