import Foundation
import SQLite3
import Testing
@testable import SiriCore

// Mistakes that a code review found on 2027-01-01.

private func run(_ db: OpaquePointer?, _ sql: String) { #expect(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK, "\(sql)") }

private func makeDatabase(_ box: Sandbox, _ name: String, _ sql: String) {
    var db: OpaquePointer?
    #expect(sqlite3_open(box.root.appendingPathComponent(name).path, &db) == SQLITE_OK)
    run(db, sql)
    sqlite3_close(db)
}

@Test(arguments: [
    "Rename the function to compute", "Rename this to total", "Rename it to total", "Rename the class to Store", "Rename return to give",
    "Rename getData to a clearer name", "Rename foo to something better", "Rename foo to the name used in b", "Rename foo to match the others", "Rename foo to class",
])
func unclearNamesAreNoRename(request: String) { #expect(renameAsked(in: request) == nil) }

@Test(arguments: [
    "Rename foo to bar", "Rename foo to bar.", "Rename `foo` to `bar` everywhere", "Rename the function foo() to bar in the project",
    "rename foo to bar, including the tests", "Can you rename foo to bar?", "Rename foo to bar and add a test", "Rename foo to bar across all files",
])
func clearNamesAreARename(request: String) throws {
    let found = try #require(renameAsked(in: request))
    #expect(found == ("foo", "bar"))
}

@Test func aRenameWithOtherWorkDoesNotForgetTheOtherFile() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("a.py", "foo = 1\n")
    try box.put("b.py", "x = 1\n")
    await tools.beginRequest("Rename foo to bar in a.py and add a function total to b.py")
    _ = await tools.firstPart()
    _ = await tools.readFile("a.py", startLine: nil)
    #expect(await tools.editFile("a.py", oldText: "foo", newText: "bar") == "Edited.")
    guard case .with(let note) = await tools.resume(interrupted: false) else { Issue.record("forgets b.py"); return }
    #expect(note.contains("only on b.py"))
}

@Test func aRenameReachesMoreFilesThanTheToolLimit() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    let names = (1...Toolbox.maxCalls + 10).map { "f\($0).py" }
    for name in names { try box.put(name, "helper = 1\n") }
    await tools.beginRequest("Rename helper to assist everywhere")
    #expect(await tools.firstPart()?.contains("Nothing is left") == true)
    #expect(names.allSatisfy { box.get($0) == "assist = 1\n" })
}

@Test func aProjectRenameThatNamesAFileCoversTheProject() async throws {
    for (request, whole) in [
        ("Rename helper to assist in the whole project, including README.md", true), ("Rename helper to assist everywhere, including README.md", true),
        ("Rename helper to assist in all files including README.md", true),
        ("Rename helper to assist in README.md", false), ("Rename helper to assist everywhere in README.md", false),
    ] {
        let box = try Sandbox(), tools = try box.toolbox()
        try box.put("README.md", "Call helper.\n")
        try box.put("a.py", "helper = 1\n")
        await tools.beginRequest(request)
        _ = await tools.firstPart()
        #expect(box.get("README.md") == "Call assist.\n", "\(request)")
        #expect(box.get("a.py") == (whole ? "assist = 1\n" : "helper = 1\n"), "\(request)")
    }
}

@Test func aRenameMayChangeTheLineAfterTheDefinition() async throws {
    let box = try Sandbox(), ui = FakeUI(), tools = try box.toolbox(ui)
    try box.put("Cache.swift", "class Cache {\n    static let shared = Cache()\n}\n")
    await tools.beginRequest("Rename Cache to Store everywhere")
    #expect(await tools.firstPart()?.contains("Nothing is left") == true)
    #expect(box.get("Cache.swift") == "class Store {\n    static let shared = Store()\n}\n")
}

@Test func aCommandMakesEarlierLooksOld() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("a.csv", "n\n1\n")
    for _ in 1...2 {
        _ = await tools.search("1")
        _ = await tools.queryData("a.csv", sql: "SELECT sum(n) FROM data")
    }
    #expect(await tools.runCommand("printf 'n\\n5\\n' > a.csv").contains("exit code 0"))
    #expect(await tools.search("1") == "No matches.")
    #expect(await tools.queryData("a.csv", sql: "SELECT sum(n) FROM data") == "sum(n)\n5")
}

@Test func dataThatWasOnlyAskedIsNotSentForAChange() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("sales.csv", "n\n1\n")
    try box.put("report.py", "total = 0\n")
    await tools.beginRequest("Add the total of sales.csv to report.py")
    _ = await tools.queryData("sales.csv", sql: "SELECT sum(n) FROM data")
    _ = await tools.readFile("report.py", startLine: nil)
    #expect(await tools.editFile("report.py", oldText: "total = 0", newText: "total = 1") == "Edited.")
    #expect(await tools.resume(interrupted: false) == .done)
}

