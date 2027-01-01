import Foundation
import SQLite3
import Testing
@testable import SiriCore

private func makeDatabase(_ box: Sandbox, _ name: String, _ sql: String) throws {
    var db: OpaquePointer?
    #expect(sqlite3_open(box.root.appendingPathComponent(name).path, &db) == SQLITE_OK)
    #expect(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
    sqlite3_close(db)
}

private let orders = "city;amount;zip\nParis;10.5;007\n\"New; York\";20;010\nParis;;001\n"

@Test func sqlAnswersQuestionsAboutCSV() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("orders.csv", orders)
    #expect(await tools.queryData("orders.csv", sql: "SELECT sum(amount), count(*) FROM data") == "sum(amount) | count(*)\n30.5 | 3")
    #expect(await tools.queryData("orders.csv", sql: "select zip from data where city = 'New; York';") == "zip\n010") // not a number
    #expect(await tools.queryData("orders.csv", sql: "SELECT amount FROM data WHERE amount IS NULL") == "amount\nNULL")
    #expect(await tools.queryData("orders.csv", sql: "SELECT city FROM data WHERE city = 'x'") == "No rows.")
    let about = await tools.queryData("orders.csv", sql: nil)
    #expect(about.contains("data (city TEXT, amount REAL, zip TEXT), 3 rows") && about.contains("Paris | 10.5 | 007"))
    #expect(box.get("orders.csv") == orders)
}

@Test func csvDetailsAreRead() {
    #expect(csvRows("a,b\r\n\"x \"\"y\"\"\",\"1\n2\"\r\n") == [["a", "b"], ["x \"y\"", "1\n2"]])
    #expect(csvRows("\u{FEFF}a\tb\n1\t2") == [["a", "b"], ["1", "2"]])
    #expect(csvRows("").isEmpty)
}

@Test func sqlAnswersQuestionsAboutJSONAndDatabases() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("people.json", #"[{"name": "Ann", "age": 30, "tags": ["a"]}, {"name": "Bo", "age": 41}]"#)
    #expect(await tools.queryData("people.json", sql: "SELECT name FROM data ORDER BY age DESC") == "name\nBo\nAnn")
    try box.put("wrapped.json", #"{"items": [{"n": 1}, {"n": 2}]}"#)
    #expect(await tools.queryData("wrapped.json", sql: "SELECT sum(n) FROM data") == "sum(n)\n3")
    try box.put("one.json", #"{"a": 1}"#)
    #expect(await tools.queryData("one.json", sql: "SELECT a FROM data") == "a\n1")
    try makeDatabase(box, "shop.db", "CREATE TABLE item(id INTEGER, name TEXT); INSERT INTO item VALUES (1,'pen'),(2,'cup');")
    #expect(await tools.queryData("shop.db", sql: nil).contains("item (id INTEGER, name TEXT), 2 rows"))
    #expect(await tools.queryData("shop.db", sql: "SELECT name FROM item WHERE id = 2") == "name\ncup")
    // A wrong name is answered with the right ones.
    let wrong = await tools.queryData("shop.db", sql: "SELECT title FROM item")
    #expect(wrong.contains("no such column: title") && wrong.contains("item (id INTEGER, name TEXT)"))
    #expect(await tools.readFile("shop.db", startLine: nil).contains("item (id INTEGER, name TEXT), 2 rows"))
}

@Test(arguments: [
    "INSERT INTO item VALUES (9,'x')", "UPDATE item SET name = 'x'", "DELETE FROM item", "DROP TABLE item", "CREATE TABLE t(a)", "CREATE TEMP TABLE t(a)",
    "ATTACH DATABASE '/tmp/other.db' AS o", "VACUUM INTO 'copy.db'", "PRAGMA journal_mode = DELETE", "PRAGMA writable_schema = 1", "BEGIN",
    "SELECT load_extension('x')", "SELECT 1; DELETE FROM item", "WITH a AS (SELECT 1) DELETE FROM item", "REINDEX", "EXPLAIN DELETE FROM item",
])
func sqlCanOnlyRead(sql: String) async throws {
    let box = try Sandbox(), ui = FakeUI(), tools = try box.toolbox(ui)
    try makeDatabase(box, "shop.db", "CREATE TABLE item(id INTEGER, name TEXT); INSERT INTO item VALUES (1,'pen');")
    let url = box.root.appendingPathComponent("shop.db"), before = try Data(contentsOf: url)
    #expect(await tools.queryData("shop.db", sql: sql).hasPrefix("Error:"))
    #expect(try Data(contentsOf: url) == before)
    #expect(try FileManager.default.contentsOfDirectory(atPath: box.root.path) == ["shop.db"]) // no extra files either
}

@Test func dataOutsideOrSecretStaysClosed() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try makeDatabase(box, "../project-outside/o.db", "CREATE TABLE a(b);")
    try box.link("link.db", to: box.base.appendingPathComponent("project-outside/o.db").path)
    for path in ["../project-outside/o.db", "link.db", box.base.appendingPathComponent("project-outside/o.db").path, ".env", "missing.csv"] {
        #expect(await tools.queryData(path, sql: "SELECT 1").hasPrefix("Error:"), "\(path)")
    }
    try box.put("notes.txt", "hello")
    #expect(await tools.queryData("notes.txt", sql: "SELECT 1").contains("CSV"))
    try box.put("bad.db", "SQLite format 3\0garbage")
    #expect(await tools.queryData("bad.db", sql: "SELECT 1 FROM sqlite_master").hasPrefix("Error:"))
}

@Test func bigOrEndlessQueriesStop() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("n.csv", "n,t\n" + (1...5_000).map { "\($0),\(String(repeating: "x", count: 400))" }.joined(separator: "\n"))
    let many = await tools.queryData("n.csv", sql: "SELECT * FROM data")
    #expect(many.count < 7_000 && many.contains("more rows"))
    let begun = Date.now
    #expect(await tools.queryData("n.csv", sql: "WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c) SELECT count(*) FROM c").contains("too long"))
    #expect(Date.now.timeIntervalSince(begun) < 10)
    #expect(await tools.queryData("n.csv", sql: "SELECT length(zeroblob(900000000))").hasPrefix("Error:"))
}

