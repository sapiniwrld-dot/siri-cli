import Foundation
import CryptoKit
import Testing
@testable import SiriCore

// Truthful replies

private func told(_ pieces: [String], changed: Bool, ran: Bool = true) -> (text: String, withheld: Bool) {
    var filter = ClaimFilter(), text = ""
    for piece in pieces { text += filter.take(piece) }
    let end = filter.finish(changed: changed, ran: ran)
    return (text + end.text, end.correction != nil)
}

@Test func aFalseClaimIsNeverShown() {
    let result = told(["I read README.md. The requested ", "file has been rew", "ritten. Should I go on?"], changed: false)
    #expect(result.text == "I read README.md. Should I go on?" && result.withheld)
    #expect(told(["The requested file has been rewritten."], changed: false) == ("", true))
}

@Test func aTrueClaimIsShownInFull() {
    let result = told(["Done. I updated a.py", " and b.py.\nRun the tests next."], changed: true)
    #expect(result == ("Done. I updated a.py and b.py.\nRun the tests next.", false))
}

@Test func aFalseClaimOfRunningIsNeverShown() {
    let text = "Serverless means no server. I tried running, and it opened."
    #expect(told([text], changed: false, ran: false) == ("Serverless means no server. ", true))
    #expect(told([text], changed: false, ran: true) == (text, false))
    #expect(told(["You can run the tests now."], changed: false, ran: false) == ("You can run the tests now.", false))
}

@Test func theRecordKnowsWhatRan() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    await tools.beginRequest()
    #expect(await !tools.ran)
    _ = await tools.runCommand("true")
    #expect(await tools.ran)
}

@Test func nothingIsShownBeforeItCanBeJudged() {
    var filter = ClaimFilter()
    #expect(filter.take("The file has been").isEmpty)
    #expect(filter.take(" rewritten. ").isEmpty)
}

// Time limits

@Test func slowWorkEndsInTime() async {
    let start = ContinuousClock.now
    await #expect(throws: ToolError.self) { try await limited(.milliseconds(100)) { while true { try? await Task.sleep(for: .milliseconds(20)); if ContinuousClock.now > start + .seconds(25) { return 1 } } } }
    #expect(ContinuousClock.now < start + .seconds(15))
}

@Test func quickWorkIsReturnedAndErrorsPass() async throws {
    #expect(try await limited(.seconds(5)) { 7 } == 7)
    await #expect(throws: ToolError.self) { try await limited(.seconds(5)) { throw ToolError("x") } }
}

@Test func cancellingEndsLimitedWorkAtOnce() async {
    let start = ContinuousClock.now
    let task = Task { try await limited(.seconds(30)) { while ContinuousClock.now < start + .seconds(25) { try? await Task.sleep(for: .milliseconds(20)) }; return 1 } }
    try? await Task.sleep(for: .milliseconds(50))
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(ContinuousClock.now < start + .seconds(15))
}

// Follow-ups

private let jobs = TrackerPlan(title: "Job Tracker", subtitle: "", item: "job", fields: [
    .init(name: "Company", kind: .text, choices: []), .init(name: "Role", kind: .text, choices: []),
    .init(name: "Status", kind: .choice, choices: ["Applied", "Offer"]), .init(name: "Notes", kind: .note, choices: []),
], accent: .blue, background: .automatic)

@Test(arguments: [("rename Company to Employer", "Employer"), ("please rename the company field to Workplace.", "Workplace"), ("call Company Firm", "Firm"), ("change the name of Company to Employer, and make it pink", "Employer")])
func aFieldIsRenamedByTheApp(wish: String, name: String) {
    let change = TrackerChange(wish: wish, plan: jobs)
    #expect(change.plan.fields.map(\.name) == [name, "Role", "Status", "Notes"])
    #expect(change.renames == [["Company", name]])
}

@Test func aRenameToATakenNameIsNotMade() {
    #expect(TrackerChange(wish: "rename Company to Role", plan: jobs).renames.isEmpty)
}

