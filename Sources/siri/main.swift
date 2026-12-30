import Foundation
import FoundationModels
import SiriCore

let help = """
/help   show this list
/new    start a new chat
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
let agent = Agent(model: model, tools: toolbox.tools, instructions: codingInstructions)

let interrupts = Interrupts()

func reply(to prompt: String) async -> Bool {
    await interrupts.run {
        do {
            try await agent.send(prompt) { terminal.write($0) }
            terminal.line()
            return true
        } catch {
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
        terminal.line("New chat.", .dim)
    case "/undo": terminal.line(await toolbox.undo(), .dim)
    case _ where prompt.hasPrefix("/"): terminal.line("Unknown command. Try /help.")
    default: _ = await reply(to: prompt)
    }
}
