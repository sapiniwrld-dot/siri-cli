import Foundation

/// Finds the usual test command for a project. Nil when it is not clear.
public func detectTestCommand(in root: String) -> String? {
    func read(_ name: String) -> String? { try? String(contentsOfFile: root + "/" + name, encoding: .utf8) }
    if read("Package.swift") != nil { return "swift test" }
    if read("Cargo.toml") != nil { return "cargo test" }
    if read("go.mod") != nil { return "go test ./..." }
    if let package = read("package.json"),
       let json = try? JSONSerialization.jsonObject(with: Data(package.utf8)) as? [String: Any],
       let test = (json["scripts"] as? [String: Any])?["test"] as? String, !test.contains("no test specified") {
        return "npm test"
    }
    let names = ((try? FileManager.default.contentsOfDirectory(atPath: root)) ?? [])
        + ((try? FileManager.default.contentsOfDirectory(atPath: root + "/tests")) ?? []).map { "tests/" + $0 }
    let tests = names.filter { ($0 as NSString).lastPathComponent.hasPrefix("test_") && $0.hasSuffix(".py") }.compactMap(read)
    if tests.contains(where: { $0.contains("unittest") }) { return names.contains { $0.hasPrefix("tests/test_") } ? "python3 -m unittest discover -s tests" : "python3 -m unittest" }
    if read("pytest.ini") != nil || tests.contains(where: { $0.contains("def test_") }) { return "python3 -m pytest -q" }
    if read("Makefile")?.range(of: #"(?m)^test:"#, options: .regularExpression) != nil { return "make test" }
    return nil
}

/// Commands that only look at the project.
func isHarmless(_ command: String) -> Bool {
    ["ls", "ls -l", "ls -a", "ls -la", "pwd", "git status", "git status --short", "git diff", "git diff --stat", "git log --oneline"].contains(command)
}

/// Limits for commands that run without asking: no network, no writing outside
/// the project and temporary folders, no reading of common secrets.
func sealedProfile(root: String, home: String = NSHomeDirectory()) -> String {
    func quote(_ path: String) -> String { "\"" + path.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"") + "\"" }
    func real(_ path: String) -> String { realpath(path, nil).map { p in defer { free(p) }; return String(cString: p) } ?? path }
    let home = real(home)
    let secrets = [".ssh", ".aws", ".gnupg", ".kube", ".netrc", ".siri-cli", ".config/gh", "Library/Keychains"].map { "(subpath \(quote(home + "/" + $0)))" }.joined(separator: " ")
    return """
    (version 1)(allow default)(deny network*)(deny file-write*)
    (allow file-write* (subpath \(quote(root))) (subpath \(quote(real(NSTemporaryDirectory())))) (literal "/dev/null") (literal "/dev/tty") (literal "/dev/dtracehelper"))
    (deny file-write* (subpath \(quote(root + "/.git"))))
    (deny file-read* \(secrets))
    (deny appleevent-send)
    """
}
