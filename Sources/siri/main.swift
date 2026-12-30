import Foundation
import FoundationModels
import SiriCore

let help = """
/plan, /edit, /auto   switch mode (or press Shift-Tab)
/new       start a new chat
/resume    continue the last saved chat in this folder
/undo      revert the last file change (not command effects)
/context   show how full the chat is
/look color, /look mono   colorful, or black and white
/exit      quit
Ctrl-C     stop the reply, clear the box, or quit
Option-Return adds a line. Up and Down recall messages.
"""

let terminal = Terminal()
let arguments = CommandLine.arguments.dropFirst()
if arguments.first == "--help" || arguments.first == "-h" {
    terminal.line("Usage: siri              start a chat\n       siri \"question\"   answer once and exit\n\n\(help)")
    exit(0)
}

let model = SystemLanguageModel.default
if case .unavailable(let reason) = model.availability {
    terminal.error(explain(reason))
    exit(1)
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

let store = SessionStore()
var sessionID = SessionStore.newID()

@MainActor func showUsage() async {
    guard chatView, let (used, limit) = try? await agent.usage() else { return }
    screen.setUsage("\(used * 100 / limit)% full")
}

@MainActor func handle(_ prompt: String) async {
    switch prompt {
    case "/exit", "/quit": exit(0)
    case "/help": say(help)
    case "/plan", "/edit", "/auto":
        let mode = Mode(rawValue: String(prompt.dropFirst()))!
        if modes.set(mode) {
            say(mode.title + " is on.", .dim)
        } else {
            say("Auto mode is off in your home folder. Start siri inside a project to use it.", .yellow)
        }
    case "/new":
        await agent.reset()
        sessionID = SessionStore.newID()
        say("New chat.", .dim)
    case "/resume":
        if let saved = store.latest(folder: workspace.root, excluding: sessionID) {
            await agent.resume(saved.transcript)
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
    case "/undo": say(await toolbox.undo(), .dim)
    case _ where prompt.hasPrefix("/") && !prompt.dropFirst().contains("/"): say("Unknown command. Try /help.")
    default:
        if chatView { screen.setActivity("Thinking") }
        _ = await reply(to: prompt)
        do { try store.save(await agent.transcript, id: sessionID, folder: workspace.root) } catch { say("This chat could not be saved.", .yellow) }
    }
    await showUsage()
    if chatView { screen.setActivity(nil) }
}

if chatView {
    screen.start(subtitle: subtitle)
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
