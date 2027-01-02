import Foundation
import FoundationModels
import Synchronization

/// Speaks the Agent Client Protocol, so that editors can use the assistant.
/// One JSON-RPC message per line. All file and command rules stay in `Toolbox`;
/// this only carries its questions to the editor and the answers back.
/// See https://agentclientprotocol.com
public final class ACPServer: Sendable {
    /// What a session needs. `run` answers one prompt and streams the reply.
    public struct Chat: Sendable {
        let root: String
        let modes: ModeSwitch
        let run: @Sendable (String, @escaping @Sendable (String) -> Void) async throws -> Void
        public init(root: String, modes: ModeSwitch, run: @escaping @Sendable (String, @escaping @Sendable (String) -> Void) async throws -> Void) {
            self.root = root
            self.modes = modes
            self.run = run
        }
    }
    public typealias Factory = @Sendable (_ folder: String, _ ui: any UserInterface) throws -> Chat

    enum ID: Sendable {
        case number(Int), text(String), none
        init(_ value: Any?) {
            self = if let text = value as? String { .text(text) } else if let number = value as? Int { .number(number) } else { .none }
        }
        var json: Any {
            switch self {
            case .number(let number): number
            case .text(let text): text
            case .none: NSNull()
            }
        }
    }
    struct Failure: Error {
        var code: Int, message: String
    }
    private struct State {
        var ready = false
        var chats: [String: (chat: Chat, ui: EditorInterface)] = [:]
        var running: [String: Task<Void, Never>] = [:]
    }

    private let state = Mutex(State())
    private let output: @Sendable (Data) -> Void
    /// Keeps messages whole and in order.
    private let writing = Mutex(())
    private let makeChat: Factory

    public init(write: @escaping @Sendable (Data) -> Void, makeChat: @escaping Factory) {
        output = write
        self.makeChat = makeChat
    }

    /// Handles one line from the editor. Prompts continue in the background.
    public func receive(_ line: Data) {
        guard let message = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else {
            return fail(.none, Failure(code: -32700, message: "Not a JSON message."))
        }
        let id = ID(message["id"])
        guard let method = message["method"] as? String else {
            if case .text(let key) = id { settle(key, message["result"] as? [String: Any]) }
            return
        }
        do {
            if let result = try perform(method, message["params"] as? [String: Any] ?? [:], id: id), message["id"] != nil {
                send(["id": id.json, "result": result])
            }
        } catch {
            if message["id"] != nil { fail(id, error as? Failure ?? Failure(code: -32603, message: "\(error)")) }
        }
    }

    /// Call when the editor is gone: refuses open questions and stops all work.
    public func close() async {
        let (chats, running) = state.withLock { (Array($0.chats.values), Array($0.running.values)) }
        running.forEach { $0.cancel() }
        chats.forEach { $0.ui.refuseAll() }
        for task in running { await task.value }
    }

