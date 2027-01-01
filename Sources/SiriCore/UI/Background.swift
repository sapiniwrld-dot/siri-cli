import Foundation

/// The color behind the chat. The named ones follow the iMac G3 from 1998 and 1999.
public struct Background: Equatable, Sendable {
    public let title: String
    /// What is saved: a name or `#rrggbb`.
    public let key: String
    let red: Double, green: Double, blue: Double

    var rgb: Theme.RGB { (red, green, blue) }

    private init(_ title: String, _ red: Double, _ green: Double, _ blue: Double, key: String? = nil) {
        self.title = title
        self.key = key ?? title.lowercased()
        (self.red, self.green, self.blue) = (red, green, blue)
    }

    public static let all = [
        Background("White", 255, 255, 255), Background("Bondi Blue", 0, 149, 182), Background("Blueberry", 30, 96, 190), Background("Strawberry", 236, 72, 100),
        Background("Tangerine", 250, 140, 40), Background("Lime", 130, 200, 60), Background("Grape", 112, 62, 152), Background("Graphite", 88, 92, 98),
    ]

    /// Understands a name, the start of one such as "bondi", or a color as `#rrggbb`.
    public init?(choice: String) {
        let choice = choice.lowercased().trimmingCharacters(in: .whitespaces)
        if let found = Self.all.first(where: { !choice.isEmpty && ($0.key == choice || $0.key.hasPrefix(choice + " ")) }) { self = found; return }
        guard let match = choice.wholeMatch(of: /#?([0-9a-f]{6})/), let value = Int(match.1, radix: 16) else { return nil }
        self.init("#\(match.1)", Double(value >> 16), Double(value >> 8 & 255), Double(value & 255), key: "#\(match.1)")
    }

    /// Black or white text, whichever is easier to read. One of the two always reaches 4.5.
    var ink: Theme.RGB { contrast((0, 0, 0), rgb) >= contrast((255, 255, 255), rgb) ? (0, 0, 0) : (255, 255, 255) }

    /// Tells the terminal to use this background and a text color that fits.
    var escape: String {
        func hex(_ color: Theme.RGB) -> String { String(format: "#%02x%02x%02x", Int(color.r), Int(color.g), Int(color.b)) }
        return "\u{1B}]11;\(hex(rgb))\u{1B}\\\u{1B}]10;\(hex(ink))\u{1B}\\"
    }
    /// Gives the terminal its own colors back.
    static let restore = "\u{1B}]111\u{1B}\\\u{1B}]110\u{1B}\\"

    /// Moves a color toward the text color until it is readable here.
    func readable(_ color: Theme.RGB, at least: Double) -> Theme.RGB {
        var color = color
        for _ in 0..<20 where contrast(color, rgb) < least {
            color = (color.r + (ink.r - color.r) * 0.15, color.g + (ink.g - color.g) * 0.15, color.b + (ink.b - color.b) * 0.15)
        }
        return contrast(color, rgb) < least ? ink : color
    }
}

/// The contrast ratio from the WCAG: 1 is none, 21 is black on white.
func contrast(_ a: Theme.RGB, _ b: Theme.RGB) -> Double {
    func light(_ color: Theme.RGB) -> Double {
        func part(_ value: Double) -> Double { let v = value / 255; return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * part(color.r) + 0.7152 * part(color.g) + 0.0722 * part(color.b)
    }
    let (x, y) = (light(a), light(b))
    return (max(x, y) + 0.05) / (min(x, y) + 0.05)
}
