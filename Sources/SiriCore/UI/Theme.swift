import Foundation

/// A finished terminal line and how many columns it takes.
struct Line: Equatable {
    var ansi: String
    var width: Int
    static let empty = Line(ansi: "", width: 0)
    static func + (a: Line, b: Line) -> Line { Line(ansi: a.ansi + b.ansi, width: a.width + b.width) }
}

/// Colors and drawing. The look is original: a gradient and a round orb.
struct Theme: Sendable {
    /// `mono` keeps bold, dim and the red and green of changes, but no gradient.
    enum Color: Sendable { case none, mono, indexed, full }
    typealias RGB = (r: Double, g: Double, b: Double)

    let color: Color
    static let stops: [RGB] = [(10, 132, 255), (191, 90, 242), (255, 55, 95), (255, 159, 10), (255, 55, 95), (191, 90, 242)]

    init(color: Color) { self.color = color }

    init(look: Settings.Look) {
        let detected = Self.detect()
        color = look == .mono && detected != .none ? .mono : detected
    }

    static func detect(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> Color {
        if environment["NO_COLOR"] != nil || environment["TERM"] == "dumb" { return .none }
        return ["truecolor", "24bit"].contains(environment["COLORTERM"]) ? .full : .indexed
    }

    /// The gradient repeats every 1.0.
    static func gradient(_ position: Double) -> RGB {
        let scaled = (position - position.rounded(.down)) * Double(stops.count)
        let index = min(Int(scaled), stops.count - 1), part = scaled - Double(index)
        let a = stops[index], b = stops[(index + 1) % stops.count]
        return (a.r + (b.r - a.r) * part, a.g + (b.g - a.g) * part, a.b + (b.b - a.b) * part)
    }

    private func code(_ rgb: RGB, background: Bool = false) -> String {
        let base = background ? 48 : 38
        switch color {
        case .none, .mono: return ""
        case .full: return "\u{1B}[\(base);2;\(Int(rgb.r));\(Int(rgb.g));\(Int(rgb.b))m"
        case .indexed:
            let level = { (value: Double) in Int((value / 255 * 5).rounded()) }
            return "\u{1B}[\(base);5;\(16 + 36 * level(rgb.r) + 6 * level(rgb.g) + level(rgb.b))m"
        }
    }

    private var reset: String { color == .none ? "" : "\u{1B}[0m" }

    /// Untrusted text is made safe here, so every line on screen passes through it.
    func text(_ text: String, _ style: Style? = nil) -> Line {
        let safe = sanitize(text.replacing("\t", with: "    ")).replacing("\n", with: " ")
        guard let style, color != .none else { return Line(ansi: safe, width: SiriCore.width(safe)) }
        return Line(ansi: "\u{1B}[\(style.rawValue)m\(safe)\u{1B}[0m", width: SiriCore.width(safe))
    }

    /// Text with the gradient running across `span` columns.
    func glow(_ text: String, from start: Int = 0, span: Int, phase: Double = 0, bold: Bool = false) -> Line {
        let safe = sanitize(text)
        guard color != .none else { return Line(ansi: safe, width: SiriCore.width(safe)) }
        var out = bold ? "\u{1B}[1m" : "", column = start
        for character in safe {
            out += code(Self.gradient(Double(column) / Double(max(1, span)) * 0.6 + phase)) + String(character)
            column += SiriCore.width(character)
        }
        return Line(ansi: out + reset, width: column - start)
    }

    static let orbFrames = ["◌", "○", "◎", "◉", "●", "◉", "◎", "○"]

    func orb(phase: Double, busy: Bool) -> Line {
        let frame = busy ? Self.orbFrames[Int(phase * 16) % Self.orbFrames.count] : "◉"
        return glow(frame, span: 1, phase: phase)
    }

    /// The large symbol: a ring with a wave across it, drawn with braille dots.
    /// Each character holds 2 by 4 dots, which keeps the thin lines smooth.
    func symbol(rows: Int) -> [Line] {
        let size = Double(rows * 4), radius = size / 2
        func isInk(_ x: Int, _ y: Int) -> Bool {
            let dx = (Double(x) + 0.5 - radius) / radius, dy = (Double(y) + 0.5 - radius) / radius
            let distance = (dx * dx + dy * dy).squareRoot()
            if distance > 1 { return false }
            let wave = 0.1 - 0.17 * cos((dx + 0.3) * .pi / 0.9)
            return distance > 0.83 || abs(dy - wave) < 0.1
        }
        let bits = [[0x01, 0x08], [0x02, 0x10], [0x04, 0x20], [0x40, 0x80]]
        return (0..<rows).map { row in
            var line = Line.empty
            for column in 0..<rows * 2 {
                var dots = 0
                for y in 0..<4 { for x in 0..<2 where isInk(column * 2 + x, row * 4 + y) { dots |= bits[y][x] } }
                guard dots != 0, let scalar = Unicode.Scalar(0x2800 + dots) else { line = line + text(" "); continue }
                line = line + glow(String(scalar), from: column + row, span: rows * 3)
            }
            return line
        }
    }

    /// A rounded box with a gradient border. Each row must fit `columns - 4`.
    func box(_ rows: [Line], title: String = "", columns: Int, phase: Double = 0) -> [Line] {
        let label = title.isEmpty ? "" : " \(fit(title, max(0, columns - 6))) "
        let top = "╭" + label + String(repeating: "─", count: max(0, columns - 2 - width(sanitize(label)))) + "╮"
        let bottom = "╰" + String(repeating: "─", count: columns - 2) + "╯"
        let left = glow("│ ", span: columns, phase: phase)
        let right = glow(" │", from: columns - 2, span: columns, phase: phase)
        return [glow(top, span: columns, phase: phase)]
            + rows.map { left + $0 + Line(ansi: String(repeating: " ", count: max(0, columns - 4 - $0.width)), width: max(0, columns - 4 - $0.width)) + right }
            + [glow(bottom, span: columns, phase: phase)]
    }
}
