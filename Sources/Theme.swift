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
    var ns: NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: 1) }
    var color: Color { Color(.sRGB, red: r, green: g, blue: b) }
}

struct ThemeVariant {
    let background: RGB
    let ink: RGB
    let accent: RGB
    // Levels follow the original dark palette, where 0.067 is the background and 1 is full contrast.
    private func amount(_ level: CGFloat) -> CGFloat { min(1, max(0, (level - 0.067) / (1 - 0.067))) }
    func shade(_ level: CGFloat) -> RGB { background.mix(ink, amount(level)) }
    func signal(_ level: CGFloat) -> RGB { background.mix(accent, amount(level)) }
}

enum Theme: String, CaseIterable, Identifiable {
    case mono, phosphor, amber, ocean, dusk
    var id: String { rawValue }
    var name: String {
        switch self {
        case .mono: return "Mono"
        case .phosphor: return "Phosphor"
        case .amber: return "Amber"
        case .ocean: return "Ocean"
        case .dusk: return "Dusk"
        }
    }
    var summary: String {
        switch self {
        case .mono: return "Neutral grayscale"
        case .phosphor: return "Green instrument display"
        case .amber: return "Warm amber readouts"
        case .ocean: return "Cool blue tones"
        case .dusk: return "Soft violet tones"
        }
    }
    var dark: ThemeVariant {
        switch self {
        case .mono: return ThemeVariant(background: RGB(white: 0.067), ink: RGB(white: 1), accent: RGB(white: 1))
        case .phosphor: return ThemeVariant(background: RGB(0x0A140E), ink: RGB(0xCFF3DA), accent: RGB(0x5CF08F))
        case .amber: return ThemeVariant(background: RGB(0x17110A), ink: RGB(0xFFE6C2), accent: RGB(0xFFB547))
        case .ocean: return ThemeVariant(background: RGB(0x09121D), ink: RGB(0xD3E8FC), accent: RGB(0x5CB8FF))
        case .dusk: return ThemeVariant(background: RGB(0x130F1C), ink: RGB(0xE6DCFF), accent: RGB(0xB99CFF))
        }
    }
    var light: ThemeVariant {
        switch self {
        case .mono: return ThemeVariant(background: RGB(white: 0.965), ink: RGB(white: 0.04), accent: RGB(white: 0.04))
        case .phosphor: return ThemeVariant(background: RGB(0xEDF6EF), ink: RGB(0x0A2A16), accent: RGB(0x0F7A3A))
        case .amber: return ThemeVariant(background: RGB(0xFBF3E4), ink: RGB(0x2E1E06), accent: RGB(0xA65F00))
        case .ocean: return ThemeVariant(background: RGB(0xEBF3FB), ink: RGB(0x08203A), accent: RGB(0x0B63B6))
        case .dusk: return ThemeVariant(background: RGB(0xF3EEFB), ink: RGB(0x22153A), accent: RGB(0x6A45C4))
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
        let strength = theme == .mono ? level : 0.55 + 0.45 * level
        let color = dynamic(theme.light.signal(strength), theme.dark.signal(strength))
        signals[level] = color
        return color
    }
}

final class ThemeStore: ObservableObject {
    static let shared = ThemeStore()
    private static let key = "signal.theme"
    @Published private(set) var theme: Theme
    private(set) var palette: Palette
    private init() {
        let saved = UserDefaults.standard.string(forKey: Self.key).flatMap(Theme.init(rawValue:)) ?? .mono
        theme = saved
        palette = Palette(saved)
    }
    func select(_ next: Theme) {
        guard next != theme else { return }
        palette = Palette(next)
        UserDefaults.standard.set(next.rawValue, forKey: Self.key)
        theme = next
    }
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
