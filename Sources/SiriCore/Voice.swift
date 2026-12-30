import Foundation
import Synchronization

/// The part of a reply worth hearing: no code, links or symbols, and not too long.
func spokenText(_ reply: String, limit: Int = 500) -> String {
    var inCode = false
    let lines = reply.components(separatedBy: "\n").filter { line in
        if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") { inCode.toggle(); return false }
        return !inCode
    }
    var text = lines.joined(separator: " ")
        .replacingOccurrences(of: #"https?://\S+"#, with: "a link", options: .regularExpression)
        .replacingOccurrences(of: #"[`*#_>|\[\]]"#, with: "", options: .regularExpression)
        .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    if text.count > limit {
        text = String(text.prefix(limit))
        if let end = text.lastIndex(where: { ".!?".contains($0) }) { text = String(text[...end]) }
    }
    return text
}

/// Reads replies aloud with the Mac's own voice, on the Mac.
public final class Voice: Sendable {
    private let speaking = Mutex<Process?>(nil)

    public init() {}

    public func speak(_ reply: String) {
        stop()
        let text = spokenText(reply)
        guard !text.isEmpty else { return }
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        process.arguments = ["-f", "-"] // text goes to standard input, so it cannot act as an option
        process.standardInput = pipe
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return }
        try? pipe.fileHandleForWriting.write(contentsOf: Data(text.utf8))
        try? pipe.fileHandleForWriting.close()
        speaking.withLock { $0 = process }
    }

    public func stop() {
        speaking.withLock { process in
            if process?.isRunning == true { process?.terminate() }
            process = nil
        }
    }
}
