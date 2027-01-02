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

@Test func datesCanBeAskedByYearAndMonth() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("o.csv", "id,date,odd\n1,2026-03-05,3/5/26\n2,2026-04-01,4/1/26\n3,2025-03-09 10:00,3/9/25\n4,,\n")
    #expect(await tools.queryData("o.csv", sql: "SELECT count(*) FROM o WHERE YEAR(date) = 2026 AND MONTH(date) = 3") == "count(*)\n1")
    #expect(await tools.queryData("o.csv", sql: "SELECT DAY(date) FROM o WHERE id = 3") == "DAY(date)\n9")
    // A wrong zero would look like an answer.
    #expect(await tools.queryData("o.csv", sql: "SELECT count(*) FROM o WHERE MONTH(odd) = 3").contains("3/5/26"))
}

@Test func csvFilesCanBeJoined() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("orders.csv", "id,customer_id,quantity\n1,1,5\n2,2,1\n3,1,2\n")
    try box.put("customers.csv", "id,name\n1,Ann\n2,Bo\n")
    let join = "JOIN customers c ON c.id = o.customer_id GROUP BY c.name ORDER BY 2 DESC"
    #expect(await tools.queryData("orders.csv", sql: "SELECT c.name, sum(o.quantity) AS n FROM orders o \(join)") == "name | n\nAnn | 7\nBo | 1")
    #expect(await tools.queryData("orders.csv", sql: "SELECT customers.name FROM orders.csv JOIN customers.csv ON customers.id = orders.customer_id WHERE orders.id = 2") == "name\nBo")
    #expect(await tools.queryData("orders.csv", sql: "SELECT sum(quantity) FROM orders WHERE customer_id IN (SELECT id FROM customers WHERE name = 'Ann')") == "sum(quantity)\n7")
    let hint = await tools.queryData("orders.csv", sql: "SELECT name, sum(quantity) FROM orders GROUP BY name")
    #expect(hint.contains("name is in customers. Use: FROM orders JOIN customers ON customers.id = orders.customer_id"))
    // Joining still only reads.
    #expect(await tools.queryData("orders.csv", sql: "DELETE FROM customers").hasPrefix("Error:"))
    #expect(box.get("customers.csv") == "id,name\n1,Ann\n2,Bo\n")
}

@Test func joiningDoesNotReachClosedFiles() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("orders.csv", "id\n1\n")
    try box.put("../project-outside/people.csv", "id,name\n1,Secret\n")
    try box.link("people.csv", to: box.base.appendingPathComponent("project-outside/people.csv").path)
    for table in ["people", "\"people.csv\"", "\"../project-outside/people.csv\""] {
        #expect(await !tools.queryData("orders.csv", sql: "SELECT p.name FROM orders o JOIN \(table) p ON p.id = o.id").contains("Secret"), "\(table)")
    }
}

@Test func aFilterTheUserDidNotAskForIsSentBackOnce() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("o.csv", "id,status,country\n1,shipped,Norway\n2,returned,Spain\n3,shipped,Spain\n")
    await tools.beginRequest("How many orders in o.csv were returned?")
    let wrong = "SELECT count(*) FROM o WHERE status = 'shipped'"
    let back = await tools.queryData("o.csv", sql: wrong)
    #expect(back.contains("'shipped'") && back.contains("were returned?") && !back.contains("2"))
    #expect(await tools.queryData("o.csv", sql: wrong).hasPrefix("count(*)\n2")) // it may insist
    #expect(await tools.queryData("o.csv", sql: "SELECT count(*) FROM o WHERE status = 'returned'").hasPrefix("count(*)\n1"))
    // Another form of the word, patterns and dates are fine.
    await tools.beginRequest("How many Norwegian orders are in o.csv?")
    #expect(await tools.queryData("o.csv", sql: "SELECT count(*) FROM o WHERE country = 'Norway' AND status LIKE '%ed' AND '2026-01-01' = '2026-01-01'").hasPrefix("count(*)\n1"))
}

@Test func aSingleResultIsSpelledOut() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("s.csv", "city,amount\nOslo,20\nRome,30\n")
    await tools.beginRequest("What is the total amount in s.csv?")
    #expect(await tools.queryData("s.csv", sql: "SELECT sum(amount) FROM s") == "sum(amount)\n50")
    #expect(await tools.queryData("s.csv", sql: "SELECT DISTINCT city FROM s") == "city\nOslo\nRome\n[2 rows]")
}

@Test func aQuestionDoesNotChangeExistingFiles() async throws {
    let box = try Sandbox(), ui = FakeUI(), tools = try box.toolbox(ui)
    try box.put("s.csv", "a\n1.255\n")
    await tools.beginRequest("What is the average of a in s.csv? Round to 2 decimals.")
    _ = await tools.readFile("s.csv", startLine: nil)
    #expect(await tools.editFile("s.csv", oldText: "1.255", newText: "1.26").contains("asked a question"))
    #expect(await tools.writeFile("s.csv", content: "a\n1.26\n").contains("asked a question"))
    #expect(box.get("s.csv") == "a\n1.255\n")
    // Requests keep working, also when they start like a question.
    for request in ["Round the value in s.csv", "What is wrong with s.csv? Fix it.", "Why is a not rounded? Correct that in s.csv.", ""] {
        try box.put("s.csv", "a\n1.255\n")
        await tools.beginRequest(request)
        _ = await tools.readFile("s.csv", startLine: nil)
        #expect(await tools.editFile("s.csv", oldText: "1.255", newText: "1.26") == "Edited.", "\(request)")
    }
}

