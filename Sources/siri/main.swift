import AppKit
import FoundationModels
import SiriCore
import Synchronization

let help = """
/plan, /manual, /edit, /auto   switch mode (or press Shift-Tab)
/new       start a new chat
/resume    continue the last saved chat in this folder
/show      open the last built app, or the last picture
/apps      list the apps built so far
/voice     read replies aloud, or stop
/review    look for bugs in the uncommitted changes
/commit    save this chat's last changes to git
/push      send commits to the remote, after asking
/plugins   list plugins
/plugin add <folder>   add a plugin, after you check its text
/plugin remove <name>
/memory    list what is remembered
/remember <text>   remember something everywhere
/forget <number>   remove a memory
/test      run the project's tests
/test <command>   choose the test command, or /test off
/undo      revert the last file change (not command effects)
/context   show how full the chat is
/look      change the colors
/background  change the background: white, bondi, lime, #rrggbb, or off
/exit      quit
Ctrl-C     stop the reply, clear the box, or quit
Option-Return adds a line. Up and Down recall messages.
"""

let terminal = Terminal()
var arguments = CommandLine.arguments.dropFirst()
if arguments.first == "--help" || arguments.first == "-h" {
    terminal.line("Usage: siri              start a chat\n       siri \"question\"   answer once and exit\n       siri --recent    start a chat in the last project you used\n       siri --ask        read a question from standard input and print a short answer,\n                         without access to files, commands or memories\n       siri --acp       work inside an editor that supports the Agent Client Protocol\n\n\(help)")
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
if arguments.first == "--check-page" { exit(await checkPageCommand(Array(arguments.dropFirst()))) }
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
    if let recent = SessionStore(vault: try? Vault()).recentFolder() { FileManager.default.changeCurrentDirectoryPath(recent) }
    arguments = []
}
if arguments.first == "--acp", arguments.count == 1 {
    // An editor talks to us over standard input and output; see ACP.swift.
    let server = ACPServer(write: { FileHandle.standardOutput.write($0 + Data("\n".utf8)) }) { folder, ui in
        let workspace = try Workspace(root: folder), root = workspace.root, modes = ModeSwitch(root: root)
        let memories = (try? MemoryStore(folder: root, vault: Vault()))?.forChat ?? []
        let guide = projectGuide(in: workspace)
        let toolbox = Toolbox(workspace: workspace, ui: ui, modes: modes)
        let agent = Agent(model: model, tools: toolbox.tools, instructions: codingInstructions, contextSize: model.contextSize) { try await model.tokenCount(for: $0) }
        let ready = Task { await agent.remember(memories, guide: guide) }
        return ACPServer.Chat(root: root, modes: modes) { prompt, onText in
            await ready.value
            await toolbox.beginRequest(prompt, mayRemove: asksToRemove(prompt))
            let filter = Mutex(ClaimFilter()), judged = asksForChange(prompt), said = Mutex("")
            try await agent.send(prompt, start: await toolbox.firstPart(), resume: { await toolbox.resume(interrupted: $0) }) { piece in
                let text = judged ? filter.withLock { $0.take(piece) } : piece
                said.withLock { $0 += text }
                if !text.isEmpty { onText(text) }
            }
            let changed = await toolbox.changed, ran = await toolbox.ran, end = filter.withLock { $0.finish(changed: !changed.isEmpty, ran: ran) }
            onText(end.text + (end.correction.map { "\n" + $0 } ?? ""))
            if let note = await toolbox.dataNote(for: said.withLock { $0 } + end.text) { onText("\n" + note) }
        }
    }
    let input = Thread {
        while let line = readLine() { if !line.isEmpty { server.receive(Data(line.utf8)) } }
        Task { await server.close(); exit(0) }
    }
    input.start()
    while true { try? await Task.sleep(for: .seconds(3_600)) }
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
let screen = Screen(modes: modes, look: settings.look, background: settings.background.flatMap(Background.init(choice:))) { event in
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
let plugins = PluginStore()
let lastReply = Mutex("")
/// What happened after the last reply: tests, commits, undo.
let news = Mutex<[String]>([])
@Sendable func tell(_ text: String) { news.withLock { $0 = $0.suffix(5) + [text] } }

func reply(to prompt: String, fixingTests: Bool = false) async -> Bool {
    let mode = modes.current
    lastReply.withLock { $0 = "" }
    return await interrupts.run {
        do {
            await toolbox.beginRequest(fixingTests ? "" : prompt, mayRemove: !fixingTests && asksToRemove(prompt))
            var message = request(prompt, mode: mode)
            let plugin = plugins.best(for: prompt, imports: await toolbox.importsInNamedFiles())
            if let plugin {
                if chatView { screen.line("Using the \(plugin.name) plugin", .dim) }
                message = plugin.added(to: message)
            }
            message = withNews(news.withLock { let all = $0; $0 = []; return all }, message)
            let filter = Mutex(ClaimFilter()), judged = fixingTests || asksForChange(prompt)
            let show: @Sendable (String) -> Void = { piece in
                guard !piece.isEmpty else { return }
                lastReply.withLock { $0 += piece }
                if chatView { screen.stream(piece) } else { terminal.write(piece) }
            }
            try await agent.send(message, start: await toolbox.firstPart(), withoutTools: plugin != nil && !fixingTests ? await toolbox.needsOnlyFacts() : false, resume: { await toolbox.resume(interrupted: $0) }, onCompact: { say("Summarizing older messages", .dim) }) { piece in
                show(judged ? filter.withLock { $0.take(piece) } : piece)
            }
            let changed = await toolbox.changed, ran = await toolbox.ran || fixingTests, end = filter.withLock { $0.finish(changed: !changed.isEmpty, ran: ran) }
            show(end.text)
            if chatView { screen.endStream() } else { terminal.line() }
            if let truth = end.correction {
                say("\(truth) (The model said otherwise, so I left that out.)", .yellow)
                tell("the app checked your last reply, which said something else: \(truth)")
            }
            if let note = await toolbox.dataNote(for: lastReply.withLock { $0 }) {
                say(note, .yellow)
                lastReply.withLock { $0 += "\n" + note }
                tell(note)
            }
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
    await agent.remember([], guide: projectGuide(in: workspace))
    exit(await reply(to: arguments.joined(separator: " ")) ? 0 : 1)
}

// A command the user chose is trusted. One that was found is asked about first.
let chosenTests = settings.tests?[workspace.root]
await toolbox.setTestCommand(chosenTests.map { $0.isEmpty ? nil : $0 } ?? detectTestCommand(in: workspace.root), trusted: chosenTests?.isEmpty == false)

/// A failure is shown once, when the chat starts. Nothing is saved then.
let vault = Result { try Vault() }
let store = SessionStore(vault: try? vault.get())
var sessionID = SessionStore.newID()
var memory: MemoryStore?

@MainActor func recallMemories() async { await agent.remember(memory?.forChat ?? [], guide: projectGuide(in: workspace)) }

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

/// The apps built so far, also by earlier chats.
var shelf = AppShelf(vault: try? vault.get())
/// The app the last message was about, so that "make it blue" means it.
var built: BuiltApp?

@MainActor func open(_ app: BuiltApp) async {
    let place = (app.root + "/" + app.path as NSString).abbreviatingWithTildeInPath
    guard let page = app.file else { say("\(app.title) is no longer at \(place).", .yellow); return }
    do {
        let browser = try await openInBrowser(page)
        say("Opened \(app.title) in \(browser): \(place)", .dim)
        tell("the app opened \(app.path) in the browser")
    } catch { say("\(app.title) could not be opened: \(error.localizedDescription) It is at \(place).", .yellow) }
}

/// Turns an idea into a page that was tried out, changes one that was built, or
/// opens it. False when the message is ordinary work.
@MainActor func build(_ prompt: String) async -> Bool {
    guard chatView else { return false }
    let latest = built ?? shelf.latest(in: workspace.root)
    if let app = shelf.asked(for: prompt, in: workspace.root) { built = app.root == workspace.root ? app : built; await open(app); return true }
    if let latest, latest == built || latest.file != nil, opensBuild(prompt) { built = latest; await open(latest); return true }
    guard modes.current != .plan else { return false }
    let isWeb = FileManager.default.fileExists(atPath: workspace.root + "/package.json")
    let found = buildIdea(in: prompt, inWebProject: isWeb)
    // Without the app's name, only a message right after it can mean it.
    let old = built ?? shelf.apps.last { $0.root == workspace.root && $0.file != nil && $0.isMeant(by: prompt) }
    let current = old == nil ? nil : await toolbox.page(old!.path)
    let change = old != nil && current != nil && changesBuild(prompt) && (found == nil || prompt.contains(/\b(?:it|this|that)\b/.ignoresCase()))
    guard change || found != nil else { built = nil; return false }
    let path = change ? old!.path : await toolbox.freeFolder(found!.folder) + "/index.html"
    let idea = change ? old!.idea : found!.text, kind = appKind(of: idea)
    lastReply.withLock { $0 = "" }
    await toolbox.beginRequest()
    say(change ? "Changing \(path)" : "Building \(path)", .dim)
    if !change, kind == .other { say("I build lists, trackers and calculators reliably. This is something else, so it may not work out.", .dim) }
    let saved = Mutex<String?>(nil)
    /// Ends without a change, and lets the chat remember why.
    @Sendable func stop(_ text: String) async -> Bool {
        say(text, .yellow)
        await agent.record(prompt, reply: text)
        return false
    }
    _ = await interrupts.run {
        do {
            // "It does not work" says little; what fails on the page says more.
            var known: [String] = []
            if change, let current, prompt.contains(/\b(?:fix|broken|work|works|working|bug|error|nothing)\b/.ignoresCase()) {
                screen.setActivity("Trying it out")
                known = await tryOut(current, isApp: !isSite(idea)) ?? []
            }
            let result = try await agent.buildPage(idea, current: change ? current : nil, change: change ? prompt : nil, known: known) { screen.setActivity($0) }
            let notes = result.notes.joined(separator: "\n")
            if result.unchanged { return await stop(notes.isEmpty ? "I could not do that with this app, so nothing was changed. I can change its details, choices, name and colors." : notes + "\nNothing was changed.") }
            if let problems = result.problems, !problems.isEmpty {
                let list = problems.prefix(3).map { "- \($0)" }.joined(separator: "\n")
                return await stop(change ? "I could not make that change work, so the app is as it was:\n\(list)" : "I could not build a version that works, so nothing was saved. What failed:\n\(list)\nI can build lists, trackers, calculators and simple websites.")
            }
            let answer = await toolbox.putPage(path, content: result.page, before: change ? current : nil)
            guard answer == "Created." || answer == "Edited." else { return await stop(answer == Toolbox.refused ? "Nothing was saved. What should be different?" : answer) }
            let isTracker = if case .tracker? = savedPlan(in: result.page)?.plan { true } else { false }
            let state = result.problems == nil ? "I could not try it out, so please check it."
                : isTracker ? "I tried adding, editing, searching and deleting an entry, and entries are still there after reopening."
                : kind == .site ? "I checked that it opens without errors. Replace anything in [brackets] with your own facts."
                : "It opens without errors and its buttons respond. Please check yourself that it does what you meant."
            let text = (change ? "Changed \(path). " : "Built \(path). It is one file and needs no server. ") + (notes.isEmpty ? "" : notes + "\n") + state + "\nTell me in your own words what to change."
            screen.stream(text)
            screen.endStream()
            lastReply.withLock { $0 = text }
            await agent.record(prompt, reply: text)
            saved.withLock { $0 = result.page }
            return true
        } catch {
            if Task.isCancelled { say("Stopped. Nothing was saved.", .yellow); return false }
            return await stop("I could not finish this: \(explain(error)) Nothing was saved.")
        }
    }
    guard let page = saved.withLock({ $0 }) else { return true }
    let app = BuiltApp(root: workspace.root, path: path, title: pageTitle(page), idea: change ? "\(idea)\nLater wishes: \(prompt)" : idea)
    built = app
    do { try shelf.remember(app) } catch { say("\(error)", .yellow) }
    turnChange = ""
    await noteChanges()
    unsavedRequest = prompt
    // The user asked for this: what was built opens by itself.
    await open(app)
    await showPicture(of: [path])
    if settings.voice == true { voice.speak(lastReply.withLock { $0 }) }
    return true
}

/// Everything that follows a reply: pictures, tests, git and speech.
@MainActor func finish(_ prompt: String) async {
    guard chatView else { return }
    var spoken = lastReply.withLock { $0 }
    let files = await toolbox.changed
    if !files.isEmpty {
        turnChange = ""
        say("Changed: " + files.sorted().joined(separator: ", "), .dim)
        await noteChanges()
        await showPicture(of: files)
        let passed = await testChanges()
        spoken += " " + (await talk(about: prompt))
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

var turnChange = ""

/// Collects what the last reply changed, before the next one resets it.
@MainActor func noteChanges() async {
    unsaved.formUnion(await toolbox.changed)
    unsavedMixed.formUnion(await toolbox.mixed)
    turnChange += await toolbox.changeText
}

/// Talks the finished change over with the user. Returns what was said.
@MainActor func talk(about request: String) async -> String {
    screen.setActivity("Thinking")
    let said = Mutex(""), change = turnChange, facts = news.withLock { $0 }
    _ = await interrupts.run {
        do {
            try await agent.talk(about: request, change: change, news: facts) { piece in
                said.withLock { $0 += piece }
                screen.stream(piece)
            }
        } catch {} // The work is done; only the talk is missing.
        screen.endStream()
        return true
    }
    let text = said.withLock { $0 }
    if !text.isEmpty { tell("you told the user: \(text.prefix(500))") }
    return text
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

@MainActor func handlePlugin(_ command: String) async {
    do {
        if command.hasPrefix("add ") {
            let path = NSString(string: command.dropFirst(4).trimmingCharacters(in: .whitespaces)).expandingTildeInPath
            let plugin = try PluginStore.read(URL(fileURLWithPath: path))
            let agreed = await interrupts.run {
                await toolbox.ask("add plugin \(plugin.name)", details: plugin.preview, question: "Add this plugin? Its text will guide the assistant.")
            }
            guard agreed else { return }
            try plugins.add(plugin)
            say("Added \(plugin.name).", .green)
        } else if command.hasPrefix("remove ") {
            let name = command.dropFirst(7).trimmingCharacters(in: .whitespaces)
            try plugins.remove(name)
            say("Removed \(name).", .dim)
        } else {
            say("Use /plugin add <folder> or /plugin remove <name>.")
        }
    } catch { say("\(error)", .yellow) }
}

@MainActor func commit() async {
    guard git.isRepository else { say("This folder is not a git repository. Run git init first.", .yellow); return }
    guard !unsaved.isEmpty else { say("No changes from this chat to commit.", .dim); return }
    let (ok, text) = git.commit(unsaved.sorted(), message: commitMessage(for: unsavedRequest))
    say(ok ? "✓ Committed \(text)" : "Not committed: \(text)", ok ? .green : .yellow)
    if ok { tell("the app committed the change"); unsaved = []; unsavedMixed = [] }
}

/// Looks at every uncommitted change, one file at a time. Changes nothing.
@MainActor func review() async {
    guard let changes = git.changesToReview(in: workspace) else { say("This folder is not a git repository. Run git init first.", .yellow); return }
    guard !changes.isEmpty else { say("No uncommitted changes to review.", .dim); return }
    var findings: [String] = []
    for (number, change) in changes.enumerated() {
        if chatView { screen.setActivity("Reviewing \(change.file) (\(number + 1) of \(changes.count))") }
        let result = Mutex<(findings: [String], complete: Bool)>(([], false))
        let finished = await interrupts.run {
            guard let found = try? await agent.review(change.file, change: change.change) else { return false }
            result.withLock { $0 = found }
            return true
        }
        guard finished else { say("Stopped.", .yellow); return }
        let (found, complete) = result.withLock { $0 }
        say(change.file, .bold)
        say(found.isEmpty ? "Nothing noticed." : found.joined(separator: "\n"))
        if !complete || !change.complete { say("Part of this change could not be read.", .yellow) }
        findings += found.map { "\(change.file): \($0.prefix(300))" }
    }
    say("Reviewed \(changes.count) file\(changes.count == 1 ? "" : "s"). The model misses bugs and can be wrong, so check each point.", .dim)
    if !findings.isEmpty { tell("a review of the uncommitted changes said: " + findings.prefix(3).joined(separator: " ")) }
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
    if ok { tell("the app pushed the commits") }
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
        if passed { tell("the tests passed"); say("✓ Tests passed", .green); return true }
        guard attempt < 3 else { break }
        say("✗ Tests failed. Looking for a fix (try \(attempt) of 2)", .yellow)
        screen.setActivity("Fixing the tests")
        let fixed = await reply(to: testFailureRequest(output), fixingTests: true)
        await noteChanges()
        guard fixed, await !toolbox.changed.isEmpty else { break }
    }
    tell("the tests still fail")
    say("The tests still fail. /undo reverts the last change.", .yellow)
    return false
}

func runTests() async -> (passed: Bool, output: String)? {
    let result = Mutex<(passed: Bool, output: String)?>(nil)
    _ = await interrupts.run {
        await toolbox.allowMoreCalls()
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

var awaitsLook = false

@MainActor func askForLook() {
    guard chatView else { say("Colors: " + Settings.Look.allCases.map(\.rawValue).joined(separator: ", ")); return }
    screen.line("What color do you want?", .bold)
    screen.looks()
    screen.line("Type a number or a name. /look changes it later.", .dim)
    awaitsLook = true
}

@MainActor func setBackground(_ choice: String) {
    guard chatView else { say("The background can only be changed in the chat view."); return }
    let found = Background(choice: choice), off = ["off", "none", "system", "default"].contains(choice.lowercased())
    guard found != nil || off else {
        say("Backgrounds: " + Background.all.map(\.title).joined(separator: ", ") + ". Type /background and a name, a color such as #ffcc00, or off.")
        return
    }
    settings.background = found?.key
    screen.setLook(settings.look, background: found, subtitle: subtitle)
    say(found.map { "\($0.title) it is. If nothing changed, this terminal does not allow it; /background off goes back." } ?? "The background is the terminal's own again.", .dim)
    do { try settings.save() } catch { say("This choice could not be saved.", .yellow) }
}

@MainActor func setLook(_ look: Settings.Look) {
    settings.look = look
    settings.choseLook = true
    if chatView { screen.setLook(look, background: settings.background.flatMap(Background.init(choice:)), subtitle: subtitle) }
    say("\(look.title) it is.", .dim)
    do { try settings.save() } catch { say("This choice could not be saved.", .yellow) }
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
        news.withLock { $0 = [] }
        built = nil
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
            let lost = store.unreadable
            if lost > 0 { say("\(lost) saved chat\(lost == 1 ? "" : "s") can not be opened: damaged, changed, or encrypted with another key.", .yellow) }
        }
    case "/context":
        do {
            let (used, limit) = try await agent.usage()
            say("\(used) of \(limit) tokens in the model's memory now. Older messages are summarized when it fills up, so the chat has no limit.", .dim)
        } catch { say(explain(error), .yellow) }
    case "/look": askForLook()
    case "/background": setBackground("")
    case _ where prompt.hasPrefix("/background "): setBackground(prompt.dropFirst(12).trimmingCharacters(in: .whitespaces))
    case _ where prompt.hasPrefix("/look "):
        if let look = Settings.Look(choice: String(prompt.dropFirst(6))) { setLook(look) } else { askForLook() }
    case _ where prompt == "/memory" || prompt.hasPrefix("/remember ") || prompt.hasPrefix("/forget"): await handleMemory(prompt)
    case _ where prompt == "/test" || prompt.hasPrefix("/test "): await handleTest(prompt)
    case "/plugins":
        say(plugins.all.map { "\($0.name)\($0.builtIn ? "" : " (added)"): \($0.description)" }.joined(separator: "\n"))
    case _ where prompt.hasPrefix("/plugin "): await handlePlugin(prompt.dropFirst(8).trimmingCharacters(in: .whitespaces))
    case "/apps":
        let lines = shelf.apps.reversed().map { "\($0.title)\($0.file == nil ? " (gone)" : ""): \(($0.root + "/" + $0.path as NSString).abbreviatingWithTildeInPath)" }
        say(lines.isEmpty ? "No apps built yet. Describe one, such as: a tracker for my job applications." : lines.joined(separator: "\n") + "\nSay \"open my ...\" to open one.")
        if let problem = shelf.problem { say(problem, .yellow) }
    case "/review": await review()
    case "/commit": await commit()
    case "/push": await push(asked: true)
    case "/show":
        if let app = built ?? shelf.latest(in: workspace.root), app.file != nil {
            await open(app)
        } else if FileManager.default.fileExists(atPath: pictureFile.path) { NSWorkspace.shared.open(pictureFile) } else { say("No picture yet. One is taken when a web page changes.", .dim) }
    case "/voice", "/voice on", "/voice off":
        settings.voice = prompt == "/voice" ? settings.voice != true : prompt == "/voice on"
        voice.stop()
        if settings.voice == true { voice.speak("Voice is on.") }
        say(settings.voice == true ? "Voice is on. Ctrl-C stops it." : "Voice is off.", .dim)
        do { try settings.save() } catch { say("This choice could not be saved.", .yellow) }
    case "/undo": tell("the user undid the last change"); say(await toolbox.undo(), .dim)
    case _ where prompt.hasPrefix("/") && !prompt.dropFirst().contains("/"): say("Unknown command. Try /help.")
    default:
        if chatView { screen.setActivity("Thinking") }
        if await build(prompt) {
            await learn(from: prompt)
        } else if await reply(to: prompt) {
            await finish(prompt)
            await learn(from: prompt)
        }
        if case .success = vault { do { try store.save(await agent.transcript, id: sessionID, folder: workspace.root) } catch { say("This chat could not be saved.", .yellow) } }
    }
    await showUsage()
    if chatView { screen.setActivity(nil) }
}

if chatView {
    screen.start(subtitle: subtitle)
    do {
        memory = try MemoryStore(folder: workspace.root, vault: vault.get())
    } catch { say("\(error)", .yellow) }
    await recallMemories()
    await showUsage()
    if settings.choseLook != true { askForLook() }
    for await message in messages {
        voice.stop()
        screen.line("❯ " + message, .bold)
        let look = awaitsLook ? Settings.Look(choice: message) : nil
        awaitsLook = false
        // Anything that is not a color is an ordinary message.
        if let look { setLook(look) } else { await handle(message) }
    }
} else {
    if case .failure(let error) = vault { say("\(error)", .yellow) }
    while let input = reader.readLine() {
        let prompt = input.trimmingCharacters(in: .whitespaces)
        if !prompt.isEmpty { await handle(prompt) }
    }
}