@Test func aFieldIsRemovedOnlyWhenAsked() {
    let change = TrackerChange(wish: "remove the Notes field", plan: jobs)
    #expect(change.plan.fields.map(\.name) == ["Company", "Role", "Status"] && change.rest.isEmpty)
    #expect(change.notes.contains { $0.contains("Notes") && $0.contains("kept") })
    #expect(TrackerChange(wish: "remove the Company, Role, Status and Notes fields", plan: jobs).plan.fields.count >= 1)
}

@Test func whatTheModelForgotComesBack() {
    var new = jobs
    new.fields.remove(at: 3)
    new.fields.append(.init(name: "Salary", kind: .money, choices: []))
    let result = reconcile(new: new, old: jobs)
    #expect(result.plan.fields.map(\.name) == ["Company", "Role", "Status", "Notes", "Salary"] && result.renames.isEmpty)
}

@Test func aSwapInPlaceIsARename() {
    var new = jobs
    new.fields[1].name = "Position"
    let result = reconcile(new: new, old: jobs)
    #expect(result.plan.fields.map(\.name) == ["Company", "Position", "Status", "Notes"] && result.renames == [["Role", "Position"]])
}

@Test func whatExistsIsExplained() {
    let change = TrackerChange(wish: "make it apple coded, and add a search box", plan: jobs)
    #expect(change.rest.isEmpty && change.plan == jobs)
    #expect(change.notes.contains { $0.contains("search") } && change.notes.contains { $0.contains("Apple") })
    #expect(TrackerChange(wish: "add search", plan: jobs).rest.isEmpty)
    for wish in ["add a salary field", "make it pink", "add a search for nearby companies on a map"] { #expect(TrackerChange(wish: wish, plan: jobs).rest == wish, "\(wish)") }
    #expect(TrackerChange(wish: "add a search box and make it pink", plan: jobs).rest == "make it pink")
}

@Test func aCalculatorHasItsReset() {
    #expect(calculatorNotes(for: "add a button that clears everything") != nil)
    #expect(calculatorNotes(for: "add a tax rate") == nil)
}

@Test func renamesAreKeptInThePage() throws {
    let text = page(for: .tracker(jobs), id: "a", currency: "USD", renames: [["Firm", "Company"]])
    #expect(try #require(savedPlan(in: text)).renames == [["Firm", "Company"]])
}

// Finding an app again

private func shelf(_ box: Sandbox) throws -> AppShelf {
    AppShelf(vault: try Vault(folder: box.base.appendingPathComponent("home"), keys: .init(create: { Data("k".utf8) }, unwrap: { _ in SymmetricKey(data: Data(repeating: 1, count: 32)) })), url: box.base.appendingPathComponent("home/apps.json"))
}

@Test func anAppIsFoundAfterARestart() throws {
    let box = try Sandbox(), root = box.root.resolvingSymlinksInPath().path
    try box.put("job-tracker/index.html", page(for: .tracker(jobs), id: "a", currency: "USD"))
    var first = try shelf(box)
    try first.remember(BuiltApp(root: root, path: "job-tracker/index.html", title: "Job Tracker", idea: "a job tracker"))
    let second = try shelf(box)
    #expect(second.latest(in: root)?.title == "Job Tracker" && second.latest(in: "/elsewhere") == nil)
    for message in ["open my job tracker", "Open the job tracker please", "can you launch my job tracker app?", "show me my jobs tracker"] { #expect(second.asked(for: message, in: root)?.path == "job-tracker/index.html", "\(message)") }
    for message in ["open my notes", "open main.swift", "what is my job tracker", "open my calendar"] { #expect(second.asked(for: message, in: root) == nil, "\(message)") }
    #expect(second.apps[0].file != nil)
    #expect(try !String(decoding: Data(contentsOf: box.base.appendingPathComponent("home/apps.json")), as: UTF8.self).contains("job"))
}

@Test func onlyAPageBuiltHereIsOpened() throws {
    let box = try Sandbox(), root = box.root.resolvingSymlinksInPath().path
    try box.put("a/index.html", "<script>other</script>")
    #expect(BuiltApp(root: root, path: "a/index.html", title: "A", idea: "").file == nil)
    #expect(BuiltApp(root: root, path: "gone/index.html", title: "A", idea: "").file == nil)
    try Data(wholePage("<p>x</p>").utf8).write(to: box.base.appendingPathComponent("project-outside/index.html"))
    try FileManager.default.createSymbolicLink(at: box.root.appendingPathComponent("link"), withDestinationURL: box.base.appendingPathComponent("project-outside"))
    #expect(BuiltApp(root: root, path: "link/index.html", title: "A", idea: "").file == nil)
}

@Test func anOrdinaryRequestDoesNotTouchTheApp() {
    let app = BuiltApp(root: "/p", path: "job-tracker/index.html", title: "Job Tracker", idea: "")
    #expect(app.isMeant(by: "add a salary field to my job tracker") && app.isMeant(by: "make the job tracker pink"))
    #expect(!app.isMeant(by: "add a flag to siri") && !app.isMeant(by: "make the tests faster"))
}

// Found by running the user's conversation in the real app.

@Test func aFolderWithTwoSpellingsIsStillTheSame() throws {
    let box = try Sandbox()
    try box.put("a/index.html", wholePage("<p>x</p>"))
    // The same folder is /var/… and /private/var/….
    let real = try #require(realpath(box.root.path, nil)), plain = box.root.path
    defer { free(real) }
    for root in [String(cString: real), plain] { #expect(BuiltApp(root: root, path: "a/index.html", title: "A", idea: "").file != nil, "\(root)") }
    #expect(BuiltApp(root: plain, path: "../project/a/index.html", title: "A", idea: "").file == nil)
}

@Test func aRenamedFieldIsNotAddedAgain() {
    let done = TrackerChange(wish: "rename Company to Employer and add a salary field", plan: jobs)
    #expect(done.rest == "add a salary field")
    var new = done.plan
    new.fields += [.init(name: "Company", kind: .text, choices: []), .init(name: "Salary", kind: .money, choices: [])]
    #expect(reconcile(new: new, old: done.plan, dropped: ["Company"]).plan.fields.map(\.name) == ["Employer", "Role", "Status", "Notes", "Salary"])
}

@Test func aVagueWishGetsAnAnswer() {
    #expect(TrackerChange(wish: "i would say just soemthing quick and easy to access", plan: jobs).notes.first?.contains("open my job tracker") == true)
}

// Status boxes. This uses the page in WebKit, as `siri --check-page` does.

@Test(arguments: [FieldKind.money, .number, .note]) @MainActor func aStatusBoxCountsAndAddsUp(kind: FieldKind) async throws {
    var plan = jobs
    plan.fields.append(.init(name: "Salary", kind: kind, choices: []))
    let problems = await PageChecker.check(page(for: .tracker(plan), id: "boxes", currency: "USD"), isApp: true)
    #expect(problems == [])
}

@Test func aDamagedAppListIsNeverReplaced() throws {
    let box = try Sandbox(), root = box.root.path
    var apps = try shelf(box)
    try apps.remember(BuiltApp(root: root, path: "a/index.html", title: "A", idea: ""))
    let url = box.base.appendingPathComponent("home/apps.json"), damaged = Data("damaged".utf8)
    try damaged.write(to: url)
    #expect(throws: (any Error).self) { try apps.remember(BuiltApp(root: root, path: "b/index.html", title: "B", idea: "")) }
    #expect(try Data(contentsOf: url) == damaged)
}

@Test func simultaneousAppSavesKeepBoth() async throws {
    let box = try Sandbox(), root = box.root.path
    let first = try shelf(box), second = try shelf(box)
    async let a: Void = Task.detached { var s = first; try s.remember(BuiltApp(root: root, path: "a/index.html", title: "A", idea: "")) }.value
    async let b: Void = Task.detached { var s = second; try s.remember(BuiltApp(root: root, path: "b/index.html", title: "B", idea: "")) }.value
    _ = try await (a, b)
    #expect(Set(try shelf(box).apps.map(\.title)) == ["A", "B"])
}
