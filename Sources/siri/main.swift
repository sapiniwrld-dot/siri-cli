import AppKit
import FoundationModels
import SiriCore
import Synchronization

let help = """
/plan, /manual, /edit, /auto   switch mode (or press Shift-Tab)
/new       start a new chat
/resume    continue the last saved chat in this folder
/show      open the last picture full size
/voice     read replies aloud, or stop
/commit    save this chat's last changes to git
/push      send commits to the remote, after asking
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
if arguments.first == "--render", arguments.count == 4 {
    let paths = arguments.dropFirst().map { URL(fileURLWithPath: $0) }
    exit(await PageRenderer.render(paths[0], in: paths[1], to: paths[2]) ? 0 : 1)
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
    case .interrupt: voice.stop(); interrupts.cancel()
    case .close: voice.stop(); exit(0)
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

let voice = Voice()
let lastReply = Mutex("")

func reply(to prompt: String) async -> Bool {
    let mode = modes.current
    lastReply.withLock { $0 = "" }
    return await interrupts.run {
        do {
            await toolbox.beginRequest()
            try await agent.send(request(prompt, mode: mode), canRetry: { await !toolbox.acted }, onCompact: { say("Summarizing older messages", .dim) }) {
                let piece = $0
                lastReply.withLock { $0 += piece }
                if chatView { screen.stream(piece) } else { terminal.write(piece) }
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
var offersPush = true
let git = Git(root: workspace.root)
/// Files changed since the last commit made here, for /commit.
var unsaved: Set<String> = [], unsavedMixed: Set<String> = [], unsavedRequest = ""
let pictureFile = FileManager.default.temporaryDirectory.appendingPathComponent("siri-picture-\(getpid())/page.png")

/// Everything that follows a reply: pictures, tests, git and speech.
@MainActor func finish(_ prompt: String) async {
    guard chatView else { return }
    let spoken = lastReply.withLock { $0 }
    var files = await toolbox.changed, mixed = await toolbox.mixed
    if !files.isEmpty {
        await showPicture(of: files)
        let passed = await testChanges()
        files.formUnion(await toolbox.changed)
        mixed.formUnion(await toolbox.mixed)
        unsaved.formUnion(files)
        unsavedMixed.formUnion(mixed)
        unsavedRequest = prompt
        if modes.current == .auto, passed, git.isRepository {
            if unsavedMixed.isEmpty {
                await commit()
                if offersPush { await push(asked: false) }
            } else {
                say("Not committed: \(unsavedMixed.sorted().joined(separator: ", ")) already had changes of yours. /commit saves everything in it.", .yellow)
            }
        }
    }
    if settings.voice == true { voice.speak(spoken) }
}

@MainActor func showPicture(of files: Set<String>) async {
    guard let page = pageToShow(changed: files, root: workspace.root), let program = Bundle.main.executableURL else { return }
    screen.setActivity("Taking a picture of \(page)")
    let process = Process()
    process.executableURL = program
    process.arguments = ["--render", workspace.root + "/" + page, workspace.root, pictureFile.path]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try? FileManager.default.removeItem(at: pictureFile)
    guard (try? process.run()) != nil else { return }
    for _ in 0..<240 where process.isRunning { try? await Task.sleep(for: .milliseconds(50)) }
    if process.isRunning { process.terminate() }
    guard FileManager.default.fileExists(atPath: pictureFile.path) else { say("No picture could be taken of \(page).", .dim); return }
    screen.picture(pictureFile, title: page)
    say("/show opens it full size", .dim)
}

@MainActor func commit() async {
    guard git.isRepository else { say("This folder is not a git repository. Run git init first.", .yellow); return }
    guard !unsaved.isEmpty else { say("No changes from this chat to commit.", .dim); return }
    let (ok, text) = git.commit(unsaved.sorted(), message: commitMessage(for: unsavedRequest))
    say(ok ? "✓ Committed \(text)" : "Not committed: \(text)", ok ? .green : .yellow)
    if ok { unsaved = []; unsavedMixed = [] }
}

@MainActor func push(asked: Bool) async {
    guard let (target, commits, address) = git.pending() else {
        if asked { say("Nothing to push, or this branch has no remote branch yet.", .dim) }
        return
    }
    let agreed = await interrupts.run {
        await toolbox.ask("push to \(target)", details: commits.prefix(15).map { $0 } + (commits.count > 15 ? ["and \(commits.count - 15) more"] : []) + ["To \(address). Others may be able to see it."], question: "Push these commits?")
    }
    guard agreed else {
        if !asked { offersPush = false; say("Pushing will not be offered again in this chat. Use /push.", .dim) }
        return
    }
    screen.setActivity("Pushing")
    let (ok, text) = git.push()
    say(ok ? "✓ Pushed to \(target)" : "Not pushed: \(text)", ok ? .green : .yellow)
}

/// After a change: run the tests, and let the model fix failures, 3 tries at most.
/// Returns false when the tests still fail.
@MainActor func testChanges() async -> Bool {
    guard chatView, offersTests, await !toolbox.changed.isEmpty, await toolbox.testCommand != nil else { return true }
    for attempt in 1...3 {
        screen.setActivity("Running the tests")
        guard let (passed, output) = await runTests() else {
            offersTests = false
            say("Tests will not be offered again in this chat. Use /test to run them.", .dim)
            return true
        }
        if passed { say("✓ Tests passed", .green); return true }
        guard attempt < 3 else { break }
        say("✗ Tests failed. Looking for a fix (try \(attempt) of 2)", .yellow)
        screen.setActivity("Fixing the tests")
        guard await reply(to: testFailureRequest(output)), await !toolbox.changed.isEmpty else { break }
    }
    say("The tests still fail. /undo reverts the last change.", .yellow)
    return false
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
    // No percentage: older messages are summarized, so a chat never fills up.
    guard chatView else { return }
    screen.setUsage("")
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
            say("\(used) of \(limit) tokens in the model's memory now. Older messages are summarized when it fills up, so the chat has no limit.", .dim)
        } catch { say(explain(error), .yellow) }
    case "/look color", "/look mono", "/look":
        // Plain /look switches to the other one.
        settings.look = prompt == "/look" ? (settings.look == .color ? .mono : .color) : prompt == "/look mono" ? .mono : .color
        if chatView { screen.setLook(settings.look, subtitle: subtitle) }
        do { try settings.save() } catch { say("This choice could not be saved.", .yellow) }
    case _ where prompt == "/memory" || prompt.hasPrefix("/remember ") || prompt.hasPrefix("/forget"): await handleMemory(prompt)
    case _ where prompt == "/test" || prompt.hasPrefix("/test "): await handleTest(prompt)
    case "/commit": await commit()
    case "/push": await push(asked: true)
    case "/show":
        if FileManager.default.fileExists(atPath: pictureFile.path) { NSWorkspace.shared.open(pictureFile) } else { say("No picture yet. One is taken when a web page changes.", .dim) }
    case "/voice", "/voice on", "/voice off":
        settings.voice = prompt == "/voice" ? settings.voice != true : prompt == "/voice on"
        voice.stop()
        if settings.voice == true { voice.speak("Voice is on.") }
        say(settings.voice == true ? "Voice is on. Ctrl-C stops it." : "Voice is off.", .dim)
        do { try settings.save() } catch { say("This choice could not be saved.", .yellow) }
    case "/undo": say(await toolbox.undo(), .dim)
    case _ where prompt.hasPrefix("/") && !prompt.dropFirst().contains("/"): say("Unknown command. Try /help.")
    default:
        if chatView { screen.setActivity("Thinking") }
        if await reply(to: prompt) {
            await finish(prompt)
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
        voice.stop()
        screen.line("❯ " + message, .bold)
        await handle(message)
    }
} else {
    while let input = reader.readLine() {
        let prompt = input.trimmingCharacters(in: .whitespaces)
        if !prompt.isEmpty { await handle(prompt) }
    }
}
