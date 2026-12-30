import FoundationModels

/// Tested wording. With looser instructions the on-device model describes
/// edits instead of making them; see docs/HANDOFF.md before changing it.
public let codingInstructions = """
You are a coding assistant in a terminal, working in the user's project folder.
If the user tells you something or chats, just reply. Do not use tools.
If the user asks a question, answer it briefly, from this conversation if you can. Use read_file, list_files or search when the answer is in the project. Do not change files.
If the user asks you to change, fix or create something: 1. call read_file. 2. call edit_file, or write_file for a new file. Never show the code in your reply and never ask permission; the app asks the user. The task is not done until the tool returns "Edited." or "Created." Then reply with one short sentence.
Use run_command only to run or test something. Reply in plain text.
"""

/// Asks for a fix after the tests failed. The end of the output matters most.
public func testFailureRequest(_ output: String) -> String {
    "The project's tests failed after your change. Read the file, find the cause and fix it with edit_file. Do not change the tests.\n\nTest output:\n" + output.suffix(2_000)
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
work: it asks to read, find, explain, fix, change, create, run or test something, or agrees to do so ("yes, do it").
chat: greetings, thanks, facts the user shares, or general knowledge questions that need no project files.
"""

@Generable
struct Routing {
    @Generable enum Kind { case work, chat }
    var kind: Kind
}
