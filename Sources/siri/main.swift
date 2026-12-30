import Foundation
import FoundationModels
import SiriCore

let help = """
/help   show this list
/new    start a new chat
/resume continue the last saved chat in this folder
/context show how full the chat is
/undo   revert the last file change (not command effects)
/exit   quit
Ctrl-C  stop the current reply, or quit at the prompt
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

let reader = LineReader()
let folder = FileManager.default.currentDirectoryPath
guard let workspace = try? Workspace(root: folder) else {
    terminal.error("Cannot open the current folder.")
    exit(1)
}
let toolbox = Toolbox(workspace: workspace, ui: Approver(terminal: terminal, reader: reader))
let agent = Agent(model: model, tools: toolbox.tools, instructions: codingInstructions, contextSize: model.contextSize) {
    try await model.tokenCount(for: $0)
}
let store = SessionStore()
var sessionID = SessionStore.newID()

let interrupts = Interrupts()

func reply(to prompt: String) async -> Bool {
    await interrupts.run {
        do {
            await toolbox.beginRequest()
            try await agent.send(prompt, onCompact: { terminal.line("  shortening the chat to make room", .dim) }) { terminal.write($0) }
            terminal.line()
            return true
        } catch {
            await toolbox.settle()
            terminal.line()
            terminal.error(Task.isCancelled ? "Stopped." : explain(error))
            return false
        }
    }
}

if !arguments.isEmpty {
    exit(await reply(to: arguments.joined(separator: " ")) ? 0 : 1)
}

terminal.line("siri (unofficial) · on-device · \(folder)", .dim)
terminal.line("/help for commands", .dim)
while true {
    terminal.write("> ", .bold)
    guard let input = reader.readLine() else { terminal.line(); break }
    let prompt = input.trimmingCharacters(in: .whitespaces)
    switch prompt {
    case "": continue
    case "/exit", "/quit": exit(0)
    case "/help": terminal.line(help)
    case "/new":
        await agent.reset()
        sessionID = SessionStore.newID()
        terminal.line("New chat.", .dim)
    case "/resume":
        if let saved = store.latest(folder: workspace.root, excluding: sessionID) {
            await agent.resume(saved.transcript)
            sessionID = saved.id
            terminal.line("Resumed the last chat.", .dim)
        } else {
            terminal.line("No other saved chat for this folder.", .dim)
        }
    case "/context":
        do {
            let (used, limit) = try await agent.usage()
            terminal.line("\(used) of \(limit) tokens used (\(used * 100 / limit)%)", .dim)
        } catch { terminal.error(explain(error)) }
    case "/undo": terminal.line(await toolbox.undo(), .dim)
    case _ where prompt.hasPrefix("/"): terminal.line("Unknown command. Try /help.")
    default:
        _ = await reply(to: prompt)
        do { try store.save(await agent.transcript, id: sessionID, folder: workspace.root) } catch { terminal.error("This chat could not be saved.") }
    }
}
