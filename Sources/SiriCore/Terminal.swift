import Foundation
import Synchronization

/// Makes untrusted text safe to print: escapes control, bidirectional and
/// zero-width characters so they cannot hide or rewrite what is on screen.
public func sanitize(_ text: String) -> String {
    var out = String.UnicodeScalarView()
    for scalar in text.unicodeScalars {
        switch scalar.value {
        case 0x0A, 0x09:
            out.append(scalar)
        case 0x00...0x1F, 0x7F...0x9F, 0x061C, 0x200B...0x200F, 0x2028...0x202E, 0x2060...0x2069, 0xFEFF:
            out.append(contentsOf: "\\u{\(String(scalar.value, radix: 16))}".unicodeScalars)
        default:
            out.append(scalar)
        }
    }
    return String(out)
}

/// The part of a cumulative snapshot that has not been printed yet.
public func newText(in snapshot: String, after printed: String) -> String {
    snapshot.hasPrefix(printed) ? String(snapshot.dropFirst(printed.count)) : "\n" + snapshot
}

public enum Style: String, Sendable {
    case dim = "2", bold = "1", red = "31", green = "32", yellow = "33"
}

public struct Terminal: Sendable {
    public let isInteractive: Bool
    let useColor: Bool

    public init() {
        isInteractive = isatty(STDIN_FILENO) == 1 && isatty(STDOUT_FILENO) == 1
        useColor = isatty(STDOUT_FILENO) == 1 && ProcessInfo.processInfo.environment["NO_COLOR"] == nil
    }

    public func write(_ text: String, _ style: Style? = nil) {
        let safe = sanitize(text)
        let shown = style.map { useColor ? "\u{1B}[\($0.rawValue)m\(safe)\u{1B}[0m" : safe } ?? safe
        FileHandle.standardOutput.write(Data(shown.utf8))
    }

    public func line(_ text: String = "", _ style: Style? = nil) {
        write(text, style)
        write("\n")
    }

    public func error(_ text: String) {
        FileHandle.standardError.write(Data((sanitize(text) + "\n").utf8))
    }
}

/// Reads lines from standard input. Polls, so a cancelled task stops waiting.
public final class LineReader: Sendable {
    private struct State {
        var buffer: [UInt8] = []
        var ended = false
    }
    private let state = Mutex(State())

    public init() {}

    /// Returns nil at end of input or when the current task is cancelled.
    public func readLine() -> String? {
        state.withLock { state in
            while true {
                if let newline = state.buffer.firstIndex(of: 0x0A) {
                    let line = String(decoding: state.buffer[..<newline], as: UTF8.self)
                    state.buffer.removeSubrange(...newline)
                    return line
                }
                if state.ended {
                    defer { state.buffer.removeAll() }
                    return state.buffer.isEmpty ? nil : String(decoding: state.buffer, as: UTF8.self)
                }
                if Task.isCancelled { return nil }
                var descriptor = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
                guard poll(&descriptor, 1, 100) > 0 else { continue }
                var chunk = [UInt8](repeating: 0, count: 4096)
                let count = read(STDIN_FILENO, &chunk, chunk.count)
                if count > 0 {
                    state.buffer.append(contentsOf: chunk[..<count])
                } else if count == 0 || errno != EINTR {
                    state.ended = true
                }
            }
        }
    }

    /// Drops anything typed earlier, so it cannot answer a later question.
    public func discardPendingInput() {
        state.withLock { $0.buffer.removeAll() }
        tcflush(STDIN_FILENO, TCIFLUSH)
    }
}
