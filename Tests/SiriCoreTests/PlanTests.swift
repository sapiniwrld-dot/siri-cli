import Foundation
import Testing
@testable import SiriCore

@Test func plansSurviveSavingAndEditing() throws {
    var plan = Plan(goal: "Add tax\nand shipping", steps: ["Add tax() to cart.py", "Use it in total()"])
    plan.steps[0].done = true
    #expect(Plan(markdown: plan.markdown) == plan)
    #expect(plan.markdown.contains("- [x] Add tax() to cart.py\n- [ ] Use it in total()"))
    // The user may add plain bullets or numbers, notes and blank lines.
    let edited = try #require(Plan(markdown: "# Goal\n\n- [X] one\nsome note\n* [ ] two\n- three\n4. four\n- [ ]  \n"))
    #expect(edited.goal == "Goal")
    #expect(edited.steps.map(\.text) == ["one", "two", "three", "four"] && edited.steps.map(\.done) == [true, false, false, false])
    #expect(Plan(markdown: "# Goal\nno steps") == nil)
}

@Test func stepRequestsNameOnlyTheCurrentStepAsWork() {
    var plan = Plan(goal: "big goal", steps: ["first", "second", "third"])
    plan.steps[0].done = true
    #expect(plan.next == 1)
    let text = plan.request(for: 1)
    #expect(text.contains("Do only this step now: second") && text.contains("big goal") && text.contains("first") && !text.contains("third"))
    plan.steps[1].done = true; plan.steps[2].done = true
    #expect(plan.next == nil)
}

@Test func plansAreKeptPerProjectAndPrivate() throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("siri-plans-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: base) }
    let one = PlanStore(root: "/a/app", folder: base), two = PlanStore(root: "/b/app", folder: base)
    #expect(one.load() == nil)
    try one.save(Plan(goal: "g", steps: ["s"]))
    #expect(one.load()?.goal == "g" && two.load() == nil)
    #expect(try FileManager.default.attributesOfItem(atPath: one.url.path)[.posixPermissions] as? Int == 0o600)
}

@Test func planningSeesNamedFilesButNoSecrets() async throws {
    let box = try Sandbox(), tools = try box.toolbox()
    try box.put("cart.py", "ITEMS = []\n")
    try box.put("big.py", String(repeating: "filler = 1\n", count: 3_000))
    try box.put(".env", "TOKEN=1")
    let facts = await tools.projectFacts(for: "change ITEMS in cart.py")
    #expect(facts.contains("ITEMS = []") && facts.contains("big.py"))
    #expect(!facts.contains("TOKEN") && facts.count < 9_000)
}
