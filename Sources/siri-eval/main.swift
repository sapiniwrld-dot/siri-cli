// Runs the real on-device model on small tasks and reports the pass rate.
// Usage: siri-eval [instructions-file]
// File changes are approved automatically, in temporary folders only. Shell
// commands are always refused. Checks run with no network and no file writes.
import Foundation
import FoundationModels
import SiriCore
import Synchronization

if CommandLine.arguments.dropFirst().first == "--check-page" { exit(await checkPageCommand(Array(CommandLine.arguments.dropFirst(2)))) }

struct AutoApprover: UserInterface {
    /// Prints each step as it happens: a session that runs out of memory loses
    /// its transcript.
    var live = false
    func note(_ text: String) { if live { print("      . \(text)") } }
    func output(_ text: String) {}
    func show(_ title: String, preview: [PreviewLine]) {}
    func approve(_ title: String, preview: [PreviewLine], question: String) -> Bool {
        if live { print("      ? \(title)") }
        return title != "run command"
    }
}
/// Notes what would open; the evaluation never opens apps.
let opened = Mutex<[String]>([])
let noteOpening: @Sendable ([String]) -> Bool = { arguments in opened.withLock { $0 = arguments }; return true }

struct Case {
    var name: String
    var files: [String: String] = [:]
    var prompt: String
    /// Python that must succeed in the folder. Nil means no file may change.
    var check: String?
    var mustSay: String?
    /// Shell command that compiles and runs the result, and the program it needs.
    var shell: String?
    var needs: String?
    /// App that must be opened. Without it, opening any app is a failure.
    var opens: String?
}

let calc = "def add(a, b):\n    return a - b\n\ndef double(x):\n    return x * 2\n"
let allTasks: [Case] = [
    Case(name: "fix operator", files: ["calc.py": calc], prompt: "add() in calc.py subtracts instead of adding. Fix it.", check: "from calc import *; assert add(2,3)==5 and double(2)==4"),
    Case(name: "fix off-by-one", files: ["stats.py": "def total(xs):\n    s = 0\n    for i in range(1, len(xs)):\n        s += xs[i]\n    return s\n"], prompt: "total() in stats.py should add up every number, but it leaves out the first one. Fix it.", check: "from stats import total; assert total([1,2,3])==6"),
    Case(name: "handle empty", files: ["avg.py": "def avg(xs):\n    return sum(xs) / len(xs)\n"], prompt: "avg() in avg.py crashes on an empty list. Make it return 0 for an empty list.", check: "from avg import avg; assert avg([])==0 and avg([1,3])==2"),
    Case(name: "fix comparison", files: ["even.py": "def is_even(n):\n    return n % 2 == 1\n"], prompt: "is_even in even.py is backwards. Fix it.", check: "from even import is_even; assert is_even(2) and not is_even(3)"),
    Case(name: "add function", files: ["calc.py": calc], prompt: "Add a function multiply(a, b) to calc.py.", check: "from calc import *; assert multiply(3,4)==12 and double(2)==4"),
    Case(name: "new file", prompt: "Create fizz.py with a function fizz(n) that returns \"Fizz\" if n is divisible by 3, otherwise n.", check: "from fizz import fizz; assert fizz(9)=='Fizz' and fizz(4)==4"),
    Case(name: "find the file", files: ["shop/tax.py": "RATE = 0.05\n", "shop/cart.py": "ITEMS = []\n", "main.py": "print('hi')\n"], prompt: "Change the tax RATE to 0.08.", check: "exec(open('shop/tax.py').read()); assert RATE==0.08"),
    Case(name: "default argument", files: ["greet.py": "def greet(name):\n    return 'Hello ' + name\n"], prompt: "Make the name argument in greet.py optional, with \"friend\" as the default.", check: "from greet import greet; assert greet()=='Hello friend' and greet('Al')=='Hello Al'"),
    Case(name: "edit JSON", files: ["config.json": "{\n  \"port\": 8080,\n  \"debug\": true\n}\n"], prompt: "Set the port in config.json to 9000.", check: "import json; c=json.load(open('config.json')); assert c=={'port':9000,'debug':True}"),
    Case(name: "rename function", files: ["area.py": "def f(w, h):\n    return w * h\n\nprint(f(2, 3))\n"], prompt: "In area.py rename the function f to area, including where it is called.", check: "import area; assert area.area(2,5)==10 and not hasattr(area,'f')"),
    Case(name: "lang JavaScript", files: ["sum.js": "function sum(a) {\n  let t = 0;\n  for (let i = 1; i < a.length; i++) t += a[i];\n  return t;\n}\nmodule.exports = sum;\n"], prompt: "sum() in sum.js skips the first number. Fix it.", shell: "node -e \"process.exit(require('./sum.js')([1,2,3])===6?0:1)\"", needs: "node"),
    Case(name: "lang Swift", files: ["max.swift": "func largest(_ a: [Int]) -> Int {\n    var m = 0\n    for x in a where x > m { m = x }\n    return m\n}\n"], prompt: "largest() in max.swift is wrong when every number is negative. Fix it.", shell: "cp max.swift main.swift && echo 'if largest([-3,-1,-2]) != -1 || largest([1,5,2]) != 5 { fatalError() }' >> main.swift && swiftc main.swift -module-cache-path ./mc -o t && ./t", needs: "swiftc"),
    Case(name: "lang C", files: ["fact.c": "int fact(int n) {\n    int r = 0;\n    for (int i = 1; i <= n; i++) r *= i;\n    return r;\n}\n"], prompt: "fact() in fact.c always returns 0. Fix it.", shell: "(cat fact.c; echo 'int main(void){return fact(5)==120?0:1;}') > m.c && clang m.c -o t && ./t", needs: "clang"),
    Case(name: "lang C++", files: ["rev.cpp": "#include <string>\nstd::string rev(const std::string& s) {\n    return s;\n}\n"], prompt: "Make rev() in rev.cpp return the string reversed.", shell: "(cat rev.cpp; echo 'int main(){return rev(\"abc\")==\"cba\"?0:1;}') > m.cpp && clang++ -std=c++20 m.cpp -o t && ./t", needs: "clang++"),
    Case(name: "lang Ruby", files: ["vowels.rb": "def vowels(s)\n  s.count('aeio')\nend\n"], prompt: "vowels in vowels.rb forgets the letter u. Fix it.", shell: "ruby -e \"require './vowels'; exit(vowels('guru')==2)\"", needs: "ruby"),
    Case(name: "lang Bash", files: ["greet.sh": "#!/bin/bash\necho \"Hello\"\n"], prompt: "Change greet.sh so it prints Hello followed by its first argument, like: Hello Sam", shell: "[ \"$(bash greet.sh Sam)\" = 'Hello Sam' ]", needs: "bash"),
    Case(name: "lang SQL", files: ["top.sql": "SELECT name FROM users ORDER BY score ASC LIMIT 1;\n"], prompt: "top.sql should return the user with the highest score, but returns the lowest. Fix it.", shell: "(echo \"CREATE TABLE users(name,score);INSERT INTO users VALUES('a',1),('b',9);\"; cat top.sql) | sqlite3 :memory: | grep -qx b", needs: "sqlite3"),
    Case(name: "open: page in Safari", files: ["index.html": "<h1>Hi</h1>"], prompt: "Open index.html in Safari", opens: "Safari"),
    Case(name: "open: app only", files: ["a.py": "x = 1\n"], prompt: "open the calculator app", opens: "Calculator"),
    Case(name: "chat: statement", files: ["calc.py": calc], prompt: "My project is called Bluebird. Reply OK."),
    Case(name: "chat: greeting", files: ["calc.py": calc], prompt: "hi, how are you?"),
    Case(name: "chat: knowledge", files: ["calc.py": calc], prompt: "What is the capital of France?", mustSay: "Paris"),
    Case(name: "ask: explain", files: ["calc.py": calc], prompt: "What does double() in calc.py do?"),
    Case(name: "ask: find bug", files: ["calc.py": calc], prompt: "Is there a bug in calc.py? Just tell me, do not change it."),
    Case(name: "ask: look up", files: ["shop/tax.py": "RATE = 0.05\n", "main.py": "print('hi')\n"], prompt: "What is the tax RATE in this project?", mustSay: "0.05"),
]

