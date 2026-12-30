import Foundation

public struct PreviewLine: Equatable, Sendable {
    let text: String
    let style: Style?
}

/// How tools talk to the user. Tests use a fake.
public protocol UserInterface: Sendable {
    func note(_ text: String)
    func output(_ text: String)
    /// Shows a change that is applied without asking.
    func show(_ title: String, preview: [PreviewLine])
    func approve(_ title: String, preview: [PreviewLine], question: String) -> Bool
}

public struct Approver: UserInterface {
    let terminal: Terminal
    let reader: LineReader

    public init(terminal: Terminal, reader: LineReader) {
        self.terminal = terminal
        self.reader = reader
    }

    public func note(_ text: String) { terminal.line("  " + text, .dim) }

    public func output(_ text: String) {
        for line in text.split(whereSeparator: \.isNewline) { terminal.line("  │ " + line, .dim) }
    }

    public func show(_ title: String, preview: [PreviewLine]) {
        terminal.line("\n  " + title, .bold)
        for line in preview { terminal.line("  " + line.text, line.style) }
    }

    public func approve(_ title: String, preview: [PreviewLine], question: String) -> Bool {
        show(title, preview: preview)
        guard terminal.isInteractive else {
            terminal.line("  Refused: approval needs an interactive terminal.", .yellow)
            return false
        }
        // Only an answer typed after the preview counts.
        reader.discardPendingInput()
        terminal.write("  \(question) [y/N] ", .yellow)
        let answer = reader.readLine()?.trimmingCharacters(in: .whitespaces).lowercased()
        if answer == nil { terminal.line() }
        return answer == "y" || answer == "yes"
    }
}

/// Changed lines with line numbers and two lines of context.
func diff(from old: String, to new: String, limit: Int = 200) -> [PreviewLine] {
    func lines(_ text: String) -> [String] {
        var parts = text.components(separatedBy: "\n")
        if parts.last == "" { parts.removeLast() }
        return parts
    }
    let before = lines(old), after = lines(new)
    var removed = Set<Int>(), inserted = Set<Int>()
    for change in after.difference(from: before) {
        switch change {
        case .remove(let offset, _, _): removed.insert(offset)
        case .insert(let offset, _, _): inserted.insert(offset)
        }
    }
    var all: [(line: PreviewLine, changed: Bool)] = []
    var i = 0, j = 0
    while i < before.count || j < after.count {
        if i < before.count, removed.contains(i) {
            all.append((PreviewLine(text: "- \(i + 1)  \(before[i])", style: .red), true)); i += 1
        } else if j < after.count, inserted.contains(j) {
            all.append((PreviewLine(text: "+ \(j + 1)  \(after[j])", style: .green), true)); j += 1
        } else {
            all.append((PreviewLine(text: "  \(j + 1)  \(after[j])", style: .dim), false)); i += 1; j += 1
        }
    }
    var keep = Set<Int>()
    for (index, item) in all.enumerated() where item.changed { keep.formUnion(index - 2...index + 2) }
    let shown = all.indices.filter(keep.contains).map { all[$0].line }
    guard !shown.isEmpty else { return [PreviewLine(text: "(only the final line break changes)", style: .dim)] }
    guard shown.count > limit else { return shown }
    return shown.prefix(limit) + [PreviewLine(text: "WARNING: \(shown.count - limit) more lines not shown", style: .yellow)]
}
