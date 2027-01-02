import Foundation

/// The text being typed, its cursor, and earlier messages.
struct InputEditor {
    private(set) var characters: [Character] = []
    private(set) var cursor = 0
    private var history: [String] = []
    private var place = 0
    private var draft = ""

    var text: String { String(characters) }

    mutating func set(_ text: String) {
        characters = Array(text)
        cursor = characters.count
    }

    /// Returns the message and clears the box. Nil when it is blank.
    mutating func submit() -> String? {
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return nil }
        if history.last != message { history.append(message) }
        place = history.count
        draft = ""
        set("")
        return message
    }

    mutating func handle(_ key: Key) {
        switch key {
        case .text(let new), .paste(let new): insert(new)
        case .newline: insert("\n")
        case .backspace: if cursor > 0 { cursor -= 1; characters.remove(at: cursor) }
        case .delete: if cursor < characters.count { characters.remove(at: cursor) }
        case .left: cursor = max(0, cursor - 1)
        case .right: cursor = min(characters.count, cursor + 1)
        case .home: cursor = 0
        case .end: cursor = characters.count
        case .wordLeft: cursor = wordStart()
        case .wordRight:
            while cursor < characters.count, characters[cursor].isWhitespace { cursor += 1 }
            while cursor < characters.count, !characters[cursor].isWhitespace { cursor += 1 }
        case .clearLine: characters.removeSubrange(..<cursor); cursor = 0
        case .deleteToEnd: characters.removeSubrange(cursor...)
        case .deleteWord:
            let start = wordStart()
            characters.removeSubrange(start..<cursor)
            cursor = start
        case .up: recall(place - 1)
        case .down: recall(place + 1)
        case .enter, .tab, .shiftTab, .escape, .interrupt, .endOfInput, .mouse: break
        }
    }

    private mutating func insert(_ new: String) {
        // Rejoin so that accents and joined emoji form one character.
        let before = String(characters[..<cursor]) + sanitizeInput(new)
        let after = characters[cursor...]
        characters = Array(before)
        cursor = characters.count
        characters += after
    }

    private func wordStart() -> Int {
        var index = cursor
        while index > 0, characters[index - 1].isWhitespace { index -= 1 }
        while index > 0, !characters[index - 1].isWhitespace { index -= 1 }
        return index
    }

    private mutating func recall(_ target: Int) {
        guard (0...history.count).contains(target), target != place else { return }
        if place == history.count { draft = text }
        place = target
        set(target == history.count ? draft : history[target])
    }

    /// Rows as shown in the box, with the cursor's row and column.
    func layout(_ columns: Int) -> (rows: [String], row: Int, column: Int) {
        var rows = [""], used = 0, at = (0, 0)
        for (index, character) in characters.enumerated() {
            if index == cursor { at = (rows.count - 1, used) }
            if character == "\n" { rows.append(""); used = 0; continue }
            let size = width(character)
            if used + size > columns {
                rows.append(""); used = 0
                if index == cursor { at = (rows.count - 1, 0) }
            }
            rows[rows.count - 1].append(character)
            used += size
        }
        if cursor == characters.count {
            if used >= columns { rows.append(""); used = 0 }
            at = (rows.count - 1, used)
        }
        return (rows, at.0, at.1)
    }
}

/// Pasted text may hold control characters; tabs become spaces.
private func sanitizeInput(_ text: String) -> String {
    String(String.UnicodeScalarView(text.replacing("\t", with: "    ").unicodeScalars.filter {
        $0.value == 0x0A || ($0.value >= 0x20 && !(0x7F...0x9F).contains($0.value))
    }))
}
