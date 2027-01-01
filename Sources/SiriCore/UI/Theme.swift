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
    let stops: [RGB]
    var background: Background? = nil

    /// Used instead of the terminal's own colors when the background is changed.
    static let styleColors: [Style: RGB] = [.red: (255, 59, 48), .green: (40, 180, 70), .yellow: (230, 160, 0), .dim: (128, 128, 128)]

    static func stops(for look: Settings.Look) -> [RGB] {
        switch look {
        case .color, .mono: [(10, 132, 255), (191, 90, 242), (255, 55, 95), (255, 159, 10), (255, 55, 95), (191, 90, 242)]
        case .blue: [(10, 132, 255), (100, 210, 255), (64, 156, 255)]
        case .purple: [(191, 90, 242), (218, 143, 255), (125, 122, 255)]
        case .pink: [(255, 55, 95), (255, 130, 170), (255, 90, 130)]
        case .orange: [(255, 159, 10), (255, 214, 10), (255, 120, 40)]
        case .green: [(48, 209, 88), (102, 230, 190), (80, 200, 60)]
        }
    }

    init(color: Color) { self.color = color; stops = Self.stops(for: .color) }

    init(look: Settings.Look, background: Background? = nil) {
        self.background = background
        let detected = Self.detect()
        color = look == .mono && detected != .none ? .mono : detected
        stops = Self.stops(for: look)
    }

    static func detect(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> Color {
        if environment["NO_COLOR"] != nil || environment["TERM"] == "dumb" { return .none }
        return ["truecolor", "24bit"].contains(environment["COLORTERM"]) ? .full : .indexed
    }

    /// The gradient repeats every 1.0.
    func gradient(_ position: Double) -> RGB {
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
        if let background, color != .mono, let plain = Self.styleColors[style] {
            return Line(ansi: code(background.readable(plain, at: 4.5)) + safe + "\u{1B}[0m", width: SiriCore.width(safe))
        }
        return Line(ansi: "\u{1B}[\(style.rawValue)m\(safe)\u{1B}[0m", width: SiriCore.width(safe))
    }

    /// Text with the gradient running across `span` columns.
    func glow(_ text: String, from start: Int = 0, span: Int, phase: Double = 0, bold: Bool = false) -> Line {
        let safe = sanitize(text)
        guard color != .none else { return Line(ansi: safe, width: SiriCore.width(safe)) }
        var out = bold ? "\u{1B}[1m" : "", column = start
        for character in safe {
            let shade = gradient(Double(column) / Double(max(1, span)) * 0.6 + phase)
            out += code(background?.readable(shade, at: 3) ?? shade) + String(character)
            column += SiriCore.width(character)
        }
        return Line(ansi: out + reset, width: column - start)
    }

    static let orbFrames = ["◌", "○", "◎", "◉", "●", "◉", "◎", "○"]

    func orb(phase: Double, busy: Bool) -> Line {
        let frame = busy ? Self.orbFrames[Int(phase * 16) % Self.orbFrames.count] : "◉"
        return glow(frame, span: 1, phase: phase)
    }

    /// A picture drawn with half blocks. Empty when the terminal has no color.
    func picture(_ pixels: [[RGB]]) -> [Line] {
        // Pictures keep their colors in the black and white look.
        let theme = color == .mono ? Theme(color: Self.detect()) : self
        guard theme.color != .none else { return [] }
        return stride(from: 0, to: pixels.count - 1, by: 2).map { y in
            let row = zip(pixels[y], pixels[y + 1]).map { theme.code($0) + theme.code($1, background: true) + "▀" }.joined()
            return Line(ansi: row + "\u{1B}[0m", width: pixels[y].count)
        }
    }

    /// Two crossing waves that flow while the model works. Drawn with braille
    /// dots, 8 dots high over two rows, and calm at both ends.
    func waves(columns: Int, time: Double) -> [Line] {
        let width = columns * 2, middle = 3.5
        let bits = [[0x01, 0x08], [0x02, 0x10], [0x04, 0x20], [0x40, 0x80]]
        var dots = Array(repeating: Array(repeating: 0, count: columns), count: 2)
        for x in 0..<width {
            let place = Double(x) / Double(width - 1)
            let calm = pow(sin(place * .pi), 1.3), swell = 0.7 + 0.3 * sin(time * 2.1)
            for (waves, speed, offset) in [(1.6, 6.0, 0.0), (2.3, -4.5, 1.9)] {
                let y = middle + 3.4 * calm * swell * sin(place * waves * 2 * .pi + time * speed + offset)
                let row = min(7, max(0, Int(y.rounded())))
                dots[row / 4][x / 2] |= bits[row % 4][x % 2]
            }
        }
        return dots.map { row in
            row.enumerated().reduce(Line.empty) { line, cell in
                line + (cell.element == 0 ? text(" ") : glow(String(Unicode.Scalar(0x2800 + cell.element)!), from: cell.offset, span: columns, phase: time * 0.25))
            }
        }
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