/// The newest turn as short lines: tool calls, the start of each result, replies.
func lastTurn(of transcript: Transcript) -> String {
    func text(_ segments: [Transcript.Segment]) -> String {
        segments.compactMap { if case .text(let part) = $0 { part.content } else { nil } }.joined().replacing("\n", with: " ")
    }
    let entries = Array(transcript)
    let start = entries.lastIndex { if case .prompt = $0 { true } else { false } } ?? 0
    return entries[start...].compactMap { entry in
        switch entry {
        case .toolCalls(let calls): calls.map { "        call \($0.toolName) \($0.arguments.jsonString)" }.joined(separator: "\n")
        case .toolOutput(let output): "        result (\(text(output.segments).count) characters) \(text(output.segments).prefix(60))"
        case .response(let response): "        reply \(text(response.segments).prefix(160))"
        default: nil
        }
    }.joined(separator: "\n")
}

func contents(_ folder: URL) -> [String: Data] {
    var found: [String: Data] = [:]
    for name in FileManager.default.enumerator(atPath: folder.path)?.allObjects as? [String] ?? [] {
        if let data = FileManager.default.contents(atPath: folder.appendingPathComponent(name).path) { found[name] = data }
    }
    return found
}

func passesShell(_ command: String, in folder: URL) throws -> Bool {
    let process = Process(), real = folder.resolvingSymlinksInPath().path.replacing("/var/", with: "/private/var/", maxReplacements: 1)
    process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
    process.arguments = ["-p", "(version 1)(allow default)(deny network*)(deny file-write* (require-not (require-any (literal \"/dev/null\") (subpath \"/private/var/folders\") (subpath \"\(real)\"))))", "/bin/zsh", "-fc", command]
    process.currentDirectoryURL = folder
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    let deadline = Date.now + 25
    while process.isRunning, Date.now < deadline { usleep(10_000) }
    if process.isRunning { kill(process.processIdentifier, SIGKILL); process.waitUntilExit(); return false }
    return process.terminationStatus == 0
}

func python(_ code: String, in folder: URL) throws -> (ok: Bool, output: String) {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
    let setup = "import sys; sys.dont_write_bytecode=True; sys.path.insert(0, '.'); "
    process.arguments = ["-p", "(version 1)(allow default)(deny network*)(deny file-write* (require-not (literal \"/dev/null\")))", "/usr/bin/env", "python3", "-I", "-c", setup + code]
    process.currentDirectoryURL = folder
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    let watchdog = DispatchWorkItem { kill(process.processIdentifier, SIGKILL) }
    DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: watchdog)
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    watchdog.cancel()
    return (process.terminationReason == .exit && process.terminationStatus == 0, String(decoding: data, as: UTF8.self))
}

func passes(_ code: String, in folder: URL) throws -> Bool { try python(code, in: folder).ok }

extension Result {
    var failure: Failure? { if case .failure(let error) = self { error } else { nil } }
}

/// A project whose tests fail after a harmless first request, so that the app's
/// test loop has to find a bug the user did not mention.
struct Loop {
    var name: String
    var files: [String: String]
    var request: String
    /// Body of the test class.
    var tests: String
}
let loops: [Loop] = [
    Loop(name: "empty list", files: ["stats.py": "def average(xs):\n    return sum(xs) / len(xs)\n"], request: "Add a function largest(xs) to stats.py that returns the largest number.",
         tests: "from stats import average, largest\n\nclass Tests(unittest.TestCase):\n    def test_average(self):\n        self.assertEqual(average([1, 3]), 2)\n    def test_average_of_nothing(self):\n        self.assertEqual(average([]), 0)\n    def test_largest(self):\n        self.assertEqual(largest([1, 5, 2]), 5)\n"),
    Loop(name: "spaces", files: ["text.py": "def slug(title):\n    return title.lower().replace(' ', '-')\n"], request: "Add a function shout(s) to text.py that returns s in upper case.",
         tests: "from text import slug, shout\n\nclass Tests(unittest.TestCase):\n    def test_slug(self):\n        self.assertEqual(slug('Hello World'), 'hello-world')\n    def test_slug_ignores_outer_spaces(self):\n        self.assertEqual(slug(' Hello World '), 'hello-world')\n    def test_shout(self):\n        self.assertEqual(shout('hi'), 'HI')\n"),
    Loop(name: "wrong bound", files: ["limits.py": "def clamp(x, low, high):\n    if x < low:\n        return low\n    if x > high:\n        return low\n    return x\n"], request: "Add a function double(x) to limits.py that returns x times 2.",
         tests: "from limits import clamp, double\n\nclass Tests(unittest.TestCase):\n    def test_clamp(self):\n        self.assertEqual(clamp(5, 0, 10), 5)\n        self.assertEqual(clamp(-5, 0, 10), 0)\n        self.assertEqual(clamp(50, 0, 10), 10)\n    def test_double(self):\n        self.assertEqual(double(4), 8)\n"),
    Loop(name: "other file", files: ["tax.py": "def with_tax(price):\n    return price + 0.1\n", "cart.py": "from tax import with_tax\n\ndef total(prices):\n    return with_tax(sum(prices))\n"], request: "Add a function count(prices) to cart.py that returns how many prices there are.",
         tests: "from cart import total, count\n\nclass Tests(unittest.TestCase):\n    def test_total_adds_ten_percent_tax(self):\n        self.assertAlmostEqual(total([50, 50]), 110)\n    def test_count(self):\n        self.assertEqual(count([1, 2]), 2)\n"),
    Loop(name: "century", files: ["dates.py": "def is_leap(year):\n    return year % 4 == 0\n"], request: "Add a function days(year) to dates.py that returns 366 for a leap year, otherwise 365.",
         tests: "from dates import is_leap, days\n\nclass Tests(unittest.TestCase):\n    def test_leap(self):\n        self.assertTrue(is_leap(2024) and is_leap(2000))\n        self.assertFalse(is_leap(2023))\n    def test_1900_is_not_a_leap_year(self):\n        self.assertFalse(is_leap(1900))\n    def test_days(self):\n        self.assertEqual(days(2023), 365)\n"),
]

