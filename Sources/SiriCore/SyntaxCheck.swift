import Foundation

/// Finds syntax errors by parsing only. The code is never run.
/// Returns nil when the text is fine, or when there is no checker for it.
func syntaxProblem(in text: String, name: String) -> String? {
    let commands: [[String]]
    /// Output that says more about this check than about the code.
    var excuse: Regex<Substring>?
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
    // The project's own headers are not there, so a missing one says nothing.
    case "c":
        commands = [["clang", "-fsyntax-only", "-w", "-x", "c", "-"]]
        excuse = /'[^':]*' file not found/
    case "cpp", "cc", "cxx", "hpp", "hh", "hxx":
        commands = [["clang", "-fsyntax-only", "-w", "-std=c++20", "-x", "c++", "-"]]
        excuse = /'[^':]*' file not found/
    case "go": commands = [["gofmt", "-e"]]
    case "rb": commands = [["ruby", "-c"]]
    // Compiles without running anything. One file alone can not see other crates and
    // modules, so nothing is reported when those are missing. Not Perl: perl -c runs
    // BEGIN blocks.
    case "rs":
        commands = [["rustc", "--edition", "2021", "--crate-type", "lib", "--crate-name", "check", "--emit=metadata", "-o", "check.rmeta", "-A", "warnings", "--error-format=short", "-"]]
        excuse = /E0432|E0433|E0463|E0554|E0583|cannot find (?:derive )?(?:macro|attribute)|couldn't create/
    // Parses only; types are not checked.
    case "ts", "mts", "cts":
        let code = "const s=require('fs').readFileSync(0,'utf8');try{require('module').stripTypeScriptTypes(s)}catch(e){if(e.code!=='ERR_INVALID_TYPESCRIPT_SYNTAX')process.exit(0);console.log(e.message);process.exit(1)}"
        commands = [["node", "--no-warnings", "-e", code]]
    default: return nil
    }
    var problem: String?
    for command in commands {
        guard let result = parse(text, with: command, excuse: excuse) else { return nil }
        if result.isEmpty { return nil }
        problem = problem ?? result
    }
    return problem
}

/// Empty when the parser accepts the text, nil when the parser is missing or too slow.
private func parse(_ text: String, with command: [String], excuse: Regex<Substring>?) -> String? {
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
    if let excuse, message.contains(excuse) { return nil }
    let lines = message.split(separator: "\n").filter { !$0.allSatisfy(\.isWhitespace) }.prefix(4)
    return lines.isEmpty ? "syntax error" : String(lines.joined(separator: "\n").prefix(400))
}

/// Names that Python code uses but never defines or imports: `floor` without an import
/// of math. Parses only. Empty when the code is broken or the names can not be known.
func undefinedNames(in python: String) -> [String] {
    let code = """
    import ast, builtins, sys
    try: tree = ast.parse(sys.stdin.buffer.read())
    except Exception: sys.exit(0)
    known = set(dir(builtins)) | {'__file__', '__path__', '__class__', '__module__', '__qualname__', '__annotations__'}
    used, alone = [], {id(node.value) for node in ast.walk(tree) if isinstance(node, ast.Expr)}
    for node in ast.walk(tree):
        kind = type(node).__name__
        if kind == 'Name':
            if id(node) in alone: pass
            elif isinstance(node.ctx, ast.Load): used.append((node.lineno, node.col_offset, node.id))
            else: known.add(node.id)
        elif kind == 'arg': known.add(node.arg)
        elif kind in ('Global', 'Nonlocal'): known.update(node.names)
        elif kind == 'alias':
            if node.name == '*': sys.exit(0)
            known.add(node.asname or node.name.split('.')[0])
        elif kind == 'MatchMapping': known.add(node.rest)
        elif isinstance(getattr(node, 'name', None), str): known.add(node.name)
    missing = list(dict.fromkeys(name for _, _, name in sorted(used) if name not in known))
    if missing: print(' '.join(missing)); sys.exit(1)
    """
    return (parse(python, with: ["python3", "-I", "-c", code], excuse: nil) ?? "").split(separator: " ").map(String.init)
}