    /// Returns the result, or nil when the answer comes later or is not wanted.
    private func perform(_ method: String, _ params: [String: Any], id: ID) throws -> [String: Any]? {
        if method == "initialize" {
            state.withLock { $0.ready = true }
            return ["protocolVersion": 1, "agentCapabilities": ["loadSession": false], "agentInfo": ["name": "siri-cli", "title": "siri-cli", "version": "3.1"], "authMethods": [Any]()]
        }
        guard state.withLock({ $0.ready }) else { throw Failure(code: -32600, message: "Send initialize first.") }
        switch method {
        case "session/new":
            guard let folder = params["cwd"] as? String, folder.hasPrefix("/") else { throw Failure(code: -32602, message: "cwd must be an absolute path.") }
            let key = UUID().uuidString
            let ui = EditorInterface { [weak self] in self?.send($0.merging(["params": ($0["params"] as? [String: Any] ?? [:]).merging(["sessionId": key]) { $1 }]) { $1 }) }
            let chat: Chat
            do { chat = try makeChat(folder, ui) } catch { throw Failure(code: -32602, message: "Cannot open \(folder).") }
            ui.root.withLock { $0 = chat.root }
            state.withLock { $0.chats[key] = (chat, ui) }
            let modes = Mode.allCases.filter { chat.modes.allowsAll || !$0.appliesChanges }
            return ["sessionId": key, "modes": ["currentModeId": chat.modes.current.rawValue, "availableModes": modes.map { ["id": $0.rawValue, "name": $0.title, "description": $0.summary] }]]
        case "session/set_mode":
            let (chat, _) = try session(params).1
            guard let mode = (params["modeId"] as? String).flatMap(Mode.init(rawValue:)), chat.modes.set(mode) else { throw Failure(code: -32602, message: "This mode is not available here.") }
            return [:]
        case "session/cancel":
            let (key, (_, ui)) = try session(params)
            state.withLock { $0.running[key] }?.cancel()
            ui.refuseAll()
            return nil
        case "session/prompt":
            let (key, (chat, ui)) = try session(params)
            let prompt = Self.text(of: params["prompt"] as? [[String: Any]] ?? [])
            guard !prompt.isEmpty else { throw Failure(code: -32602, message: "The prompt has no text.") }
            try state.withLock {
                guard $0.running[key] == nil else { throw Failure(code: -32600, message: "This session is still working on a prompt.") }
                ui.begin()
                $0.running[key] = Task.detached { [self] in
                    let reason = await answer(prompt, chat, ui)
                    state.withLock { $0.running[key] = nil }
                    send(["id": id.json, "result": ["stopReason": reason]])
                }
            }
            return nil
        default: throw Failure(code: -32601, message: "\(method) is not supported.")
        }
    }

    private func answer(_ prompt: String, _ chat: Chat, _ ui: EditorInterface) async -> String {
        do {
            try await chat.run(request(prompt, mode: chat.modes.current)) { ui.reply($0) }
            return Task.isCancelled ? "cancelled" : "end_turn"
        } catch {
            if Task.isCancelled || error is CancellationError { return "cancelled" }
            ui.reply("\n" + explain(error))
            guard let error = error as? LanguageModelError else { return "end_turn" }
            return switch error {
            case .refusal, .guardrailViolation: "refusal"
            case .contextSizeExceeded: "max_tokens"
            default: "end_turn"
            }
        }
    }

    private func session(_ params: [String: Any]) throws -> (String, (chat: Chat, ui: EditorInterface)) {
        let key = params["sessionId"] as? String ?? ""
        guard let found = state.withLock({ $0.chats[key] }) else { throw Failure(code: -32002, message: "Unknown session.") }
        return (key, found)
    }

    private func settle(_ key: String, _ result: [String: Any]?) {
        let outcome = result?["outcome"] as? [String: Any]
        // Anything but the exact approval counts as no.
        let allowed = outcome?["outcome"] as? String == "selected" && outcome?["optionId"] as? String == EditorInterface.allow
        state.withLock { $0.chats.values.map(\.ui) }.forEach { $0.settle(key, allowed) }
    }

    /// Text and links to files; other content is not announced as supported.
    static func text(of blocks: [[String: Any]]) -> String {
        blocks.compactMap { block in
            switch block["type"] as? String {
            case "text": block["text"] as? String
            case "resource_link": (block["uri"] as? String).map { "File: " + (URL(string: $0).flatMap { $0.isFileURL ? $0.path : nil } ?? $0) }
            default: nil
            }
        }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func fail(_ id: ID, _ failure: Failure) { send(["id": id.json, "error": ["code": failure.code, "message": failure.message]]) }

    private func send(_ message: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: message.merging(["jsonrpc": "2.0"]) { $1 }, options: .withoutEscapingSlashes) else { return }
        writing.withLock { _ in output(data) }
    }
}