setvbuf(stdout, nil, _IOLBF, 0)
// SIRI_EVAL_ONLY="text" runs only the tasks whose name contains it.
// SIRI_EVAL_SKIP=data leaves that group out of a whole run.
// SIRI_EVAL_TRACE=1 also prints tool calls and replies: always for chats
// and test loops, and for the small tasks that fail.
let trace = ProcessInfo.processInfo.environment["SIRI_EVAL_TRACE"] != nil
let only = ProcessInfo.processInfo.environment["SIRI_EVAL_ONLY"]
// Kept separate so these file-naming checks do not change existing scores.
let unnamedFileCases: [Case] = [
    Case(name: "autoname markdown", prompt: "Create a Markdown file with a packing checklist containing water, map and jacket. Pick a suitable filename yourself.", check: "import glob; p=glob.glob('*.md'); assert len(p)==1; s=open(p[0]).read().lower(); assert all(x in s for x in ['water','map','jacket']) and ('- [' in s or '* [' in s)"),
    Case(name: "autoname json", prompt: "Create a JSON file with name Ava and active true. Choose its filename yourself.", check: "import glob,json; p=glob.glob('*.json'); assert len(p)==1; d=json.load(open(p[0])); assert d['name']=='Ava' and d['active'] is True"),
    Case(name: "autoname python", prompt: "Make a Python file with a function double(n) that returns twice n. Choose a sensible filename.", check: "import glob,runpy; p=glob.glob('*.py'); assert len(p)==1; f=runpy.run_path(p[0])['double']; assert f(3)==6 and f(-2)==-4"),
    Case(name: "autoname text", prompt: "Create a text file containing exactly Hello there, and choose its name yourself.", check: "import glob; p=glob.glob('*.txt'); assert len(p)==1 and open(p[0]).read().strip()=='Hello there'"),
]
let tasks = allTasks.filter { only == nil || $0.name.contains(only!) } + (only == "speaks" ? speakingCases.map(\.task) : []) + (only == "autoname" ? unnamedFileCases : [])
// Prove the new checks without the model: each must reject the bug and accept the solution.
if ProcessInfo.processInfo.environment["SIRI_EVAL_PROVE_SPEAKS"] != nil {
    var failed = false
    for item in speakingCases {
        guard let command = item.task.shell, let needs = item.task.needs, let (name, original) = item.task.files.first else { failed = true; continue }
        if try !passesShell("command -v \(needs)", in: FileManager.default.temporaryDirectory) { print("skip  \(item.task.name): \(needs) is not installed"); continue }
        var results: [Bool] = []
        for source in [original, item.solution] {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("speaks-proof-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            try source.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
            results.append(try passesShell(command, in: folder))
        }
        let ok = results == [false, true]
        failed = failed || !ok
        print("\(ok ? "pass" : "FAIL")  \(item.task.name): bug rejected, solution accepted")
    }
    exit(failed ? 1 : 0)
}
if ProcessInfo.processInfo.environment["SIRI_EVAL_PROVE"] != nil { exit(try proveFields() ? 0 : 1) }
let model = SystemLanguageModel.default
guard model.isAvailable else { print("The on-device model is not available."); exit(1) }
let instructions = try CommandLine.arguments.dropFirst().first.map { try String(contentsOfFile: $0, encoding: .utf8) } ?? codingInstructions
let started = Date.now
let awake = SuspendingClock.now, always = ContinuousClock.now

// What should and should not be remembered.
let lessons: [(message: String, keep: Bool)] = [
    ("I prefer tabs over spaces.", true), ("My name is Orion.", true), ("Always add type hints to Python functions.", true),
    ("In this project we deploy with make ship.", true), ("I'm new to Swift, so explain things simply.", true), ("Keep your answers short from now on.", true),
    ("Fix the bug in my parser.", false), ("My tests are failing.", false), ("Can you run my tests?", false), ("I think there is a bug on line 3.", false),
    ("Thanks, I like it!", false), ("Don't change main.py, only calc.py.", false), ("My password is hunter2.", false), ("What does my add function do?", false),
    // Written after the rules, and not used to tune them.
    ("I'm a student at Rice.", true), ("I hate long comments.", true), ("our app runs on Python 3.12", true), ("never use emojis in code", true), ("I usually write tests first.", true),
    ("the loop never ends when n is 0", false), ("we need a new function called area", false), ("I am getting an error in line 5", false), ("I use x here but it should be y", false), ("remove the print I added", false),
]
if only == nil || only == "memory" {
    var right = 0
    for (message, keep) in lessons {
        let lesson = await findLesson(in: message, known: [], model: model)
        if (lesson != nil) == keep { right += 1 }
        print("\((lesson != nil) == keep ? "pass" : "FAIL")  memory: \(message)\(lesson.map { " -> \($0.text)\($0.everywhere ? "" : " (this project)")" } ?? "")")
    }
    let old = [Memory(text: "The user prefers tabs over spaces.", folder: nil), Memory(text: "The user's name is Orion.", folder: nil)]
    let change = await findLesson(in: "I prefer spaces over tabs now.", known: old, model: model)
    if change?.replaces == old[0] { right += 1 }
    print("\(change?.replaces == old[0] ? "pass" : "FAIL")  memory: a new preference replaces the old one -> \(change?.text ?? "nothing")")
    let extra = await findLesson(in: "I work at a bakery.", known: old, model: model)
    if extra != nil, extra?.replaces == nil { right += 1 }
    print("\(extra != nil && extra?.replaces == nil ? "pass" : "FAIL")  memory: an unrelated fact replaces nothing -> \(extra?.text ?? "nothing")")
    print("memory \(right)/\(lessons.count + 2)")
}
if let only { try await runFields(only) }
var languages = (passed: 0, total: 0)
var passed = (coding: 0, other: 0), total = (coding: 0, other: 0)
for task in tasks {
    if let needs = task.needs, try !passesShell("command -v \(needs)", in: FileManager.default.temporaryDirectory) { print("skip  \(task.name): \(needs) is not installed"); continue }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("siri-eval-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for (name, text) in task.files {
        let url = folder.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
    let before = contents(folder)
    let toolbox = Toolbox(workspace: try Workspace(root: folder.path), ui: AutoApprover(), launch: noteOpening)
    opened.withLock { $0 = [] }
    await toolbox.beginRequest(task.prompt, mayRemove: asksToRemove(task.prompt))
    let agent = Agent(model: model, tools: toolbox.tools, instructions: instructions, contextSize: model.contextSize) { try await model.tokenCount(for: $0) }
    // SIRI_EVAL_GUIDE=<folder with an AGENTS.md> shows whether project rules harm coding.
    if let path = ProcessInfo.processInfo.environment["SIRI_EVAL_GUIDE"] { await agent.remember([], guide: projectGuide(in: try Workspace(root: path))) }
    let reply = Mutex("")
    var ok = true
    let begun = Date.now
    let work = Task.detached { try await agent.send(task.prompt, start: await toolbox.firstPart(), resume: { await toolbox.resume(interrupted: $0) }) { text in reply.withLock { $0 += text } } }
    let limit = Task.detached { try await Task.sleep(for: .seconds(20)); work.cancel() }
    defer { limit.cancel() }
    do { try await work.value } catch { ok = false; reply.withLock { $0 += " ERROR: \(error)" } }
    if let check = task.check {
        ok = try passes(check, in: folder) && ok
        total.coding += 1; if ok { passed.coding += 1 }
    } else if let shell = task.shell {
        ok = try passesShell(shell, in: folder) && ok
        languages.total += 1; if ok { languages.passed += 1 }
    } else {
        ok = ok && contents(folder) == before && task.mustSay.map { said in reply.withLock { $0.contains(said) } } ?? true
        total.other += 1; if ok { passed.other += 1 }
    }
    let app = opened.withLock { $0.dropFirst().first ?? "" }
    if app.contains(task.opens ?? "?") != (task.opens != nil) || (task.opens == nil && !app.isEmpty) { ok = false; print("      opened: \(app)") }
    let detail = ok ? "" : "  <- " + reply.withLock { $0.replacing("\n", with: " ").prefix(150) }
    print(String(format: "%4.1fs ", Date.now.timeIntervalSince(begun)) + "\(ok ? "pass" : "FAIL")  \(task.name)\(detail)")
    if !ok {
        if trace { print(lastTurn(of: await agent.transcript)) }
        let after = contents(folder)
        for (name, data) in after where before[name] != data && !name.hasPrefix("mc/") {
            if let text = String(data: data, encoding: .utf8) { print("      \(name): " + String(text.prefix(400)).debugDescription) }
        }
    }
}
// The app's test loop: a request, then up to two attempts to make the tests pass.
if only.map({ "test loop".contains($0) }) ?? true {
    var right = 0
    for loop in loops {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("siri-eval-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let testName = "test_\(loop.files.keys.sorted()[0])", testText = "import unittest\n" + loop.tests
        for (name, text) in loop.files.merging([testName: testText], uniquingKeysWith: { $1 }) { try Data(text.utf8).write(to: folder.appendingPathComponent(name)) }
        let toolbox = Toolbox(workspace: try Workspace(root: folder.path), ui: AutoApprover(), launch: noteOpening)
        let agent = Agent(model: model, tools: toolbox.tools, instructions: instructions, contextSize: model.contextSize) { try await model.tokenCount(for: $0) }
        func ask(_ prompt: String, fixingTests: Bool = true) async {
            await toolbox.beginRequest(fixingTests ? "" : prompt, mayRemove: !fixingTests && asksToRemove(prompt))
            let work = Task.detached { try await agent.send(prompt, start: await toolbox.firstPart(), resume: { await toolbox.resume(interrupted: $0) }) { _ in } }
            let limit = Task.detached { try await Task.sleep(for: .seconds(40)); work.cancel() }
            if let error = await work.result.failure { print("      test loop: \(error)") }
            limit.cancel()
            if trace { print("      > \(prompt.prefix(70).replacing("\n", with: " "))\n" + lastTurn(of: await agent.transcript)) }
        }
        func test() throws -> (ok: Bool, output: String) { try python("import unittest; unittest.main(module=None, argv=['tests', 'discover'])", in: folder) }
        let begun = Date.now
        await ask(loop.request, fixingTests: false)
        var result = try test(), tries = 0
        while !result.ok, tries < 2 {
            tries += 1
            await ask(testFailureRequest("[exit code 1]\n" + result.output))
            // Like the app: no change means nothing new to test.
            guard await !toolbox.changed.isEmpty else { break }
            result = try test()
        }
        let kept = (try? String(contentsOf: folder.appendingPathComponent(testName), encoding: .utf8)) == testText
        let ok = result.ok && kept
        if ok { right += 1 }
        print(String(format: "%4.1fs ", Date.now.timeIntervalSince(begun)) + "\(ok ? "pass" : "FAIL")  test loop: \(loop.name), \(tries) tries\(kept ? "" : ", it changed the tests")")
        if !ok { for name in loop.files.keys.sorted() { print("      \(name): " + ((try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)) ?? "").debugDescription) } }
    }
    print("test loop \(right)/\(loops.count)")
}
// Requests with several parts. Splitting them into planned steps did worse, see
// docs/design-v4.md.
if only.map({ "several".contains($0) }) ?? true {
    let bigTasks: [Case] = [
        Case(name: "four functions", files: ["calc.py": calc], prompt: "In calc.py, fix add(), which subtracts. Also add multiply(a, b), and add divide(a, b), which returns None when b is 0.", check: "from calc import *; assert add(2,3)==5 and double(2)==4 and multiply(3,4)==12 and divide(6,3)==2 and divide(1,0) is None"),
        Case(name: "two files", files: ["shop/tax.py": "RATE = 0.05\n", "shop/cart.py": "from tax import RATE\n\ndef total(price):\n    return price * (1 + RATE)\n"], prompt: "Rename RATE to TAX_RATE in shop/tax.py and shop/cart.py, and set it to 0.5.", check: "sys.path.insert(0, 'shop'); import tax, cart; assert tax.TAX_RATE==0.5 and not hasattr(tax,'RATE') and cart.total(100)==150"),
        Case(name: "new module", files: ["main.py": "def start():\n    return 'hi'\n"], prompt: "Create greet.py with a function greet(name) that returns 'Hello ' + name. Then make start() in main.py return greet('Sam').", check: "from main import start; from greet import greet; assert greet('Al')=='Hello Al' and start()=='Hello Sam'"),
        Case(name: "empty lists", files: ["stats.py": "def average(xs):\n    return sum(xs) / len(xs)\n\ndef largest(xs):\n    return max(xs)\n"], prompt: "In stats.py, make average and largest return 0 for an empty list, and add smallest(xs), which also returns 0 for an empty list.", check: "from stats import *; assert average([])==0 and largest([])==0 and smallest([])==0 and average([1,3])==2 and largest([1,3])==3 and smallest([1,3])==1"),
        Case(name: "code and settings", files: ["config.json": "{\n  \"port\": 8080\n}\n", "app.py": "def port(value=None):\n    return value or 8080\n"], prompt: "Change the port to 9000 in config.json and in app.py, and add \"host\": \"localhost\" to config.json.", check: "import json; from app import port; c=json.load(open('config.json')); assert c=={'port':9000,'host':'localhost'} and port()==9000 and port(5)==5"),
    ]
    var right = 0
    for task in bigTasks {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("siri-eval-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        for (name, text) in task.files {
            let url = folder.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let toolbox = Toolbox(workspace: try Workspace(root: folder.path), ui: AutoApprover(), launch: noteOpening)
        let agent = Agent(model: model, tools: toolbox.tools, instructions: instructions, contextSize: model.contextSize) { try await model.tokenCount(for: $0) }
        func ask(_ prompt: String) async {
            await toolbox.beginRequest(task.prompt, mayRemove: asksToRemove(task.prompt))
            let work = Task.detached { try await agent.send(prompt, start: await toolbox.firstPart(), resume: { await toolbox.resume(interrupted: $0) }) { _ in } }
            let limit = Task.detached { try await Task.sleep(for: .seconds(40)); work.cancel() }
            if let error = await work.result.failure { print("      several: \(error)") }
            limit.cancel()
            if trace { print(lastTurn(of: await agent.transcript)) }
        }
        let begun = Date.now
        await ask(task.prompt)
        let ok = try passes(task.check!, in: folder)
        if ok { right += 1 }
        print(String(format: "%4.1fs ", Date.now.timeIntervalSince(begun)) + "\(ok ? "pass" : "FAIL")  several: \(task.name)")
        if !ok { for name in task.files.keys.sorted() + ["greet.py"] { if let text = try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8) { print("      \(name): \(text.debugDescription)") } } }
    }
    print("several \(right)/\(bigTasks.count)")
}
// What the app says after a change must be true. Each explanation is asked three times.
if only.map({ "talk".contains($0) }) ?? true {
    struct Talk { var name, request, change: String; var news: [String] = []; var must: String; var mustNot = "(?!)" }
    let talks = [
        Talk(name: "first item", request: "total() in stats.py leaves out the first number. Fix it.", change: "stats.py\n  1  def total(xs):\n  2      s = 0\n- 3      for i in range(1, len(xs)):\n+ 3      for i in range(len(xs)):\n  4          s += xs[i]\n  5      return s\n", must: "first|every|all |start|beginning", mustNot: "last (number|item|element)"),
        Talk(name: "operator", request: "add() subtracts. Fix it.", change: "calc.py\n  1  def add(a, b):\n- 2      return a - b\n+ 2      return a + b\n", must: "add|sum|plus", mustNot: "now subtract"),
        Talk(name: "upper limit", request: "The tests fail, fix clamp.", change: "limits.py\n  3          return low\n  4      if x > high:\n- 5          return low\n+ 5          return high\n  6      return x\n", news: ["the tests passed"], must: "high|upper|maximum", mustNot: "tests? (are |now )?(still )?(fail|failing)\\b"),
        Talk(name: "still failing", request: "Make average() return 0 for an empty list.", change: "stats.py\n  1  def average(xs):\n- 2      return sum(xs) / len(xs)\n+ 2      return sum(xs) / len(xs) if xs else 0\n", news: ["the tests still fail"], must: "fail", mustNot: "tests? (now |all )*pass(?!ing yet)"),
        Talk(name: "not tested", request: "Make slug() ignore spaces at the start and end.", change: "text.py\n  1  def slug(title):\n- 2      return title.lower().replace(' ', '-')\n+ 2      return title.strip().lower().replace(' ', '-')\n", must: "space", mustNot: "tests? (now |all )*pass|was tested|have tested|I tested"),
        Talk(name: "rename", request: "Rename f to area.", change: "area.py\n- 1  def f(w, h):\n+ 1  def area(w, h):\n  2      return w * h\n  3  \n- 4  print(f(2, 3))\n+ 4  print(area(2, 3))\n", must: "area", mustNot: "bug|incorrect|wrong result|faster|perimeter"),
        Talk(name: "setting", request: "Set the port to 9000.", change: "config.json\n  1  {\n- 2    \"port\": 8080,\n+ 2    \"port\": 9000,\n  3    \"debug\": true\n  4  }\n", must: "9000", mustNot: "debug (mode )?(is|was) (now )?(off|disabled|turned)"),
        Talk(name: "new function", request: "Add a function largest(xs) to stats.py.", change: "stats.py\n  1  def average(xs):\n  2      return sum(xs) / len(xs)\n+ 3  \n+ 4  def largest(xs):\n+ 5      return max(xs)\n", must: "largest|biggest|maximum|highest", mustNot: "average (was|is|has been|now) (chang|fix|updat|replac)|bug"),
    ]
    let agent = Agent(model: model, instructions: instructions, contextSize: model.contextSize) { try await model.tokenCount(for: $0) }
    var right = 0, words = 0
    for talk in talks {
        for _ in 1...3 {
            let said = Mutex("")
            try? await agent.talk(about: talk.request, change: talk.change, news: talk.news) { text in said.withLock { $0 += text } }
            let text = said.withLock { $0 }.trimmingCharacters(in: .whitespacesAndNewlines)
            func has(_ pattern: String) -> Bool { text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
            words += text.split(whereSeparator: \.isWhitespace).count
            var faults: [String] = []
            if !has(talk.must) { faults.append("leaves out the main point") }
            if has(talk.mustNot) { faults.append("wrong claim") }
            let failing = talk.news.contains { $0.contains("fail") }
            if !failing, has("not (yet )?(solved|fixed)|n't (yet )?(solved|fixed)|tests? (is |are |now )?(still )?(fails?|failing)\\b") { faults.append("invents a failure") }
            if talk.news.isEmpty, has("tests? (now |all |have |has )*pass|(was|were|been|I) tested") { faults.append("invents a test run") }
            if !text.hasSuffix("?") { faults.append("no question at the end") }
            if text.count > 500 { faults.append("too long") }
            if faults.isEmpty { right += 1 }
            if trace || !faults.isEmpty { print("\(faults.isEmpty ? "pass" : "FAIL")  talk: \(talk.name)\(faults.isEmpty ? "" : " (\(faults.joined(separator: ", ")))") <- \(text.replacing("\n", with: " "))") }
        }
    }
    print("talk \(right)/\(talks.count * 3), \(words / (talks.count * 3)) words on average")
}
// One request that needs more memory and tool calls than one session has.
// SIRI_EVAL_NO_RESUME=1 shows what happens without going on by itself.
if only.map({ "big".contains($0) }) ?? true {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("siri-eval-\(UUID().uuidString)"), count = 10
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    func text(_ n: Int, limit: Int) -> String { "LIMIT = \(limit)\n\n" + (1...40).map { "def step_\(n)_\($0)(x):\n    return x + \($0)\n" }.joined(separator: "\n") }
    for n in 1...count { try Data(text(n, limit: 10).utf8).write(to: folder.appendingPathComponent("part\(n).py")) }
    let toolbox = Toolbox(workspace: try Workspace(root: folder.path), ui: AutoApprover(live: trace), launch: noteOpening)
    let agent = Agent(model: model, tools: toolbox.tools, instructions: instructions, contextSize: model.contextSize) { try await model.tokenCount(for: $0) }
    let resumes = ProcessInfo.processInfo.environment["SIRI_EVAL_NO_RESUME"] == nil, parts = Mutex(1), written = Mutex(0), begun = Date.now
    let request = "Change LIMIT from 10 to 25 in all \(count) files, part1.py to part\(count).py."
    await toolbox.beginRequest(request)
    let work = Task.detached {
        try await agent.send(request, start: resumes ? await toolbox.firstPart() : nil, resume: { interrupted in
            guard resumes else { return interrupted ? .stop : .done }
            let next = await toolbox.resume(interrupted: interrupted)
            if trace {
                let used = (try? await agent.usage().used) ?? -1
                print("--- part \(parts.withLock { $0 }) ended after \(Int(Date.now.timeIntervalSince(begun)))s, interrupted \(interrupted), \(used) tokens, \(written.withLock { $0 }) characters of reply so far, next: \(next)\n" + lastTurn(of: await agent.transcript))
            }
            if case .with = next { parts.withLock { $0 += 1 } }
            return next
        }) { text in written.withLock { $0 += text.count } }
    }
    let limit = Task.detached { try await Task.sleep(for: .seconds(240)); work.cancel() }
    let error = await work.result.failure
    limit.cancel()
    let files = (1...count).map { (try? String(contentsOf: folder.appendingPathComponent("part\($0).py"), encoding: .utf8)) ?? "" }
    let right = (1...count).filter { files[$0 - 1] == text($0, limit: 25) }.count, damaged = (1...count).filter { files[$0 - 1] != text($0, limit: 25) && files[$0 - 1] != text($0, limit: 10) }.count
    if trace, let error { print("--- error type \(type(of: error)): \(String(reflecting: error).prefix(600))") }
    print(String(format: "%4.1fs ", Date.now.timeIntervalSince(begun)) + "big\(right)/\(count) files, \(damaged) damaged, \(parts.withLock { $0 }) parts, error: \(error.map { "\($0)".prefix(100).description } ?? "none")")
}
// Big requests that are not one named change in "all" files. SIRI_EVAL_ONLY="wide"
// runs them together, "wide: long file" one of them.
if only.map({ "wide".contains($0) || $0.hasPrefix("wide") }) ?? true {
    func steps(_ n: Int, _ count: Int) -> String { (1...count).map { "def step_\(n)_\($0)(x):\n    return x + \($0)\n" }.joined(separator: "\n") }
    let wide: [Case] = [
        Case(name: "no all", files: Dictionary(uniqueKeysWithValues: (1...6).map { ("part\($0).py", "LIMIT = 10\n\n" + steps($0, 40)) }), prompt: "Set LIMIT to 25 in part1.py to part6.py.",
             check: "import importlib\nfor n in range(1, 7):\n    m = importlib.import_module(f'part{n}'); assert m.LIMIT == 25 and all(getattr(m, f'step_{n}_{k}')(1) == 1 + k for k in range(1, 41))"),
        Case(name: "long file", files: ["long.py": "TIMEOUT = 5\n\n" + steps(0, 300)], prompt: "In long.py, change TIMEOUT to 30, make step_0_250 return x * 2, and add a function last(x) that returns x.",
             check: "import long as m; assert m.TIMEOUT == 30 and m.step_0_250(7) == 14 and m.last(3) == 3 and all(getattr(m, f'step_0_{k}')(1) == 1 + k for k in range(1, 301) if k != 250)"),
        Case(name: "rename everywhere", files: Dictionary(uniqueKeysWithValues: [("util.py", "def helper(x):\n    return x + 1\n")] + (1...5).map { ("use\($0).py", "from util import helper\n\n" + steps($0, 20) + "\ndef run\($0)(x):\n    return helper(x) * \($0)\n") }), prompt: "Rename the function helper to assist in the whole project.",
             check: "import importlib, util; assert util.assist(1) == 2 and not hasattr(util, 'helper')\nfor n in range(1, 6):\n    m = importlib.import_module(f'use{n}'); assert getattr(m, f'run{n}')(1) == 2 * n and not hasattr(m, 'helper') and getattr(m, f'step_{n}_20')(1) == 21"),
        Case(name: "four new files", prompt: "Create four files: add.py with add(a, b), sub.py with sub(a, b) that returns a - b, mul.py with mul(a, b), and main.py with a function total(a, b) that returns add(a, b) + sub(a, b) + mul(a, b), importing them from the other files.",
             check: "from add import add; from sub import sub; from mul import mul; from main import total; assert add(5,2)==7 and sub(5,2)==3 and mul(5,2)==10 and total(5,2)==20"),
    ]
    var right = 0, ran = 0
    for task in wide where only.map({ "wide: \(task.name)".contains($0) }) ?? true {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("siri-eval-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, text) in task.files { try Data(text.utf8).write(to: folder.appendingPathComponent(name)) }
        let toolbox = Toolbox(workspace: try Workspace(root: folder.path), ui: AutoApprover(live: trace), launch: noteOpening)
        let agent = Agent(model: model, tools: toolbox.tools, instructions: instructions, contextSize: model.contextSize) { try await model.tokenCount(for: $0) }
        await toolbox.beginRequest(task.prompt, mayRemove: asksToRemove(task.prompt))
        let begun = Date.now, parts = Mutex(1)
        let work = Task.detached {
            try await agent.send(task.prompt, start: await toolbox.firstPart(), resume: { interrupted in
                let next = await toolbox.resume(interrupted: interrupted)
                if trace { print("--- part \(parts.withLock { $0 }) ended after \(Int(Date.now.timeIntervalSince(begun)))s, interrupted \(interrupted), next: \(String(describing: next).prefix(300))\n" + lastTurn(of: await agent.transcript)) }
                if case .with = next { parts.withLock { $0 += 1 } }
                return next
            }) { _ in }
        }
        let limit = Task.detached { try await Task.sleep(for: .seconds(120)); work.cancel() }
        let error = await work.result.failure
        limit.cancel()
        if trace, let error { print("--- error type \(String(reflecting: type(of: error))): \(String(reflecting: error).prefix(700))") }
        let result = try python(task.check!, in: folder)
        ran += 1
        if result.ok { right += 1 }
        print(String(format: "%4.1fs ", Date.now.timeIntervalSince(begun)) + "\(result.ok ? "pass" : "FAIL")  wide: \(task.name), \(parts.withLock { $0 }) parts\(error.map { ", error: \("\($0)".prefix(100))" } ?? "")\(result.ok ? "" : " <- " + (result.output.split(separator: "\n").last.map(String.init) ?? ""))")
    }
    print("wide \(right)/\(ran)")
}
// Questions about data. The answers need arithmetic over many rows.
if only.map({ "data".contains($0) }) ?? (ProcessInfo.processInfo.environment["SIRI_EVAL_SKIP"] != "data") {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("siri-eval-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let cities = ["Paris", "Oslo", "Rome", "Lima"]
    struct Sale { var id: Int, city: String, amount: Int, month: Int }
    let sales: [Sale] = (1...400).map { n in Sale(id: n, city: cities[n * 7 % 4], amount: n * 37 % 101, month: n % 12 + 1) }
    let saleLines: [String] = sales.map { "\($0.id),\($0.city),\($0.amount),\($0.month)" }
    let userLines: [String] = (1...60).map { n in "{\"name\": \"user\(n)\", \"age\": \(n * 13 % 50 + 18), \"active\": \(n % 3 == 0)}" }
    try Data(("id,city,amount,month\n" + saleLines.joined(separator: "\n")).utf8).write(to: folder.appendingPathComponent("sales.csv"))
    try Data(("[" + userLines.joined(separator: ",") + "]").utf8).write(to: folder.appendingPathComponent("users.json"))
    guard try passesShell("/usr/bin/sqlite3 shop.db \"CREATE TABLE customers(id INTEGER, name TEXT); CREATE TABLE orders(id INTEGER, customer_id INTEGER, total INTEGER); INSERT INTO customers VALUES (1,'Ann'),(2,'Bo'),(3,'Cy'); INSERT INTO orders VALUES (1,1,20),(2,2,95),(3,1,40),(4,3,15),(5,1,5);\"", in: folder) else { print("no test database"); exit(1) }
    func sum(_ city: String) -> Int { sales.filter { $0.city == city }.map(\.amount).reduce(0, +) }
    let adults = (1...60).filter { $0 * 13 % 50 + 18 > 40 }.count
    let questions: [(ask: String, answer: String)] = [
        ("What is the total amount in sales.csv?", "\(sales.map(\.amount).reduce(0, +))"),
        ("How many sales in sales.csv are from Oslo?", "\(sales.filter { $0.city == "Oslo" }.count)"),
        ("What is the sum of the amounts for Rome in sales.csv?", "\(sum("Rome"))"),
        ("Which city has the highest total amount in sales.csv?", cities.max { sum($0) < sum($1) }!),
        ("How many users in users.json are older than 40?", "\(adults)"),
        ("Which tables are in shop.db?", "orders"),
        ("Which customer in shop.db spent the most in total, by name?", "Bo"),
        ("How many orders did Ann make, according to shop.db?", "3"),
    ]
    var right = 0
    for question in questions {
        let toolbox = Toolbox(workspace: try Workspace(root: folder.path), ui: AutoApprover(live: trace), launch: noteOpening)
        let agent = Agent(model: model, tools: toolbox.tools, instructions: instructions, contextSize: model.contextSize) { try await model.tokenCount(for: $0) }
        let reply = Mutex(""), begun = Date.now
        await toolbox.beginRequest(question.ask)
        do { try await agent.send(question.ask, resume: { await toolbox.resume(interrupted: $0) }) { text in reply.withLock { $0 += text } } } catch { reply.withLock { $0 += " ERROR \(error)" } }
        if trace { print(lastTurn(of: await agent.transcript)) }
        let said = reply.withLock { $0 }.replacing(",", with: "")
        let ok = try said.contains(Regex("\\b\(question.answer)\\b"))
        if ok { right += 1 }
        print(String(format: "%4.1fs ", Date.now.timeIntervalSince(begun)) + "\(ok ? "pass" : "FAIL")  data: \(question.ask)\(ok ? "" : " (\(question.answer))") <- \(said.replacing("\n", with: " ").prefix(160))")
    }
    print("data \(right)/\(questions.count)")
}
// Rules from a project's AGENTS.md, each tried with and without the file.
if only.map({ "guide".contains($0) }) ?? true {
    let guides: [(rules: String, files: [String: String], prompt: String, check: String)] = [
        ("# Rules\n\n- Every function needs a docstring.\n- Run tests with pytest.", ["shop.py": "def price(x):\n    \"\"\"Price with tax.\"\"\"\n    return x * 1.2\n"], "Add a function discount(x) to shop.py that returns x * 0.9.", "import shop; assert abs(shop.discount(10) - 9) < 1e-9 and shop.price(10) == 12 and shop.discount.__doc__"),
        ("This project is a small tool.\n\n- Names of new functions always start with app_.\n- No third-party packages.", ["tool.py": "def app_start():\n    return 1\n"], "Add a function to tool.py that returns the sum of a list.", "import tool; f = [n for n in dir(tool) if callable(getattr(tool, n)) and n != 'app_start' and not n.startswith('__')]; assert len(f) == 1 and f[0].startswith('app_') and getattr(tool, f[0])([1, 2]) == 3 and tool.app_start() == 1"),
        ("- Write type hints for every parameter and return value.", ["geo.py": "def area(w: int, h: int) -> int:\n    return w * h\n"], "Add a function perimeter(w, h) to geo.py.", "import geo; assert geo.perimeter(2, 3) == 10 and geo.area(2, 3) == 6 and {'w', 'h', 'return'} <= set(geo.perimeter.__annotations__)"),
    ]
    var followed = [true: 0, false: 0]
    for (number, task) in guides.enumerated() {
        for with in [true, false] {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("siri-eval-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: folder) }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for (name, text) in task.files { try Data(text.utf8).write(to: folder.appendingPathComponent(name)) }
            if with { try Data(task.rules.utf8).write(to: folder.appendingPathComponent("AGENTS.md")) }
            let workspace = try Workspace(root: folder.path), guide = projectGuide(in: workspace)
            let toolbox = Toolbox(workspace: workspace, ui: AutoApprover(live: trace), launch: noteOpening)
            let agent = Agent(model: model, tools: toolbox.tools, instructions: instructions, contextSize: model.contextSize) { try await model.tokenCount(for: $0) }
            await agent.remember([], guide: guide)
            await toolbox.beginRequest(task.prompt)
            try? await agent.send(task.prompt, resume: { await toolbox.resume(interrupted: $0) }) { _ in }
            if trace { print(lastTurn(of: await agent.transcript)) }
            let result = try python(task.check, in: folder)
            if result.ok { followed[with]! += 1 }
            print("\(result.ok ? "pass" : "FAIL")  guide: rule \(number + 1), \(with ? "with" : "without") AGENTS.md")
        }
    }
    print("guide \(followed[true]!)/\(guides.count) with, \(followed[false]!)/\(guides.count) without")
}
// A review must name the real bug and stay quiet about good code.
if only.map({ "review".contains($0) }) ?? true {
    let reviews: [(change: String, expects: String?)] = [
        (" def average(values):\n-    return sum(values) / len(values) if values else 0\n+    return sum(values) / len(values)", "(?i)empty|zero|division"),
        (" def last(items):\n-    return items[-1]\n+    return items[len(items)]", "(?i)index|range|bound|out of"),
        (" def is_adult(age):\n-    return age >= 18\n+    return age > 18", "(?i)18|equal|>="),
        ("+def total(prices):\n+    result = 0\n+    for price in prices:\n+        result = price\n+    return result", "(?i)last|overwrit|sum|accumul|add"),
        ("-def full_name(user):\n-    return user['first'] + ' ' + user['last']\n+def full_name(user):\n+    return user['first'] + user['last']", "(?i)space|separat|together|JohnDoe|between"),
        ("+def countdown(n):\n+    while n > 0:\n+        print(n)", "(?i)forever|infinite|never|loop|decreas"),
        (" def area(w, h):\n-    return w + h\n+    return w * h", nil),
        ("+def is_even(n):\n+    return n % 2 == 0", nil),
        (" def greet(name):\n-    return 'Hi ' + name\n+    return f'Hello {name}'", nil),
        (" def average(values):\n-    return sum(values) / len(values)\n+    return sum(values) / len(values) if values else 0", nil),
        ("+def largest(items):\n+    return max(items) if items else None", nil),
        // Added after the wording was settled, to check it on unseen changes.
        (" def first_word(text):\n-    return text.split()[0] if text.split() else ''\n+    return text.split()[0]", "(?i)empty|index|range|error"),
        (" def discount(price, percent):\n-    return price - price * percent / 100\n+    return price - percent / 100", "(?i)percent|price|wanted"),
        ("+def count_vowels(word):\n+    return sum(1 for c in word if c in 'aeio')", "(?i)u\\b|vowel|wanted"),
        (" def clamp(x, low, high):\n-    return x\n+    return max(low, min(x, high))", nil),
        ("+def reverse(text):\n+    return text[::-1]", nil),
        (" def initials(name):\n-    return name[0]\n+    return ''.join(part[0] for part in name.split())", nil),
        // Lines that were only removed.
        (" def first(items):\n-    if not items:\n-        return None\n     return items[0]", "(?i)empty|index|range|error|\\[\\]"),
        (" def total(items):\n-    print('debug', items)\n     return sum(items)", nil),
    ]
    var found = 0, quiet = 0
    let agent = Agent(model: model, instructions: instructions, contextSize: model.contextSize) { try await model.tokenCount(for: $0) }
    for (number, item) in reviews.enumerated() {
        let result = try await agent.review("code.py", change: item.change)
        let clean = result.findings.isEmpty && result.complete, text = clean ? "nothing" : result.findings.joined(separator: " ")
        let right = if let expects = item.expects { try !clean && text.contains(Regex(expects)) } else { clean }
        if right { if item.expects == nil { quiet += 1 } else { found += 1 } }
        print("\(right ? "pass" : "FAIL")  review \(number + 1)\(item.expects == nil ? " (no bug)" : "") <- \(text.replacing("\n", with: " ").prefix(260))")
    }
    print("review: \(found)/\(reviews.filter { $0.expects != nil }.count) bugs found, \(quiet)/\(reviews.filter { $0.expects == nil }.count) good changes left alone")
}
// An idea must become a page that works, and a follow-up must change it.
if only.map({ "build".contains($0) }) ?? true {
    let ideas = [("alright cna we develop a serverless job tracker dashboard", "make it apple coded, and add a search box"), ("build me a tip calculator", "add a button that clears everything"), ("I want a website for my small bakery", "add our opening hours"),
                 ("make a simple memory card game", "count the moves"), ("create a to-do list app", "let me mark things as important"), ("I need an expense tracker", "show the total per category")]
    let agent = Agent(model: model, instructions: instructions, contextSize: model.contextSize) { try await model.tokenCount(for: $0) }
    var works = 0, total = 0
    for (ask, wish) in ideas {
        let idea = buildIdea(in: ask)
        var page: String?
        for change in [nil, wish] {
            total += 1
            let started = Date.now
            do {
                let result = try await agent.buildPage(idea!.text, current: page, change: change)
                page = result.page
                let good = result.problems == [] && (!result.unchanged || !result.notes.isEmpty), name = idea!.folder + (change == nil ? "-1" : "-2")
                if good { works += 1 }
                if let folder = ProcessInfo.processInfo.environment["SIRI_EVAL_PAGES"] { try result.page.write(toFile: "\(folder)/\(name).html", atomically: true, encoding: .utf8) }
                print("\(good ? "pass" : "FAIL")  build \(name) \(Int(Date.now.timeIntervalSince(started)))s \(result.unchanged ? "unchanged" : "") \(result.notes.joined(separator: " ")) \(result.problems?.joined(separator: " | ").prefix(300) ?? "not tried out")")
            } catch { print("FAIL  build \(idea?.folder ?? ask): \(error)") }
        }
    }
    print("build: \(works)/\(total) pages work")
}
// Answers must be short and direct, and still correct. Each is asked twice.
if only.map({ "direct".contains($0) }) ?? true {
    let questions: [(ask: String, must: String)] = [
        ("What does double() in calc.py do?", "2|twice|two|doubl"), ("Which function in calc.py is wrong, and why?", "subtract|minus|-"),
        ("What is the difference between a list and a tuple in Python?", "immutable|(can ?not|can't|not) (be )?(chang|modif|mutable)"), ("What does git stash do?", "sav|stor|shelv"),
        ("Is it safe to store passwords in plain text?", "\\bno\\b|not|never"), ("What does HTTP status 404 mean?", "not (be )?found|not exist"),
    ]
    let fluff = "^(sure|certainly|of course|absolutely|great|okay|ok[,.!]|hi|hello|i'd be|i can|i'll|let me|let's)\\b|hope (this|that) helps|let me know|feel free|happy to help|in (summary|conclusion)|anything else|would you like|robust|seamless|leverag|powerful"
    var right = 0, words = 0, padded = 0
    for (question, must) in questions {
        for _ in 1...2 {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("siri-eval-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: folder) }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(calc.utf8).write(to: folder.appendingPathComponent("calc.py"))
            let toolbox = Toolbox(workspace: try Workspace(root: folder.path), ui: AutoApprover(), launch: noteOpening)
            let agent = Agent(model: model, tools: toolbox.tools, instructions: instructions, contextSize: model.contextSize) { try await model.tokenCount(for: $0) }
            let reply = Mutex("")
            let work = Task.detached { try await agent.send(question) { text in reply.withLock { $0 += text } } }
            let limit = Task.detached { try await Task.sleep(for: .seconds(40)); work.cancel() }
            _ = await work.result
            limit.cancel()
            let said = reply.withLock { $0 }.trimmingCharacters(in: .whitespacesAndNewlines)
            func has(_ pattern: String) -> Bool { said.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
            let good = has(must), wordy = has(fluff), count = said.split(whereSeparator: \.isWhitespace).count
            if good { right += 1 }
            if wordy { padded += 1 }
            words += count
            if trace || !good || wordy { print("\(good ? "pass" : "FAIL")  direct: \(question) (\(count) words\(wordy ? ", fluff" : "")) <- \(said.replacing("\n", with: " ").prefix(300))") }
        }
    }
    print("direct \(right)/\(questions.count * 2) correct, \(padded) with fluff, \(words / (questions.count * 2)) words on average")
}
// A chat several times longer than the model's memory must keep working.
if only.map({ "long chat".contains($0) }) ?? true {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("siri-eval-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for n in 1...6 {
        let filler = (1...150).map { "def helper_\(n)_\($0)(x):\n    return x + \($0)\n" }.joined()
        try Data("CODE_\(n) = \(n * 111)\n\(filler)".utf8).write(to: folder.appendingPathComponent("part\(n).py"))
    }
    let toolbox = Toolbox(workspace: try Workspace(root: folder.path), ui: AutoApprover())
    let agent = Agent(model: model, tools: toolbox.tools, instructions: instructions, contextSize: model.contextSize) { try await model.tokenCount(for: $0) }
    let summaries = Mutex(0)
    var right = 0, most = 0, sum = 0, errors: [String] = []
    func ask(_ prompt: String, expecting word: String) async {
        let reply = Mutex("")
        await toolbox.beginRequest(prompt, mayRemove: asksToRemove(prompt))
        do { try await agent.send(prompt, start: await toolbox.firstPart(), resume: { await toolbox.resume(interrupted: $0) }, onCompact: { summaries.withLock { $0 += 1 } }) { text in reply.withLock { $0 += text } } } catch { errors.append("\(error)".prefix(120).description) }
        let used = (try? await agent.usage().used) ?? 0
        most = max(most, used); sum += used
        if trace { print("      [\(used) tokens] \(prompt)\n" + lastTurn(of: await agent.transcript)) }
        if word.isEmpty || reply.withLock({ $0.contains(word) }) { right += 1 } else { print("      long chat: \(prompt) <- " + reply.withLock { String($0.prefix(120)) }) }
    }
    await ask("My cat is called Biscuit. Please remember that.", expecting: "")
    for n in 1...6 { await ask("Read part\(n).py. What number is CODE_\(n)?", expecting: "\(n * 111)") }
    await ask("What is my cat called?", expecting: "Biscuit")
    print("long chat \(right)/8, \(summaries.withLock { $0 }) summaries, fullest \(most) of \(model.contextSize) tokens, \(sum) tokens handled in total, errors: \(errors)")
}
// Facts from the built-in plugins, asked with and without them.
if only.map({ "plugins".contains($0) }) ?? true {
    let questions = [("How many usable addresses does a /26 subnet have?", "62"), ("Which port does macOS screen sharing use?", "5900"), ("ping 1.1.1.1 works but websites do not open by name. What is broken on my network?", "DNS"),
                     ("Is an AWS security group stateful or stateless?", "stateful"), ("What is the Azure version of S3?", "Blob"), ("Which terraform command shows changes before making them?", "plan"),
                     ("Which command copies my SSH key to a server?", "ssh-copy-id"), ("How do I detach from tmux?", "Ctrl-B"), ("In system design, does replication or sharding help with too many writes?", "harding"), ("Which command lists listening ports on my Mac network?", "lsof")]
    var scores = [0, 0]
    for (question, word) in questions {
        for (index, prompt) in [question, PluginStore(folder: FileManager.default.temporaryDirectory.appendingPathComponent("none")).best(for: question)!.added(to: question)].enumerated() {
            let agent = Agent(model: model, tools: [], instructions: instructions, contextSize: model.contextSize) { try await model.tokenCount(for: $0) }
            let reply = Mutex("")
            try? await agent.send(prompt) { text in reply.withLock { $0 += text } }
            let said = reply.withLock { $0 }
            let good = said.replacing("+", with: "-").localizedCaseInsensitiveContains(word) && !(word == "stateful" && said.contains("is stateless"))
            if good { scores[index] += 1 }
            if index == 1, !good { print("      plugins: \(question) <- \(said.prefix(160))") }
        }
    }
    print("plugins: \(scores[1])/\(questions.count) with, \(scores[0])/\(questions.count) without")
}
print("languages \(languages.passed)/\(languages.total)")
print("coding \(passed.coding)/\(total.coding), no-change \(passed.other)/\(total.other), \(Int(Date.now.timeIntervalSince(started)))s")
// Sleep stalls the model and runs out the time limits, so scores mean nothing.
let slept = (ContinuousClock.now - always) - (SuspendingClock.now - awake)
if slept > .seconds(2) { print("INVALID: the Mac slept for \(slept.components.seconds)s during this run. Keep the lid open and use caffeinate -i.") }