@Test func pipesDoNotHangTheTools() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    #expect(mkfifo(box.root.appendingPathComponent("pipe.csv").path, 0o600) == 0)
    #expect(await tools.readFile("pipe.csv", startLine: nil).contains("is not a file"))
    #expect(await tools.queryData("pipe.csv", sql: "SELECT 1").contains("is not a file"))
}

@Test func anyTableNameMeansTheOnlyTable() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("sales.csv", "city,amount\nOslo,1\nRome,2\n")
    for name in ["sales", "sales_data", "sales.csv", "\"sales.csv\"", "'sales.csv'", "`sales`"] {
        #expect(await tools.queryData("sales.csv", sql: "SELECT sum(amount) FROM \(name) WHERE city = 'Rome'") == "sum(amount)\n2", "\(name)")
    }
    #expect(await tools.queryData("sales.csv", sql: "SELECT s.city FROM sales s WHERE s.amount = (SELECT max(amount) FROM sales)") == "city\nRome")
    #expect(await tools.queryData("sales.csv", sql: "DELETE FROM sales").hasPrefix("Error:"))
    #expect(await tools.queryData("sales.csv", sql: "SELECT town FROM sales").contains("Correct the SQL"))
    try box.put("u.json", #"[{"on": true}, {"on": false}, {"on": true}]"#)
    #expect(await tools.queryData("u.json", sql: "SELECT count(*) FROM u WHERE on_ = 1").contains("no such column"))
    #expect(await tools.queryData("u.json", sql: "SELECT count(*) FROM u WHERE \"on\" = true") == "count(*)\n2")
    // In a real database a wrong name stays an error.
    try makeDatabase(box, "shop.db", "CREATE TABLE item(id INTEGER);")
    #expect(await tools.queryData("shop.db", sql: "SELECT * FROM items").contains("no such table"))
}

@Test func questionsAboutLongTablesSeeOnlyTheTop() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("n.csv", "n,m\n" + (1...200).map { "\($0),5" }.joined(separator: "\n"))
    await tools.beginRequest("What is the sum of n in n.csv?")
    let top = await tools.readFile("n.csv", startLine: nil)
    #expect(top.hasPrefix("n,m\n1,5\n") && top.contains("query_data") && top.count < 400)
    #expect(await tools.readFile("n.csv", startLine: 150).contains("150,5"))
    // To change the file, the model has to see it.
    await tools.beginRequest("Change the last row of n.csv to 0")
    #expect(await tools.readFile("n.csv", startLine: nil).contains("150,5"))
}

@Test func aForgottenTableIsFilledIn() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("s.csv", "city,amount\nOslo,1\nRome,2\nRome,4\n")
    #expect(await tools.queryData("s.csv", sql: "SELECT SUM(amount)") == "SUM(amount)\n7")
    #expect(await tools.queryData("s.csv", sql: "SELECT sum(amount) WHERE city = 'Rome'") == "sum(amount)\n6")
    #expect(await tools.queryData("s.csv", sql: "SELECT city, sum(amount) GROUP BY city ORDER BY 2 DESC LIMIT 1") == "city | sum(amount)\nRome | 6")
}

@Test func aColumnFromAnotherTableGetsAJoinHint() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try makeDatabase(box, "shop.db", "CREATE TABLE customers(id INTEGER, name TEXT); CREATE TABLE orders(id INTEGER, customer_id INTEGER, total INTEGER);")
    let hint = await tools.queryData("shop.db", sql: "SELECT name, sum(total) FROM orders GROUP BY name")
    #expect(hint.contains("name is in customers. Use: FROM orders JOIN customers ON customers.id = orders.customer_id"))
    #expect(await !tools.queryData("shop.db", sql: "SELECT nothing FROM orders").contains("JOIN"))
}

@Test func aTableNameFindsTheOnlyDatabase() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try makeDatabase(box, "shop.db", "CREATE TABLE orders(id INTEGER); INSERT INTO orders VALUES (1);")
    #expect(await tools.queryData("orders", sql: "SELECT count(*) FROM orders") == "count(*)\n1")
    #expect(await tools.queryData("people", sql: "SELECT 1").contains("does not exist"))
    try makeDatabase(box, "other.db", "CREATE TABLE orders(id INTEGER);")
    #expect(await tools.queryData("orders", sql: "SELECT count(*) FROM orders").contains("does not exist")) // not clear which
}
