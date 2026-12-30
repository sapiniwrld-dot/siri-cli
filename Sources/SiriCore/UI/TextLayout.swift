import Foundation

/// Terminal columns used by a character.
func width(_ character: Character) -> Int {
    guard let first = character.unicodeScalars.first else { return 0 }
    if first.isASCII { return first.value < 0x20 ? 0 : 1 }
    if character.unicodeScalars.contains(where: { $0.value == 0xFE0F }) || first.properties.isEmojiPresentation { return 2 }
    switch first.value {
    case 0x1100...0x115F, 0x2E80...0x303E, 0x3041...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE6F, 0xFF00...0xFF60, 0xFFE0...0xFFE6, 0x20000...0x3FFFD: return 2
    default: break
    }
    switch first.properties.generalCategory {
    case .nonspacingMark, .enclosingMark, .format: return 0
    default: return 1
    }
}

func width(_ text: some StringProtocol) -> Int { text.reduce(0) { $0 + width($1) } }

/// Cuts text to a number of columns, ending in `…` when something was removed.
func fit(_ text: String, _ columns: Int) -> String {
    guard width(text) > columns else { return text }
    var out = "", used = 0
    for character in text {
        let size = width(character)
        if used + size > columns - 1 { break }
        out.append(character); used += size
    }
    return columns > 0 ? out + "…" : ""
}

/// Wraps one line at spaces, or inside a word that is too long. Keeps every character.
func wrap(_ line: String, _ columns: Int) -> [String] {
    let columns = max(2, columns)
    var rows: [String] = [], row = "", used = 0
    for character in line {
        let size = width(character)
        if used + size > columns {
            if character == " " { rows.append(row); row = ""; used = 0; continue }
            if let space = row.lastIndex(of: " "), row[..<space].contains(where: { $0 != " " }) {
                let rest = String(row[row.index(after: space)...])
                rows.append(String(row[..<space]))
                row = rest
            } else {
                rows.append(row); row = ""
            }
            used = width(row)
        }
        row.append(character); used += size
    }
    return rows + [row]
}
