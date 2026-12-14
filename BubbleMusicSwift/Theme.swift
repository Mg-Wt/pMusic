import SwiftUI
import Combine

/// Design tokens from the RN `src/theme.ts`, supporting dark / light / system.
/// Views read via `@EnvironmentObject`-injected `Theme` (an ObservableObject),
/// so switching appearance re-renders every screen live.
final class Theme: ObservableObject {
    static let shared = Theme()

    enum Mode: String, CaseIterable, Identifiable {
        case dark = "暗色"
        case light = "亮色"
        case system = "跟随系统"
        var id: String { rawValue }
    }

    // MARK: - Published appearance

    @Published var mode: Mode {
        didSet {
            UserDefaults.standard.set(mode.rawValue, forKey: "appearanceMode")
            resolve()
        }
    }
    @Published private(set) var isDark: Bool = true

    private var cancellable: AnyCancellable?

    private init() {
        let saved = UserDefaults.standard.string(forKey: "appearanceMode")
        mode = Mode(rawValue: saved ?? "") ?? .dark
        resolve()
        // Follow system scheme changes when mode == .system
        cancellable = NotificationCenter.default
            .publisher(for: NSNotification.Name("UISystemColorSchemeChanged"))
            .sink { [weak self] _ in self?.resolve() }
    }

    /// Use inside views to observe the system scheme for `.system` mode.
    func resolve(withScheme scheme: ColorScheme? = nil) {
        switch mode {
        case .dark: isDark = true
        case .light: isDark = false
        case .system:
            if let scheme { isDark = scheme == .dark }
            // else keep last value; RootView re-resolves with the real scheme.
        }
        objectWillChange.send()
    }

    // MARK: - Palette (dark values = shipped RN dark theme)

    // Accent
    var accent: Color { isDark ? Color(hex: "#4ADE80") : Color(hex: "#22B75C") }
    var accentGradient: LinearGradient {
        LinearGradient(
            colors: isDark ? [Color(hex: "#5BE38B"), Color(hex: "#34D399")]
                           : [Color(hex: "#4ADE80"), Color(hex: "#22C55E")],
            startPoint: .topLeading, endPoint: .bottomTrailing
        )
    }
    var onAccent: Color { isDark ? Color(hex: "#0B1F13") : .white }
    var accentPurple: Color { isDark ? Color(hex: "#A78BFA") : Color(hex: "#8B5CF6") }
    var accentGold: Color { isDark ? Color(hex: "#FBBF24") : Color(hex: "#F59E0B") }
    var accentBlue: Color { isDark ? Color(hex: "#3B82F6") : Color(hex: "#3B82F6") }

    // Surfaces
    var page: Color { isDark ? Color(hex: "#2C2C2E") : Color(hex: "#EDEDEF") }
    var panel: Color { isDark ? Color(hex: "#161618") : .white }
    var panelStrong: Color { isDark ? Color(hex: "#1F1F21") : .white }
    var nav: Color { isDark ? Color(hex: "#1F1F21") : .white }
    var border: Color { isDark ? Color(hex: "#333336") : Color(hex: "#D8D8DC") }
    var borderLight: Color { isDark ? Color(hex: "#28282A") : Color(hex: "#E8E8EA") }

    // Text
    var text: Color { isDark ? Color(hex: "#F7F7F7") : Color(hex: "#1A1A1C") }
    var textSecondary: Color { isDark ? Color(hex: "#B9B9BD") : Color(hex: "#4A4A4F") }
    var textMuted: Color { isDark ? Color(hex: "#A1A1A7") : Color(hex: "#6D6D73") }

    // Status
    var danger: Color { Color(hex: "#EF4444") }
    var warning: Color { Color(hex: "#F59E0B") }
    var success: Color { Color(hex: "#22C55E") }

    // Radius (src/theme.ts scale)
    static let radiusSM: CGFloat = 10
    static let radiusMD: CGFloat = 16
    static let radiusLG: CGFloat = 20
    static let radiusXL: CGFloat = 24
}

extension Color {
    init(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)
        let a, r, g, b: UInt64
        switch hex.count {
        case 3:  (a, r, g, b) = (255, (int / 100) * 17, ((int / 10) % 10) * 17, (int % 10) * 17)
        case 6:  (a, r, g, b) = (255, (int >> 16) & 0xFF, (int >> 8) & 0xFF, int & 0xFF)
        case 8:  (a, r, g, b) = ((int >> 24) & 0xFF, (int >> 16) & 0xFF, (int >> 8) & 0xFF, int & 0xFF)
        default: (a, r, g, b) = (255, 0, 0, 0)
        }
        self.init(.sRGB, red: Double(r) / 255, green: Double(g) / 255,
                  blue: Double(b) / 255, opacity: Double(a) / 255)
    }
}