@Test func questionsOverTwoTablesMentionTheJoin() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("orders.csv", "id,customer_id\n" + (1...300).map { "\($0),1" }.joined(separator: "\n"))
    try box.put("customers.csv", "id,name\n1,Ann\n")
    await tools.beginRequest("Who ordered most? Use orders.csv and customers.csv.")
    #expect(await tools.readFile("orders.csv", startLine: nil).contains("To join: FROM orders JOIN customers ON customers.id = orders.customer_id."))
    await tools.beginRequest("How many orders are in orders.csv?")
    #expect(await !tools.readFile("orders.csv", startLine: nil).contains("To join"))
}

@Test func onlyComparedTextCountsAsAFilter() {
    #expect(unaskedValues(in: "SELECT replace(a, 'foo', 'bar'), coalesce(b, 'none') FROM t", request: "q") == [])
    #expect(unaskedValues(in: "SELECT 1 FROM t WHERE a IN ('Oslo', 'Rome') AND b = 'x1'", request: "How many in Oslo?") == ["Rome"])
}

@Test func divisionKeepsItsDecimals() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("o.csv", "s\na\nb/c\nb/c\nb/c\n")
    #expect(await tools.queryData("o.csv", sql: "SELECT 100 * count(*) / 8 FROM o") == "100 * count(*) / 8\n50.0")
    #expect(await tools.queryData("o.csv", sql: "SELECT round(1 / 4, 2) AS part, count(*) /* all */ AS n FROM o WHERE s = 'b/c'") == "part | n\n0.25 | 3")
}

@Test func aTableShowsWhereTheWordsOfTheQuestionAre() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("orders.csv", "id,customer_id,status\n" + (1...300).map { "\($0),1,\($0 % 2 == 0 ? "shipped" : "returned")" }.joined(separator: "\n"))
    try box.put("customers.csv", "id,name,country\n1,Ann,Norway\n2,Bo,Spain\n")
    await tools.beginRequest("How many orders by customers from Norway were returned? Use orders.csv and customers.csv.")
    let top = await tools.readFile("orders.csv", startLine: nil)
    #expect(top.contains("orders.status = 'returned'") && top.contains("customers.country = 'Norway'") && !top.contains("'shipped'"))
    #expect(top.contains("FROM orders JOIN customers ON customers.id = orders.customer_id"))
    // A wrong filter is answered with the right one.
    #expect(await tools.queryData("orders.csv", sql: "SELECT count(*) FROM orders WHERE status = 'shipped'").contains("orders.status = 'returned'"))
    // So is a column looked for in the wrong table.
    #expect(await tools.queryData("orders.csv", sql: "SELECT count(*) FROM orders o JOIN customers c ON c.customer_id = o.customer_id").contains("JOIN customers ON customers.id = orders.customer_id"))
}

@Test func aReplyIsCheckedAgainstTheData() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("s.csv", "city,amount\nOslo,20018\nRome,0.5\nRome,\n")
    await tools.beginRequest("What is the total in s.csv?")
    #expect(await tools.dataNote(for: "anything") == nil) // nothing was asked yet
    _ = await tools.queryData("s.csv", sql: "SELECT sum(amount) FROM s")
    #expect(await tools.dataNote(for: "The total is 20,018.50.") == nil)
    #expect(await tools.dataNote(for: "About 20019.") == nil) // rounded
    #expect(await tools.dataNote(for: "The total is 200.")?.contains("20018.5") == true)
    await tools.beginRequest("How many cities are in s.csv?")
    _ = await tools.queryData("s.csv", sql: "SELECT DISTINCT city FROM s")
    #expect(await tools.dataNote(for: "3")?.contains("2") == true)
    #expect(await tools.dataNote(for: "There are 2 cities.") == nil)
    await tools.beginRequest("Which city has the highest amount in s.csv?")
    _ = await tools.queryData("s.csv", sql: "SELECT city FROM s ORDER BY amount DESC LIMIT 1")
    #expect(await tools.dataNote(for: "Rome")?.contains("Oslo") == true)
    #expect(await tools.dataNote(for: "It is OSLO.") == nil)
}

@Test func anEmptyResultPointsToTheFilter() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("o.csv", "id,customer_id,region,n\n1,1,North,5\n")
    try box.put("customers.csv", "id,country\n1,Norway\n")
    await tools.beginRequest("What is the sum of n for Norway? Use o.csv and customers.csv.")
    let empty = await tools.queryData("o.csv", sql: "SELECT sum(n) FROM o WHERE region = 'Norway'")
    #expect(empty.contains("No row fits") && empty.contains("customers.country = 'Norway'") && !empty.contains("exactly"))
    #expect(await tools.dataNote(for: "None.") == nil)
}

/// The note once called a right answer wrong.
@Test func theNoteStaysAwayFromRightAnswers() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("o.csv", "id,customer\n1,a\n2,b\n3,c\n4,d\n")
    await tools.beginRequest("How many customers are in o.csv?")
    _ = await tools.queryData("o.csv", sql: "SELECT count(DISTINCT customer) FROM o")
    #expect(await tools.dataNote(for: "Four customers placed an order.") == nil)
    let note = await tools.dataNote(for: "Five customers.")
    #expect(note?.contains("is 4") == true && note?.contains("trust") == false)
    // With several queries the last one may only be a step on the way.
    await tools.beginRequest("What percentage of o.csv is customer a?")
    _ = await tools.queryData("o.csv", sql: "SELECT count(*) FROM o WHERE customer = 'a'")
    _ = await tools.queryData("o.csv", sql: "SELECT count(*) FROM o")
    #expect(await tools.dataNote(for: "It is 25%.") == nil)
}
