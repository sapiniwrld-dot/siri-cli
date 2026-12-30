import Foundation

/// Finds syntax errors by parsing only. The code is never run.
/// Returns nil when the text is fine, or when there is no checker for it.
func syntaxProblem(in text: String, name: String) -> String? {
    let commands: [[String]]
    switch (name as NSString).pathExtension.lowercased() {
    case "json":
        do { _ = try JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed); return nil } catch {
            return ((error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String) ?? "invalid JSON"
        }
    case "py":
        let code = "import ast,sys\ntry: ast.parse(sys.stdin.buffer.read())\nexcept SyntaxError as e: sys.exit(f'line {e.lineno}: {e.msg}')"
        commands = [["python3", "-I", "-c", code]]
    case "swift": commands = [["swiftc", "-frontend", "-parse", "-"]]
    // A script and a module follow different rules; either is fine.
    case "js", "mjs", "cjs": commands = [["node", "--check", "-"], ["node", "--input-type=module", "--check", "-"]]
    case "sh", "bash": commands = [["bash", "-n"]]
    case "zsh": commands = [["zsh", "-n"]]
    case "c": commands = [["clang", "-fsyntax-only", "-w", "-x", "c", "-"]]
    case "cpp", "cc", "cxx": commands = [["clang", "-fsyntax-only", "-w", "-std=c++20", "-x", "c++", "-"]]
    case "rb": commands = [["ruby", "-c"]]
    default: return nil
    }
    var problem: String?
    for command in commands {
        guard let result = parse(text, with: command) else { return nil }
        if result.isEmpty { return nil }
        problem = problem ?? result
    }
    return problem
}

/// Empty when the parser accepts the text, nil when the parser is missing or too slow.
private func parse(_ text: String, with command: [String]) -> String? {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("siri-check-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let input = folder.appendingPathComponent("input"), output = folder.appendingPathComponent("output")
    guard (try? writePrivately(Data(text.utf8), to: input)) != nil, (try? writePrivately(Data(), to: output)) != nil,
          let reading = try? FileHandle(forReadingFrom: input), let writing = try? FileHandle(forWritingTo: output)
    else { return nil }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = command
    process.currentDirectoryURL = folder // never the project, which could hold look-alike modules
    process.standardInput = reading
    process.standardOutput = writing
    process.standardError = writing
    guard (try? process.run()) != nil else { return nil }
    let deadline = ContinuousClock.now + .seconds(8)
    while process.isRunning {
        if ContinuousClock.now > deadline { kill(process.processIdentifier, SIGKILL); return nil }
        usleep(5_000)
    }
    if process.terminationStatus == 0 { return "" }
    guard process.terminationStatus != 127, process.terminationReason == .exit else { return nil }
    let message = (try? String(contentsOf: output, encoding: .utf8)) ?? ""
    let lines = message.split(separator: "\n").filter { !$0.allSatisfy(\.isWhitespace) }.prefix(4)
    return lines.isEmpty ? "syntax error" : String(lines.joined(separator: "\n").prefix(400))
}
