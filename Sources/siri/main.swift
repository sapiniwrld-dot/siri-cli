import Foundation
import FoundationModels
import SiriCore

let help = """
/help   show this list
/new    start a new chat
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

let agent = Agent(model: model, instructions: "You are a helpful assistant in a terminal. Answer briefly in plain text.")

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

let reader = LineReader()
terminal.line("siri (unofficial) · on-device · \(FileManager.default.currentDirectoryPath)", .dim)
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
    case _ where prompt.hasPrefix("/"): terminal.line("Unknown command. Try /help.")
    default: _ = await reply(to: prompt)
    }
}
