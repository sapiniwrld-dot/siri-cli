import Foundation
import FoundationModels
import SiriCore
import Synchronization

let help = """
/plan, /manual, /edit, /auto   switch mode (or press Shift-Tab)
/new       start a new chat
/resume    continue the last saved chat in this folder
/memory    list what is remembered
/remember <text>   remember something everywhere
/forget <number>   remove a memory
/test      run the project's tests
/test <command>   choose the test command, or /test off
/undo      revert the last file change (not command effects)
/context   show how full the chat is
/look color, /look mono   colorful, or black and white
/exit      quit
Ctrl-C     stop the reply, clear the box, or quit
Option-Return adds a line. Up and Down recall messages.
"""

let terminal = Terminal()
var arguments = CommandLine.arguments.dropFirst()
if arguments.first == "--help" || arguments.first == "-h" {
    terminal.line("Usage: siri              start a chat\n       siri \"question\"   answer once and exit\n       siri --recent    start a chat in the last project you used\n       siri --ask        read a question from standard input and print a short answer,\n                         without access to files, commands or memories\n\n\(help)")
    exit(0)
}

let model = SystemLanguageModel.default
if case .unavailable(let reason) = model.availability {
    terminal.error(explain(reason))
    exit(1)
}
if arguments.first == "--ask" {
    // Used by shortcuts, possibly while the Mac is locked: no tools and no memories.
    let input = (try? FileHandle.standardInput.read(upToCount: 8_000)) ?? Data()
    let question = String(decoding: input, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    guard arguments.count == 1, !question.isEmpty else {
        terminal.error("Usage: echo \"question\" | siri --ask")
        exit(2)
    }
    let speaker = LanguageModelSession(model: model, instructions: spokenInstructions)
    do {
        let options = GenerationOptions(maximumResponseTokens: 300)
        terminal.line(try await speaker.respond(to: question, options: options).content.trimmingCharacters(in: .whitespacesAndNewlines))
        exit(0)
    } catch {
        terminal.error(explain(error))
        exit(1)
    }
}
if arguments.first == "--recent", arguments.count == 1 {
    if let recent = SessionStore().recentFolder() { FileManager.default.changeCurrentDirectoryPath(recent) }
    arguments = []
}
let folder = FileManager.default.currentDirectoryPath
guard let workspace = try? Workspace(root: folder) else {
    terminal.error("Cannot open the current folder.")
    exit(1)
}

let interrupts = Interrupts()
let modes = ModeSwitch(root: workspace.root)
let chatView = arguments.isEmpty && terminal.isInteractive

let (messages, inbox) = AsyncStream.makeStream(of: String.self)
var settings = Settings.load()
let subtitle = "On-device · " + (workspace.root as NSString).abbreviatingWithTildeInPath
let screen = Screen(modes: modes, look: settings.look) { event in
    switch event {
    case .message(let text): inbox.yield(text)
    case .interrupt: interrupts.cancel()
    case .close: exit(0)
    }
}
let reader = LineReader()
let ui: any UserInterface = chatView ? ScreenApprover(screen: screen) : Approver(terminal: terminal, reader: reader)
let toolbox = Toolbox(workspace: workspace, ui: ui, modes: modes)
let agent = Agent(model: model, tools: toolbox.tools, instructions: codingInstructions, contextSize: model.contextSize) {
    try await model.tokenCount(for: $0)
}

@Sendable func say(_ text: String, _ style: Style? = nil) {
    if chatView { screen.line(text, style) } else { terminal.line(text, style) }
}

func reply(to prompt: String) async -> Bool {
    let mode = modes.current
    return await interrupts.run {
        do {
            await toolbox.beginRequest()
            try await agent.send(request(prompt, mode: mode), onCompact: { say("shortening the chat to make room", .dim) }) {
                if chatView { screen.stream($0) } else { terminal.write($0) }
            }
            if chatView { screen.endStream() } else { terminal.line() }
            return true
        } catch {
            await toolbox.settle()
            if chatView { screen.endStream() } else { terminal.line() }
            let text = Task.isCancelled ? "Stopped." : explain(error)
            if chatView { screen.line(text, .yellow) } else { terminal.error(text) }
            return false
        }
    }
}

if !arguments.isEmpty {
    exit(await reply(to: arguments.joined(separator: " ")) ? 0 : 1)
}

// A command the user chose is trusted. One that was found is asked about first.
let chosenTests = settings.tests?[workspace.root]
await toolbox.setTestCommand(chosenTests.map { $0.isEmpty ? nil : $0 } ?? detectTestCommand(in: workspace.root), trusted: chosenTests?.isEmpty == false)

let store = SessionStore()
var sessionID = SessionStore.newID()
var memory: MemoryStore?

@MainActor func recallMemories() async { await agent.remember(memory?.forChat ?? []) }

@MainActor func learn(from message: String) async {
    guard chatView, memory != nil else { return }
    screen.setActivity("Learning")
    guard let lesson = await findLesson(in: message, known: memory!.current, model: model) else { return }
    do {
        try memory!.add(lesson.text, everywhere: lesson.everywhere, replacing: lesson.replaces)
        let place = lesson.everywhere ? "" : " (this project)"
        say((lesson.replaces.map { "Updated: \($0.text) → " } ?? "Remembered: ") + lesson.text + place, .dim)
        await recallMemories()
    } catch { say("\(error)", .yellow) }
}

var offersTests = true

/// After a change: run the tests, and let the model fix failures, 3 tries at most.
@MainActor func testChanges() async {
    guard chatView, offersTests, await !toolbox.changed.isEmpty, await toolbox.testCommand != nil else { return }
    for attempt in 1...3 {
        screen.setActivity("Running the tests")
        guard let (passed, output) = await runTests() else {
            offersTests = false
            say("Tests will not be offered again in this chat. Use /test to run them.", .dim)
            return
        }
        if passed { say("✓ Tests passed", .green); return }
        guard attempt < 3 else { break }
        say("✗ Tests failed. Looking for a fix (try \(attempt) of 2)", .yellow)
        screen.setActivity("Fixing the tests")
        guard await reply(to: testFailureRequest(output)), await !toolbox.changed.isEmpty else { break }
    }
    say("The tests still fail. /undo reverts the last change.", .yellow)
}

func runTests() async -> (passed: Bool, output: String)? {
    let result = Mutex<(passed: Bool, output: String)?>(nil)
    _ = await interrupts.run {
        await toolbox.beginRequest()
        let outcome = await toolbox.runTests()
        result.withLock { $0 = outcome }
        return outcome != nil
    }
    return result.withLock { $0 }
}

@MainActor func handleTest(_ prompt: String) async {
    let choice = prompt.dropFirst(5).trimmingCharacters(in: .whitespaces)
    if choice.isEmpty {
        guard let command = await toolbox.testCommand else {
            say("No test command found. Set one with /test followed by the command.")
            return
        }
        if chatView { screen.setActivity("Running \(command)") }
        if let (passed, _) = await runTests() { say(passed ? "✓ Tests passed" : "✗ Tests failed", passed ? .green : .yellow) }
        return
    }
    let command = choice == "off" ? nil : choice
    settings.tests = (settings.tests ?? [:]).merging([workspace.root: command ?? ""]) { $1 }
    await toolbox.setTestCommand(command, trusted: command != nil)
    offersTests = command != nil
    do { try settings.save() } catch { say("This choice could not be saved.", .yellow) }
    say(command.map { "Test command: \($0)" } ?? "Tests are off for this project.", .dim)
}

@MainActor func handleMemory(_ prompt: String) async {
    guard memory != nil else { say("Memory is off.", .yellow); return }
    do {
        if prompt == "/memory" {
            let list = memory!.current.enumerated().map { "\($0 + 1). \($1.text)\($1.folder == nil ? "" : " (this project)")" }
            say(list.isEmpty ? "Nothing remembered yet." : list.joined(separator: "\n"))
        } else if prompt.hasPrefix("/remember ") {
            try memory!.add(String(prompt.dropFirst(10)), everywhere: true)
            say("Remembered.", .dim)
        } else if let number = Int(prompt.dropFirst(8).trimmingCharacters(in: .whitespaces)) {
            let old = try memory!.forget(number)
            say("Forgot: \(old.text). This chat may still mention it; /new starts clean.", .dim)
        } else {
            say("Use /forget with a number from /memory.")
        }
        await recallMemories()
    } catch { say("\(error)", .yellow) }
}

@MainActor func showUsage() async {
    guard chatView, let (used, limit) = try? await agent.usage() else { return }
    screen.setUsage("\(used * 100 / limit)% full")
}

@MainActor func handle(_ prompt: String) async {
    switch prompt {
    case "/exit", "/quit": exit(0)
    case "/help": say(help)
    case "/plan", "/manual", "/edit", "/auto":
        let mode = Mode(rawValue: String(prompt.dropFirst()))!
        if modes.set(mode) {
            say(mode.title + " is on.", .dim)
        } else {
            say("\(mode.title) is off in your home folder. Start siri inside a project to use it.", .yellow)
        }
    case "/new":
        await agent.reset()
        await toolbox.beginChat()
        sessionID = SessionStore.newID()
        say("New chat.", .dim)
    case "/resume":
        if let saved = store.latest(folder: workspace.root, excluding: sessionID) {
            await agent.resume(saved.transcript)
            await toolbox.beginChat()
            sessionID = saved.id
            say("Resumed the last chat.", .dim)
        } else {
            say("No other saved chat for this folder.", .dim)
        }
    case "/context":
        do {
            let (used, limit) = try await agent.usage()
            say("\(used) of \(limit) tokens used (\(used * 100 / limit)%)", .dim)
        } catch { say(explain(error), .yellow) }
    case "/look color", "/look mono", "/look":
        // Plain /look switches to the other one.
        settings.look = prompt == "/look" ? (settings.look == .color ? .mono : .color) : prompt == "/look mono" ? .mono : .color
        if chatView { screen.setLook(settings.look, subtitle: subtitle) }
        do { try settings.save() } catch { say("This choice could not be saved.", .yellow) }
    case _ where prompt == "/memory" || prompt.hasPrefix("/remember ") || prompt.hasPrefix("/forget"): await handleMemory(prompt)
    case _ where prompt == "/test" || prompt.hasPrefix("/test "): await handleTest(prompt)
    case "/undo": say(await toolbox.undo(), .dim)
    case _ where prompt.hasPrefix("/") && !prompt.dropFirst().contains("/"): say("Unknown command. Try /help.")
    default:
        if chatView { screen.setActivity("Thinking") }
        if await reply(to: prompt) {
            await testChanges()
            await learn(from: prompt)
        }
        do { try store.save(await agent.transcript, id: sessionID, folder: workspace.root) } catch { say("This chat could not be saved.", .yellow) }
    }
    await showUsage()
    if chatView { screen.setActivity(nil) }
}

if chatView {
    screen.start(subtitle: subtitle)
    do {
        memory = try MemoryStore(folder: workspace.root)
        await recallMemories()
    } catch { say("\(error)", .yellow) }
    await showUsage()
    for await message in messages {
        screen.line("❯ " + message, .bold)
        await handle(message)
    }
} else {
    while let input = reader.readLine() {
        let prompt = input.trimmingCharacters(in: .whitespaces)
        if !prompt.isEmpty { await handle(prompt) }
    }
}
