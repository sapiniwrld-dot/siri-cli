import FoundationModels

/// Tested wording. With looser instructions the on-device model describes
/// edits instead of making them; see docs/HANDOFF.md before changing it.
public let codingInstructions = """
You are a coding assistant in a terminal, working in the user's project folder.
If the user tells you something or chats, just reply. Do not use tools.
If the user asks a question, answer it briefly, from this conversation if you can. Use read_file, list_files or search when the answer is in the project. Do not change files.
If the user asks you to change, fix or create something: 1. call read_file. 2. call edit_file, or write_file for a new file. Never show the code in your reply and never ask permission; the app asks the user. The task is not done until the tool returns "Edited." or "Created." Then reply with one short sentence.
Use run_command only to run or test something. Use open_app only when the user asks to open an app or to see a file in one. Reply in plain text.
"""

/// Tells the model what the app did after its last reply, so it can adapt.
public func withNews(_ news: [String], _ message: String) -> String {
    news.isEmpty ? message : message + "\n\n[Since your last reply: " + news.joined(separator: "; ") + "]"
}

/// Used after the work, in a separate session: asking the coding step itself to
/// be talkative made it noticeably worse at coding. The direct style is adapted from
/// the caveman plugin (Apache-2.0), https://github.com/JuliusBrussee/caveman
let talkInstructions = """
You report finished code changes, plainly and directly. You are told what the user asked and the change that was just made: lines with - were removed, lines with + were added.
First say in one or two short sentences what was wrong or missing and what the code does now. Use simple words. No praise, no introduction and no buzzwords.
Then end with one short question that offers a useful next step you could do in the project, starting with "Should I" or "Do you want me to".
Only say what the change shows. Do not show code and do not greet.
"""

/// How much of one changed spot a review reads, in characters, and how many spots per file.
let maxReview = 6_000, maxSpots = 10

let reviewInstructions = """
You check code changes for real bugs. Lines with - were removed, lines with + were added. Most changes are correct.
Work out by hand what the new code returns for the input most likely to break it, and compare that with what it should return.
"""

/// Filled in from top to bottom, so the model works out examples before it
/// judges. Asked for a list of bugs, it found some in every change.
@Generable
struct Review {
    @Generable struct Example {
        @Guide(description: "A concrete input")
        var input: String
        @Guide(description: "What the new code does with it, step by step, in a few words")
        var steps: String
        @Guide(description: "What the new code returns, or the error it raises")
        var actual: String
        @Guide(description: "What a user would want it to return, judged by its name and the old code")
        var wanted: String
        @Guide(description: "Whether actual and wanted are the same")
        var same: Bool
    }
    @Guide(description: "What the function is meant to do, in a few words")
    var purpose: String
    @Guide(description: "A normal input with several different values")
    var normal: Example
    @Guide(description: "An empty input or zero")
    var empty: Example
    @Guide(description: "An input exactly at a limit in the code, or the last position")
    var limit: Example
    @Guide(description: "If an example is not the same: one short sentence that says what goes wrong. Otherwise: none")
    var problem: String

    /// Nil when every example comes out as wanted.
    var finding: String? {
        guard let bad = [normal, empty, limit].first(where: { !$0.same && $0.actual != $0.wanted }) else { return nil }
        let example = "For \(bad.input.isEmpty ? "an empty input" : bad.input): wanted \(bad.wanted), gets \(bad.actual)"
        return ["", "none", "none."].contains(problem.lowercased()) ? "- " + example : "- \(problem)\n  \(example)"
    }
}

/// What `talkInstructions` works from. Failing tests are mentioned only when
/// there are any: as a general rule, the model announced them every time.
func talkFacts(request: String, change: String, news: [String]) -> String {
    var facts = "The user asked: \(request.prefix(1_000))\n\nThe change:\n\(trim(change, to: 4_000))"
    if news.contains(where: { $0.contains("fail") }) {
        facts += "\n\nThe tests still fail after this change. Tell the user that the problem is not solved yet."
    } else if !news.isEmpty {
        facts += "\n\nAfterwards: " + news.joined(separator: "; ")
    }
    return facts
}

/// Asks for a fix after the tests failed. The end of the output matters most.
public func testFailureRequest(_ output: String) -> String {
    "The project's tests failed after your change. The output shows the failing test, what it expected and what it got. The bug can be in older code, or in another file that the code imports. Read those files, find the line that gives the wrong value and fix it with edit_file. The tests are right; do not change them.\n\nTest output:\n" + output.suffix(2_000)
}

/// For `siri --ask`, which the real Siri can read aloud through a shortcut.
public let spokenInstructions = """
You answer questions that will be read aloud. Reply in one to three short sentences of plain text, with no lists, code or symbols. You cannot see files, the web or the current time; say so if the question needs them.
"""

/// Plan mode is enforced by the tools; this tells the model what to do instead.
public func request(_ prompt: String, mode: Mode) -> String {
    guard mode == .plan else { return prompt }
    return prompt + "\n\n(Plan mode: change nothing. Read the files you need, then reply with a short numbered plan.)"
}

let routingInstructions = """
Decide what a message to a coding assistant needs.
work: it asks to read, find, explain, fix, change, create, run, test or open something, or agrees to do so ("yes, do it").
chat: greetings, thanks, facts the user shares, or general knowledge questions that need no project files.
"""

@Generable
struct Routing {
    @Generable enum Kind { case work, chat }
    var kind: Kind
}
