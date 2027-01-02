import Foundation
import Testing
@testable import SiriCore

@Test(arguments: [
    ("alright cna we develop a serverless job tracker dashboard", "job-tracker-dashboard"),
    ("build me a tip calculator", "tip-calculator"),
    ("I want a website for my small bakery", "bakery"),
    ("can you make a simple memory card game?", "memory-card-game"),
    ("make an app", "my-app"),
    ("go ahead and write it for me it is just a severless job tracker that opens the website", "job-tracker"),
    ("make me something to track my job applications", "track-job-applications"),
])
func ideasAreBuilt(message: String, folder: String) throws {
    #expect(try #require(buildIdea(in: message)).folder == folder)
}

@Test(arguments: [
    "How do I build a dashboard?", "Fix the calculator", "Make the dashboard faster", "Add a page to my website", "Write a python script for a timer",
    "Create a counter in main.swift", "make a plan for the app", "Explain this app", "Write unit tests for the calculator", "/plan make a game", "What is a website?",
    "Rename the game to chess", "make index.html a landing page",
])
func otherMessagesAreNoIdea(message: String) { #expect(buildIdea(in: message) == nil) }

@Test func aPageInsideAWebProjectIsOrdinaryWork() {
    #expect(buildIdea(in: "create a settings page", inWebProject: true) == nil)
    #expect(buildIdea(in: "create a settings page") != nil)
    #expect(buildIdea(in: "create a tip calculator", inWebProject: true) != nil)
}

@Test(arguments: ["i would say just soemthing quick and easy to access", "make it apple coded", "make it look like a website for kids", "can you add a search box?", "the delete button does not work", "more color"])
func followUpsChangeTheBuild(message: String) { #expect(changesBuild(message)) }

@Test(arguments: ["thanks", "should I use postgres or mysql?", "what does localStorage do", "run the tests", "change the README", "fix main.swift", "/undo", "commit this"])
func otherFollowUpsDoNot(message: String) { #expect(!changesBuild(message)) }

@Test func onlyACompletePageCounts() {
    #expect(pageBody(in: "Here:\n```html\n<h1>Hi</h1>\n<script>draw()</script>\n```") == "<h1>Hi</h1>\n<script>draw()</script>")
    #expect(pageBody(in: "<!DOCTYPE html><html><head><title>x</title></head><body class=\"a\"><p>Hi</p></body></html>") == "<p>Hi</p>")
    #expect(pageBody(in: "<h1>Hi</h1><script>let a = ") == nil)
    #expect(pageBody(in: "I can not do that.") == nil)
}

@Test func thePageGetsItsFrameAndStyleOnce() throws {
    let body = "<header><h1>My <b>jobs</b></h1></header>\n<script>draw()</script>", page = wholePage(body)
    #expect(page.contains("<title>My jobs</title>") && page.contains("siri-base") && page.contains("viewport"))
    #expect(pageBody(in: page) == body)
    #expect(withoutStyles("<style>body{}</style>\n<p>Hi</p>") == "<p>Hi</p>")
    #expect(asksForLook("make it pink") && !asksForLook("a tip calculator"))
}

@Test func theBestDraftIsKeptAndProblemsGoBack() async throws {
    var asked: [[String]] = [], drafts = ["a", "b", "c"]
    let found = ["a": ["x"], "b": ["x", "y"], "c": ["z"]]
    let result = try await bestPage(draft: { _, problems in asked.append(problems); return drafts.removeFirst() }, check: { found[$0] })
    #expect(result.page == "a" && result.problems == ["x"])
    #expect(asked == [[], ["x"], ["x"]])
}

@Test func aWorkingDraftEndsTheWork() async throws {
    var count = 0
    let result = try await bestPage(draft: { _, _ in count += 1; return "page" }, check: { _ in [] })
    #expect(count == 1 && result.problems == [])
}

@Test func anUncheckedPageIsNotCalledWorking() async throws {
    #expect(try await bestPage(draft: { _, _ in "page" }, check: { _ in nil }).problems == nil)
}

@Test func aFailedDraftIsTriedAgain() async throws {
    var count = 0
    let result = try await bestPage(draft: { _, _ in count += 1; if count == 1 { throw ToolError("cut off") }; return "page" }, check: { _ in [] })
    #expect(count == 2 && result.problems == [])
    await #expect(throws: ToolError.self) { try await bestPage(draft: { _, _ in throw ToolError("cut off") }, check: { _ in [] }) }
}

@Test func aBuiltPageNeedsApproval() async throws {
    let box = try Sandbox(), no = FakeUI(answer: false), tools = try box.toolbox(no)
    await tools.beginRequest()
    #expect(await tools.putPage("jobs/index.html", content: "<html></html>", before: nil) == Toolbox.refusal)
    #expect(no.asked.withLock { $0 } == ["create jobs/index.html"])
    #expect(box.get("jobs/index.html") == nil)
}

@Test func aBuiltPageIsSavedAndUndone() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    await tools.beginRequest()
    #expect(await tools.putPage("jobs/index.html", content: "one", before: nil) == "Created.")
    #expect(await tools.page("jobs/index.html") == "one")
    #expect(await tools.putPage("jobs/index.html", content: "two", before: "one") == "Edited.")
    #expect(await tools.changed == ["jobs/index.html"])
    _ = await tools.undo()
    #expect(box.get("jobs/index.html") == "one")
}

@Test func aBuiltPageNeverReplacesOtherWork() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("jobs/index.html", "mine")
    await tools.beginRequest()
    #expect(await tools.putPage("jobs/index.html", content: "new", before: nil).hasPrefix("Error"))
    #expect(await tools.putPage("jobs/index.html", content: "new", before: "older").hasPrefix("Error"))
    #expect(await tools.putPage("../project-outside/index.html", content: "new", before: nil).hasPrefix("Error"))
    #expect(box.get("jobs/index.html") == "mine")
    #expect(await tools.freeFolder("jobs") == "jobs-2")
    #expect(await tools.freeFolder("games") == "games")
}

@Test func nothingIsBuiltInPlanMode() async throws {
    let box = try Sandbox(), modes = ModeSwitch(root: box.root.path)
    _ = modes.set(.plan)
    let tools = Toolbox(workspace: try Workspace(root: box.root.path), ui: FakeUI(), modes: modes)
    await tools.beginRequest()
    #expect(await tools.putPage("a/index.html", content: "x", before: nil) == Toolbox.planOnly)
    #expect(box.get("a/index.html") == nil)
}

@Test(arguments: ["let's go ahead and run it now", "run it", "open it", "can you open the app?", "show me", "launch the website", "start it please", "let me see it"])
func aBuiltPageIsOpenedInPlainWords(message: String) { #expect(opensBuild(message)) }

@Test(arguments: ["run the tests", "open main.swift", "show the total per category", "make it open faster", "run it every day at 9 and send me a mail", "start over with a new color"])
func otherMessagesDoNotOpenIt(message: String) { #expect(!opensBuild(message)) }

@Test func claimsOfAChangeAreRecognized() {
    for text in ["The requested file has been rewritten.", "I've updated README.md.", "The function was added.", "I updated README.md.", "I created the dashboard."] { #expect(claimsChange(text), "\(text)") }
    for text in ["double() returns twice its input.", "You can add a title.", "Should it be changed?"] { #expect(!claimsChange(text), "\(text)") }
}

@Test func websitesAreReadAndAppsAreUsed() {
    for idea in ["I want a website for my small bakery", "make a landing page for my band", "build my portfolio"] { #expect(isSite(idea), "\(idea)") }
    for idea in ["a serverless job tracker dashboard", "a web page with a tip calculator", "a simple game", "an app"] { #expect(!isSite(idea), "\(idea)") }
}

private func tracker(_ fields: [FieldPlan], title: String = "Jobs") -> TrackerPlan { TrackerPlan(title: title, subtitle: "", item: "Job", fields: fields, accent: .blue, background: .automatic) }

@Test func aPlanIsMadeUsable() throws {
    let plan = try #require(tracker([.init(name: "Status", kind: .choice, choices: ["A", "a", "B"]), .init(name: "Company", kind: .text, choices: ["x"]), .init(name: "company", kind: .date, choices: []), .init(name: "Kind", kind: .choice, choices: ["One"])]).checked)
    #expect(plan.fields.map(\.name) == ["Company", "Status", "Kind"])
    #expect(plan.fields.map(\.choices) == [[], ["A", "B"], []] && plan.fields[2].kind == .text && plan.item == "job")
    #expect(tracker([]).checked == nil)
}

@Test func onlyArithmeticBecomesCode() {
    let names: Set = ["bill", "tip"]
    for formula in ["bill * tip / 100", "Math.round(bill * 1.5)", "(bill + tip) / 2"] { #expect(isArithmetic(formula, names: names), "\(formula)") }
    for formula in ["alert(1)", "bill.constructor", "fetch", "bill; tip", "Math.constructor(bill)", "bill // tip", "window", "(bill", "", "bill = 1", "`bill`", "2"] { #expect(!isArithmetic(formula, names: names), "\(formula)") }
}

@Test func thePlanIsKeptInThePageAndCanNotBreakOut() throws {
    let plan = AppPlan.tracker(tracker([.init(name: "</script><b>", kind: .text, choices: [])], title: "A <i>&"))
    let text = page(for: plan, id: "x1", currency: "USD"), found = try #require(savedPlan(in: text))
    #expect(found.plan == plan && found.id == "x1")
    #expect(!text.contains("</script><b>") && text.contains("<title>A &lt;i>&amp;</title>"))
}

@Test func ideasGetTheRightKindOfPage() {
    #expect(appKind(of: "a serverless job tracker dashboard") == .tracker && appKind(of: "a tip calculator") == .calculator)
    #expect(appKind(of: "a memory card game") == .other && appKind(of: "a website for my bakery") == .site)
}

@Test func aMisspelledDashboardIdeaIsBuilt() throws {
    let text = "let\u{27}s try making a dashbaord that tells me my tasks anc year goals, it\u{27}s a template and it is a severless"
    #expect(try #require(buildIdea(in: text)).text == text)
    #expect(appKind(of: text) == .tracker)
    #expect(buildIdea(in: "how do I make a dashbaord?") == nil)
    #expect(buildIdea(in: "fix the dashbaord") == nil)
}

@Test func commonTyposInPageIdeasAreRecognized() {
    for text in ["biuld a dashbord", "create a webiste for a bakery", "make a calclator", "make a habit traker", "lets try making a dashbaord"] {
        #expect(buildIdea(in: text)?.text == text, "\(text)")
    }
    for text in ["how do I build a dashbord?", "fix the dashbord", "edit dashboard.swift", "make a sandwich"] {
        #expect(buildIdea(in: text) == nil, "\(text)")
    }
}

@Test func aTasksAndGoalsPlanCanTrackBoth() throws {
    let original = tracker([.init(name: "Goal name", kind: .text, choices: []), .init(name: "Status", kind: .choice, choices: ["Planned", "Done"])], title: "Year Goals")
    let idea = "let's try making a dashbaord that tells me my tasks anc year goals"
    let plan = tasksAndGoals(original, idea: idea)
    #expect(plan.item == "item")
    #expect(plan.fields.first?.name == "Name")
    #expect(plan.fields.contains { $0.kind == .choice && $0.choices == ["Task", "Goal"] })
    #expect(tasksAndGoals(original, idea: "a goals tracker") == original)
    let page = page(for: .tracker(plan), id: "goals", currency: "USD")
    #expect(try #require(savedPlan(in: page)).plan == .tracker(plan))
}

@Test(arguments: [
    "put together a budget tracker for me",
    "i need something to keep track of my bills",
    "can you build a habit tracker and add a calendar?",
    "i want a simple site for my bakery with a menu and a contact form",
    "please make me a to do list to keep track of my tasks",
    "make me a webiste for my small bakery",
])
func conversationalPageRequestsAreRecognized(text: String) {
    #expect(buildIdea(in: text)?.text == text)
}

@Test(arguments: [
    "how do i put together a budget tracker?",
    "add a calendar to my habit tracker",
    "i want to add a calendar to my website",
    "remove the calendar from the dashboard",
    "build a python script to track bills",
    "make my existing website faster",
    "please make a plan for the dashboard",
])
func otherConversationalRequestsAreNotNewPages(text: String) {
    #expect(buildIdea(in: text) == nil)
}

@Test(arguments: ["open that for me in the browser", "can you open it in my browser please", "show it to me", "open it again"])
func conversationalOpenRequestsAreRecognized(text: String) { #expect(opensBuild(text)) }

@Test func missingCalendarIsReported() {
    #expect(missingTrackerFeatures("build a habit tracker and add a calendar").contains { $0.contains("calendar") && $0.contains("not") })
    #expect(missingTrackerFeatures("build a habit tracker").isEmpty)
    #expect(trackerTitle("Habit Tracker + Calendar", idea: "habit tracker and calendar") == "Habit Tracker + List")
    #expect(trackerTitle("Calendar Notes", idea: "notes tracker") == "Calendar Notes")
}
