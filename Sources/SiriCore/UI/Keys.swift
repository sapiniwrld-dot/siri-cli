import Foundation

enum Key: Equatable {
    case text(String), paste(String), mouse(x: Int, y: Int)
    case enter, newline, backspace, delete, tab, shiftTab, escape
    case left, right, up, down, home, end, wordLeft, wordRight
    case interrupt, endOfInput, clearLine, deleteWord, deleteToEnd
}

/// Turns raw terminal bytes into keys. Input may arrive in any split.
struct KeyDecoder {
    private var bytes: [UInt8] = []
    private var pasted: [UInt8]?
    private static let pasteEnd = Array("\u{1B}[201~".utf8)

    var isWaiting: Bool { !bytes.isEmpty && pasted == nil }

    mutating func feed(_ new: some Sequence<UInt8>) -> [Key] {
        bytes += new
        var keys: [Key] = []
        while !bytes.isEmpty, let key = next() { if let key = key.key { keys.append(key) } }
        return keys
    }

    /// Call when no more bytes followed: a lone Escape is then the Escape key.
    mutating func flush() -> [Key] {
        guard isWaiting else { return [] }
        let first = bytes[0]
        bytes.removeAll()
        return first == 0x1B ? [.escape] : []
    }

    /// Returns nil when more bytes are needed.
    private mutating func next() -> (key: Key?, Void)? {
        if pasted != nil {
            guard let end = bytes.firstRange(of: Self.pasteEnd) else {
                // Keep a possible partial end marker for the next call.
                let safe = max(0, bytes.count - Self.pasteEnd.count + 1)
                pasted! += bytes[..<safe]
                bytes.removeSubrange(..<safe)
                return nil
            }
            let text = String(decoding: pasted! + bytes[..<end.lowerBound], as: UTF8.self)
            bytes.removeSubrange(..<end.upperBound)
            pasted = nil
            return (.paste(text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")), ())
        }
        let first = bytes[0]
        if first == 0x1B { return escape() }
        if first < 0x20 || first == 0x7F {
            bytes.removeFirst()
            let key: Key? = switch first {
            case 0x0D: .enter
            case 0x0A: .newline
            case 0x7F, 0x08: .backspace
            case 0x09: .tab
            case 0x03: .interrupt
            case 0x04: .endOfInput
            case 0x01: .home
            case 0x05: .end
            case 0x15: .clearLine
            case 0x17: .deleteWord
            case 0x0B: .deleteToEnd
            default: nil
            }
            return (key, ())
        }
        let length = first < 0x80 ? 1 : (0xF0...0xF4).contains(first) ? 4 : first > 0xF4 ? 1 : first >= 0xE0 ? 3 : first >= 0xC0 ? 2 : 1
        guard bytes.count >= length else { return nil }
        let text = String(validating: bytes[..<length], as: UTF8.self)
        bytes.removeFirst(text == nil ? 1 : length)
        return (text.map(Key.text), ())
    }

    private mutating func escape() -> (key: Key?, Void)? {
        guard bytes.count > 1 else { return nil }
        guard bytes[1] == UInt8(ascii: "[") || bytes[1] == UInt8(ascii: "O") else {
            let second = bytes[1]
            if second == 0x1B { bytes.removeFirst(); return (.escape, ()) }
            bytes.removeFirst(2)
            let key: Key? = switch second {
            case 0x0D, 0x0A: .newline
            case UInt8(ascii: "b"): .wordLeft
            case UInt8(ascii: "f"): .wordRight
            case 0x7F: .deleteWord
            default: nil
            }
            return (key, ())
        }
        guard let end = bytes.dropFirst(2).firstIndex(where: { (0x40...0x7E).contains($0) }) else {
            if bytes.count > 32 { bytes.removeAll() }
            return nil
        }
        let code = String(decoding: bytes[2...end], as: UTF8.self)
        bytes.removeSubrange(...end)
        let key: Key?
        if code.hasPrefix("<"), code.hasSuffix("M") {
            let values = code.dropFirst().dropLast().split(separator: ";").compactMap { Int($0) }
            let click: Key? = values.count == 3 && values[0] == 0 && values[1] > 0 && values[2] > 0 ? .mouse(x: values[1], y: values[2]) : nil
            return (click, ())
        }
        switch code {
        case "A": key = .up
        case "B": key = .down
        case "C": key = .right
        case "D": key = .left
        case "H", "1~", "7~": key = .home
        case "F", "4~", "8~": key = .end
        case "3~": key = .delete
        case "Z": key = .shiftTab
        case "1;3D", "1;5D": key = .wordLeft
        case "1;3C", "1;5C": key = .wordRight
        case "200~": pasted = []; key = nil
        default: key = nil
        }
        return (key, ())
    }
}
