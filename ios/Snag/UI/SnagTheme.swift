#if canImport(UIKit)
import SwiftUI
import UIKit

/// Messenger appearance. Defaults come from the dashboard (Settings → Messenger); set `Snag.theme` to override.
public struct SnagTheme: Sendable {
    public var primary: Color?
    /// Text/icon color on top of `primary`.
    public var onPrimary: Color
    public var cornerRadius: CGFloat
    /// Force light/dark; nil follows the app.
    public var colorScheme: ColorScheme?

    public init(primary: Color? = nil, onPrimary: Color = .white, cornerRadius: CGFloat = 18, colorScheme: ColorScheme? = nil) {
        self.primary = primary; self.onPrimary = onPrimary; self.cornerRadius = cornerRadius; self.colorScheme = colorScheme
    }

    func resolvedPrimary(_ settings: SnagRemoteSettings) -> Color {
        primary ?? settings.theme["primary_color"]?.stringValue.flatMap(Color.init(snagHex:)) ?? Color(red: 0.31, green: 0.27, blue: 0.9)
    }

    func resolvedScheme(_ settings: SnagRemoteSettings) -> ColorScheme? {
        if let colorScheme { return colorScheme }
        switch settings.theme["appearance"]?.stringValue {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }
}

extension Color {
    init?(snagHex: String) {
        var s = snagHex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(red: Double((v >> 16) & 0xff) / 255, green: Double((v >> 8) & 0xff) / 255, blue: Double(v & 0xff) / 255)
    }
}

struct ThemeKey: EnvironmentKey {
    static let defaultValue = SnagTheme()
}
struct PrimaryKey: EnvironmentKey {
    static let defaultValue = Color(red: 0.31, green: 0.27, blue: 0.9)
}
extension EnvironmentValues {
    var snagTheme: SnagTheme { get { self[ThemeKey.self] } set { self[ThemeKey.self] = newValue } }
    var snagPrimary: Color { get { self[PrimaryKey.self] } set { self[PrimaryKey.self] = newValue } }
}
#endif
