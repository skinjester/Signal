import SwiftUI
import AppKit

struct RGB {
    let r: CGFloat, g: CGFloat, b: CGFloat
    init(_ hex: UInt32) {
        r = CGFloat((hex >> 16) & 0xFF) / 255
        g = CGFloat((hex >> 8) & 0xFF) / 255
        b = CGFloat(hex & 0xFF) / 255
    }
    init(white: CGFloat) { r = white; g = white; b = white }
    init(r: CGFloat, g: CGFloat, b: CGFloat) { self.r = r; self.g = g; self.b = b }
    func mix(_ other: RGB, _ t: CGFloat) -> RGB {
        RGB(r: r + (other.r - r) * t, g: g + (other.g - g) * t, b: b + (other.b - b) * t)
    }
    var luminance: CGFloat {
        func linear(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }
    func contrast(_ other: RGB) -> CGFloat {
        let a = luminance, b = other.luminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
    var ns: NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: 1) }
    var color: Color { Color(.sRGB, red: r, green: g, blue: b) }
}

struct ThemeVariant {
    let background: RGB
    let ink: RGB
    let accent: RGB
    var tint: RGB? = nil
    // Each level maps to a WCAG contrast ratio against the background, so every theme reads alike.
    private static let curve: [(CGFloat, CGFloat)] = [
        (0.067, 1), (0.09, 1.06), (0.12, 1.13), (0.17, 1.32), (0.30, 2.6),
        (0.50, 5.8), (0.62, 7.6), (0.75, 10.5), (0.92, 15), (1, 17)
    ]
    static func target(_ level: CGFloat) -> CGFloat {
        guard let first = curve.first, level > first.0 else { return 1 }
        for (a, b) in zip(curve, curve.dropFirst()) where level <= b.0 {
            return a.1 + (b.1 - a.1) * (level - a.0) / (b.0 - a.0)
        }
        return curve.last!.1
    }
    private func blend(_ toward: RGB, ratio: CGFloat) -> RGB {
        if toward.contrast(background) <= ratio { return toward }
        var low: CGFloat = 0, high: CGFloat = 1
        for _ in 0..<18 {
            let mid = (low + high) / 2
            if background.mix(toward, mid).contrast(background) < ratio { low = mid } else { high = mid }
        }
        return background.mix(toward, high)
    }
    func shade(_ level: CGFloat) -> RGB {
        var ratio = Self.target(level)
        // Colored backgrounds have less headroom, so the upper range is fitted to what they allow.
        let available = ink.contrast(background)
        if available < 17 && ratio > 5.8 {
            ratio = 5.8 + (ratio - 5.8) * max(0, available - 5.8) / (17 - 5.8)
        }
        guard let tint else { return blend(ink, ratio: ratio) }
        // Use the most saturated tint that still reaches the target contrast.
        let strength: CGFloat = 0.9 - 0.55 * min(1, max(0, (level - 0.2) / 0.72))
        var t = strength
        while t > 0 {
            let candidate = ink.mix(tint, t)
            if candidate.contrast(background) >= ratio { return blend(candidate, ratio: ratio) }
            t -= 0.05
        }
        return blend(ink, ratio: ratio)
    }
    func signal(_ level: CGFloat) -> RGB {
        let neutral = accent.r == ink.r && accent.g == ink.g && accent.b == ink.b
        if neutral { return shade(level) }
        let ceiling = min(accent.contrast(background), 12)
        let floor = min(ceiling, max(5.5, ceiling * 0.75))
        let t = min(1, max(0, (level - 0.62) / 0.30))
        return blend(accent, ratio: floor + (ceiling - floor) * t)
    }
}