@Test func numbersStayNumbers() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("p.json", #"[{"price": 9.5}, {"price": 10.123456789012345}]"#)
    #expect(await tools.queryData("p.json", sql: "SELECT count(*) FROM data WHERE price > 5") == "count(*)\n2")
    for values in ["9.5, 1e1", "9, 10", ".5, 10", "-3, 2.5E0"].map({ $0.components(separatedBy: ",") }) {
        try box.put("p.csv", "id, price\n" + values.map { "x,\($0)" }.joined(separator: "\n"))
        #expect(await tools.queryData("p.csv", sql: "SELECT typeof(max(price)) FROM data") != "typeof(max(price))\ntext", "\(values)")
    }
    try box.put("id.csv", "a,b,c\n007,1234567890123456789,-\n")
    #expect(await tools.queryData("id.csv", sql: "SELECT * FROM data") == "a | b | c\n007 | 1234567890123456789 | -")
}

@Test func everyColumnNameIsShown() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("wide.csv", (1...40).map { "long_column_\($0)" }.joined(separator: ",") + "\n" + (1...40).map(String.init).joined(separator: ",") + "\n")
    #expect(await tools.queryData("wide.csv", sql: nil).contains("long_column_40 INTEGER"))
    #expect(await tools.queryData("wide.csv", sql: "SELECT colum_40 FROM data").contains("long_column_40 INTEGER"))
}

@Test func oneBrokenViewDoesNotHideTheTables() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    makeDatabase(box, "s.db", "CREATE TABLE a(x); CREATE TABLE gone(y); CREATE VIEW b AS SELECT y FROM gone; CREATE VIEW slow AS WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c) SELECT x FROM c; CREATE TABLE z(q INTEGER); DROP TABLE gone;")
    let about = await tools.queryData("s.db", sql: nil)
    #expect(about.contains("a (x), 0 rows") && about.contains("z (q INTEGER)") && about.contains("\nb ("))
}

@Test func emptyListsNextToTheDataDoNotCount() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("x.json", #"{"items": [{"n": 1}, {"n": 2}], "errors": []}"#)
    #expect(await tools.queryData("x.json", sql: "SELECT count(*), sum(n) FROM data") == "count(*) | sum(n)\n2 | 3")
}

@Test func halfWrittenDatabasesAreNotTrusted() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    var db: OpaquePointer?
    #expect(sqlite3_open(box.root.appendingPathComponent("live.db").path, &db) == SQLITE_OK)
    defer { sqlite3_close(db) }
    run(db, "CREATE TABLE t(n INTEGER, pad TEXT); WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < 2000) INSERT INTO t SELECT 1, hex(randomblob(200)) FROM c;")
    // A small cache makes SQLite write pages before the transaction ends.
    run(db, "PRAGMA cache_spill = 1; PRAGMA cache_size = 5; BEGIN; UPDATE t SET n = 1000; UPDATE t SET n = n + 1;")
    // As after a crash: the database and its journal, without the app that wrote them.
    for end in ["", "-journal"] { try FileManager.default.copyItem(atPath: box.root.path + "/live.db" + end, toPath: box.root.path + "/crashed.db" + end) }
    run(db, "ROLLBACK")
    let answer = await tools.queryData("crashed.db", sql: "SELECT sum(n) FROM t")
    #expect(answer.contains("unfinished change"), "\(answer)")
    #expect(await tools.queryData("live.db", sql: "SELECT sum(n) FROM t") == "sum(n)\n2000")
}

private func repository(_ box: Sandbox, commit: Bool) -> Git {
    let git = Git(root: box.root.path)
    for step in [["init", "-q"], ["config", "user.email", "t@example.com"], ["config", "user.name", "T"], ["add", "-A"]] + (commit ? [["commit", "-qm", "x"]] : []) { #expect(git.run(step).ok) }
    return git
}

@Test func aReviewSeesTheMiddleOfALongChange() throws {
    let box = try Sandbox(), workspace = try Workspace(root: box.root.path)
    var lines = (1...2_000).map { "value_\($0) = 'some text to make this line longer' # \($0)" }
    try box.put("a.py", lines.joined(separator: "\n"))
    let git = repository(box, commit: true)
    for block in 0..<8 { for n in 0..<50 { lines[block * 240 + n] = "changed_\(block)_\(n) = 'some text to make this line longer'" } }
    try box.put("a.py", lines.joined(separator: "\n"))
    let change = try #require(git.changesToReview(in: workspace)?.first?.change)
    #expect((0..<8).allSatisfy { change.contains("+changed_\($0)_49 ") } && !change.contains("bytes removed"))
}

@Test func aReviewBeforeTheFirstCommitSeesThePresentText() throws {
    let box = try Sandbox(), workspace = try Workspace(root: box.root.path)
    try box.put("a.py", "x = 1\n")
    let git = repository(box, commit: false)
    try box.put("a.py", "x = 'bug'\n")
    let found = try #require(git.changesToReview(in: workspace))
    #expect(found.map(\.file) == ["a.py"] && found[0].change.contains("+x = 'bug'") && !found[0].change.contains("x = 1"))
}