/// Shows tool activity in the editor and asks its user for approval.
final class EditorInterface: UserInterface {
    static let allow = "allow"
    private final class Question: Sendable {
        let answered = DispatchSemaphore(value: 0)
        let allowed = Mutex(false)
    }
    private struct State {
        var open: [String: Question] = [:]
        /// After a cancel, later questions of the same prompt are refused too.
        var stopped = false
    }
    let root = Mutex("/")
    private let state = Mutex(State())
    private let send: @Sendable ([String: Any]) -> Void

    init(send: @escaping @Sendable ([String: Any]) -> Void) { self.send = send }

    func begin() { state.withLock { $0.stopped = false } }

    func reply(_ text: String) { update(["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": text]]) }

    func note(_ text: String) {
        update(call(text).merging(["sessionUpdate": "tool_call", "status": "completed"]) { $1 })
    }

    func output(_ text: String) {
        guard !text.isEmpty else { return }
        update(call("Command output", [PreviewLine(text: text, style: nil)]).merging(["sessionUpdate": "tool_call", "status": "completed", "kind": "execute"]) { $1 })
    }

    func show(_ title: String, preview: [PreviewLine]) {
        update(call(title, preview).merging(["sessionUpdate": "tool_call", "status": "completed"]) { $1 })
    }

    /// Blocks until the user answers in the editor or the prompt is cancelled.
    func approve(_ title: String, preview: [PreviewLine], question: String) -> Bool {
        let key = "p-" + UUID().uuidString, asked = Question()
        guard state.withLock({ if $0.stopped { return false }; $0.open[key] = asked; return true }) else { return false }
        let call = call(title, preview)
        update(call.merging(["sessionUpdate": "tool_call", "status": "pending"]) { $1 })
        send(["id": key, "method": "session/request_permission", "params": ["toolCall": call, "options": [
            ["optionId": Self.allow, "name": "Allow once", "kind": "allow_once"],
            ["optionId": "reject", "name": "Reject", "kind": "reject_once"],
        ]]])
        asked.answered.wait()
        let allowed = asked.allowed.withLock { $0 }
        update(["sessionUpdate": "tool_call_update", "toolCallId": call["toolCallId"]!, "status": allowed ? "completed" : "failed"])
        return allowed
    }

    func settle(_ key: String, _ allowed: Bool) {
        guard let question = state.withLock({ $0.open.removeValue(forKey: key) }) else { return }
        question.allowed.withLock { $0 = allowed }
        question.answered.signal()
    }

    func refuseAll() {
        let keys = state.withLock { $0.stopped = true; return Array($0.open.keys) }
        keys.forEach { settle($0, false) }
    }

    private func update(_ update: [String: Any]) { send(["method": "session/update", "params": ["update": update]]) }

    /// The fields that describe a tool call, with the same preview as in the terminal.
    private func call(_ title: String, _ preview: [PreviewLine] = []) -> [String: Any] {
        let word = title.prefix { $0 != " " }, name = title.dropFirst(word.count + 1)
        let kind = switch word {
        case "edit", "create", "replace": "edit"
        case "Reading": "read"
        case "Listing", "Searching": "search"
        case "run", "Running": "execute"
        default: "other"
        }
        var call: [String: Any] = ["toolCallId": UUID().uuidString, "title": title, "kind": kind]
        if kind == "edit" || kind == "read" { call["locations"] = [["path": root.withLock { $0 } + "/" + name]] }
        if !preview.isEmpty {
            let text = preview.map(\.text).joined(separator: "\n")
            // A longer fence than any in the text, so the text can not end it.
            var fence = "```"
            while text.contains(fence) { fence += "`" }
            call["content"] = [["type": "content", "content": ["type": "text", "text": "\(fence)\n\(text)\n\(fence)"]]]
        }
        return call
    }
}

extension Mode {
    /// One line for the editor's mode menu.
    var summary: String {
        switch self {
        case .plan: "Reads files, changes nothing"
        case .manual: "Asks before every change and command"
        case .edit: "Applies file changes, asks before commands"
        case .auto: "Applies file changes and runs harmless commands by itself"
        }
    }
}