enum Theme: String, CaseIterable, Identifiable {
    case mono, phosphor, amber, ocean, dusk, cobalt, tangerine, crimson, slate
    var id: String { rawValue }
    var name: String {
        switch self {
        case .mono: return "Mono"
        case .phosphor: return "Phosphor"
        case .amber: return "Amber"
        case .ocean: return "Ocean"
        case .dusk: return "Dusk"
        case .cobalt: return "Cobalt"
        case .tangerine: return "Tangerine"
        case .crimson: return "Crimson"
        case .slate: return "Slate"
        }
    }
    var summary: String {
        switch self {
        case .mono: return "Neutral grayscale"
        case .phosphor: return "Green instrument display"
        case .amber: return "Warm amber readouts"
        case .ocean: return "Cool blue tones"
        case .dusk: return "Soft violet tones"
        case .cobalt: return "Bold blue background"
        case .tangerine: return "Warm orange background"
        case .crimson: return "Deep red background"
        case .slate: return "Restrained blue-gray"
        }
    }
    var dark: ThemeVariant {
        switch self {
        case .mono: return ThemeVariant(background: RGB(white: 0.067), ink: RGB(white: 1), accent: RGB(white: 1))
        case .phosphor: return ThemeVariant(background: RGB(0x04150A), ink: RGB(0xE6FFEE), accent: RGB(0x3DF57E), tint: RGB(0x5CFF96))
        case .amber: return ThemeVariant(background: RGB(0x170E02), ink: RGB(0xFFF3E0), accent: RGB(0xFFAE2E), tint: RGB(0xFFC266))
        case .ocean: return ThemeVariant(background: RGB(0x03101F), ink: RGB(0xE8F3FF), accent: RGB(0x4FB4FF), tint: RGB(0x7CC8FF))
        case .dusk: return ThemeVariant(background: RGB(0x10091C), ink: RGB(0xF4EEFF), accent: RGB(0xB99AFF), tint: RGB(0xCDB6FF))
        case .cobalt: return ThemeVariant(background: RGB(0x0A2F7A), ink: RGB(white: 1), accent: RGB(0x8FE3FF))
        case .tangerine: return ThemeVariant(background: RGB(0x6E2E00), ink: RGB(white: 1), accent: RGB(0xFFD27A))
        case .crimson: return ThemeVariant(background: RGB(0x6A0F2C), ink: RGB(white: 1), accent: RGB(0xFFC2A8))
        case .slate: return ThemeVariant(background: RGB(0x1E252E), ink: RGB(0xF2F5F8), accent: RGB(0xA9BED3), tint: RGB(0xB4C4D6))
        }
    }
    var light: ThemeVariant {
        switch self {
        case .mono: return ThemeVariant(background: RGB(white: 0.975), ink: RGB(white: 0), accent: RGB(white: 0))
        case .phosphor: return ThemeVariant(background: RGB(0xE8F8EC), ink: RGB(0x00140A), accent: RGB(0x005E26), tint: RGB(0x00803A))
        case .amber: return ThemeVariant(background: RGB(0xFFF3DC), ink: RGB(0x170E00), accent: RGB(0x7A4200), tint: RGB(0xA35A00))
        case .ocean: return ThemeVariant(background: RGB(0xE6F2FF), ink: RGB(0x000F1F), accent: RGB(0x004C98), tint: RGB(0x0068CC))
        case .dusk: return ThemeVariant(background: RGB(0xF2EBFF), ink: RGB(0x0E061C), accent: RGB(0x522EAA), tint: RGB(0x6E3FE0))
        case .cobalt: return ThemeVariant(background: RGB(0xA8CBFF), ink: RGB(white: 0), accent: RGB(0x00308A))
        case .tangerine: return ThemeVariant(background: RGB(0xFFBE5C), ink: RGB(white: 0), accent: RGB(0x5A2400))
        case .crimson: return ThemeVariant(background: RGB(0xFFB8C6), ink: RGB(white: 0), accent: RGB(0x7A0026))
        case .slate: return ThemeVariant(background: RGB(0xE3E8EE), ink: RGB(0x0B1016), accent: RGB(0x34485E), tint: RGB(0x3E5268))
        }
    }
}

enum AppearanceMode: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var name: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }
    var appearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

final class Palette {
    let theme: Theme
    private var shades: [CGFloat: NSColor] = [:]
    private var signals: [CGFloat: NSColor] = [:]
    init(_ theme: Theme) { self.theme = theme }
    private func dynamic(_ light: RGB, _ dark: RGB) -> NSColor {
        let l = light.ns, d = dark.ns
        return NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? d : l
        }
    }
    func shade(_ level: CGFloat) -> NSColor {
        if let cached = shades[level] { return cached }
        let color = dynamic(theme.light.shade(level), theme.dark.shade(level))
        shades[level] = color
        return color
    }
    func signal(_ level: CGFloat) -> NSColor {
        if let cached = signals[level] { return cached }
        let color = dynamic(theme.light.signal(level), theme.dark.signal(level))
        signals[level] = color
        return color
    }
}

final class ThemeStore: ObservableObject {
    static let shared = ThemeStore()
    private static let key = "signal.theme"
    private static let modeKey = "signal.appearance"
    @Published private(set) var theme: Theme
    @Published private(set) var mode: AppearanceMode
    private(set) var palette: Palette
    private init() {
        let stored = UserDefaults.standard.string(forKey: Self.key) ?? ""
        let renamed = ["forest": "tangerine", "teal": "slate"]
        let saved = Theme(rawValue: renamed[stored] ?? stored) ?? .mono
        theme = saved
        mode = UserDefaults.standard.string(forKey: Self.modeKey).flatMap(AppearanceMode.init(rawValue:)) ?? .system
        palette = Palette(saved)
    }
    func select(_ next: Theme) {
        guard next != theme else { return }
        palette = Palette(next)
        UserDefaults.standard.set(next.rawValue, forKey: Self.key)
        theme = next
    }
    func select(_ next: AppearanceMode) {
        mode = next
        UserDefaults.standard.set(next.rawValue, forKey: Self.modeKey)
        applyAppearance()
    }
    func applyAppearance() { NSApp.appearance = mode.appearance }
}

func shadeNS(_ level: CGFloat) -> NSColor { ThemeStore.shared.palette.shade(level) }
func shade(_ level: CGFloat) -> Color { Color(nsColor: shadeNS(level)) }
func signal(_ level: CGFloat) -> Color { Color(nsColor: ThemeStore.shared.palette.signal(level)) }

var bg: Color { shade(0.067) }
var panel: Color { shade(0.09) }
var primary: Color { shade(0.92) }
var active: Color { shade(0.75) }
var idle: Color { shade(0.50) }
var faint: Color { shade(0.30) }
var grid: Color { shade(0.15) }
