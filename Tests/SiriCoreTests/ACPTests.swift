import Foundation
import Synchronization
import Testing
@testable import SiriCore

/// Plays the editor: collects what the server writes and answers permissions.
private final class Editor: Sendable {
    let sent = Mutex<[Data]>([])
    /// Option to pick for each permission request; nil leaves it open.
    let choice: String?
    let server = Mutex<ACPServer?>(nil)
    let toolboxes = Mutex<[Toolbox]>([])

    init(choice: String? = "allow", run: @escaping @Sendable (Toolbox, String, @escaping @Sendable (String) -> Void) async throws -> Void = { _, _, _ in }) {
        self.choice = choice
        let new = ACPServer(write: { [weak self] in self?.receive($0) }) { [weak self] folder, ui in
            let workspace = try Workspace(root: folder), root = workspace.root, modes = ModeSwitch(root: root)
            let toolbox = Toolbox(workspace: workspace, ui: ui, modes: modes)
            self?.toolboxes.withLock { $0.append(toolbox) }
            return ACPServer.Chat(root: root, modes: modes) { prompt, onText in
                await toolbox.beginRequest()
                try await run(toolbox, prompt, onText)
            }
        }
        server.withLock { $0 = new }
    }

    private func receive(_ line: Data) {
        sent.withLock { $0.append(line) }
        let message = Self.parse(line)
        if message["method"] as? String == "session/request_permission", let choice, let id = message["id"] as? String {
            send(#"{"jsonrpc":"2.0","id":"\#(id)","result":{"outcome":{"outcome":"selected","optionId":"\#(choice)"}}}"#)
        }
    }
    static func parse(_ line: Data) -> [String: Any] { (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] ?? [:] }
    func send(_ line: String) { server.withLock { $0 }!.receive(Data(line.utf8)) }
    var messages: [[String: Any]] { sent.withLock { $0 }.map(Self.parse) }
    func answer(_ id: Int) -> [String: Any]? { messages.first { $0["id"] as? Int == id } }
    func wait(for id: Int) async throws -> [String: Any] {
        for _ in 0..<300 {
            if let found = answer(id) { return found }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw ToolError("no answer to \(id)")
    }
    func updates(_ kind: String) -> [[String: Any]] {
        messages.compactMap { ($0["params"] as? [String: Any])?["update"] as? [String: Any] }.filter { $0["sessionUpdate"] as? String == kind }
    }
    /// Starts a session and returns its id.
    func open(_ folder: String) throws -> String {
        send(#"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":1}}"#)
        send(#"{"jsonrpc":"2.0","id":1,"method":"session/new","params":{"cwd":"\#(folder)","mcpServers":[]}}"#)
        return try #require((answer(1)?["result"] as? [String: Any])?["sessionId"] as? String)
    }
    func prompt(_ session: String, _ text: String, id: Int = 2) {
        send(#"{"jsonrpc":"2.0","id":\#(id),"method":"session/prompt","params":{"sessionId":"\#(session)","prompt":[{"type":"text","text":"\#(text)"}]}}"#)
    }
}
private func code(_ message: [String: Any]?) -> Int? { (message?["error"] as? [String: Any])?["code"] as? Int }
private func stop(_ message: [String: Any]) -> String? { (message["result"] as? [String: Any])?["stopReason"] as? String }

@Test func acpStreamsAReplyOnSingleLines() async throws {
    let box = try Sandbox(), editor = Editor { _, prompt, onText in onText("You said\n"); onText(prompt) }
    let session = try editor.open(box.root.path)
    let hello = try #require(editor.answer(0)?["result"] as? [String: Any])
    #expect(hello["protocolVersion"] as? Int == 1)
    editor.prompt(session, "hi")
    #expect(stop(try await editor.wait(for: 2)) == "end_turn")
    let text = editor.updates("agent_message_chunk").compactMap { ($0["content"] as? [String: Any])?["text"] as? String }
    #expect(text == ["You said\n", "hi"])
    #expect(editor.sent.withLock { $0 }.allSatisfy { !$0.contains(UInt8(ascii: "\n")) })
}

@Test(arguments: ["allow", "reject", "something else"]) func acpChangesNeedTheUsersApproval(choice: String) async throws {
    let box = try Sandbox(), editor = Editor(choice: choice) { toolbox, _, onText in onText(await toolbox.writeFile("new.py", content: "x = 1\n")) }
    editor.prompt(try editor.open(box.root.path), "go")
    _ = try await editor.wait(for: 2)
    let request = try #require(editor.messages.first { $0["method"] as? String == "session/request_permission" })
    let call = try #require((request["params"] as? [String: Any])?["toolCall"] as? [String: Any])
    #expect(call["title"] as? String == "create new.py" && call["kind"] as? String == "edit")
    #expect(String(describing: call["content"]).contains("x = 1"))
    #expect(box.get("new.py") == (choice == "allow" ? "x = 1\n" : nil))
}

@Test func acpCancelRefusesTheOpenQuestion() async throws {
    let box = try Sandbox(), editor = Editor(choice: nil) { toolbox, _, _ in
        _ = await toolbox.writeFile("new.py", content: "x = 1\n")
        try Task.checkCancellation()
    }
    let session = try editor.open(box.root.path)
    editor.prompt(session, "go")
    for _ in 0..<300 where !editor.messages.contains(where: { $0["method"] as? String == "session/request_permission" }) { try await Task.sleep(for: .milliseconds(10)) }
    editor.prompt(session, "again", id: 3)
    #expect(code(editor.answer(3)) == -32600) // one request at a time
    editor.send(#"{"jsonrpc":"2.0","method":"session/cancel","params":{"sessionId":"\#(session)"}}"#)
    #expect(stop(try await editor.wait(for: 2)) == "cancelled")
    #expect(box.get("new.py") == nil)
}

@Test func acpModesFollowTheSameRules() async throws {
    let box = try Sandbox(), editor = Editor { toolbox, _, onText in onText(await toolbox.writeFile("new.py", content: "x = 1\n")) }
    let session = try editor.open(box.root.path)
    let modes = try #require((editor.answer(1)?["result"] as? [String: Any])?["modes"] as? [String: Any])
    #expect(modes["currentModeId"] as? String == "manual")
    func set(_ mode: String, _ id: Int) { editor.send(#"{"jsonrpc":"2.0","id":\#(id),"method":"session/set_mode","params":{"sessionId":"\#(session)","modeId":"\#(mode)"}}"#) }
    set("plan", 5)
    #expect(editor.answer(5)?["result"] != nil)
    editor.prompt(session, "go", id: 6)
    _ = try await editor.wait(for: 6)
    #expect(box.get("new.py") == nil)
    set("everything", 7)
    #expect(code(editor.answer(7)) == -32602)
    // The home folder allows no mode that changes files by itself.
    editor.send(#"{"jsonrpc":"2.0","id":8,"method":"session/new","params":{"cwd":"\#(NSHomeDirectory())","mcpServers":[]}}"#)
    let result = try #require(editor.answer(8)?["result"] as? [String: Any])
    let ids = ((result["modes"] as? [String: Any])?["availableModes"] as? [[String: Any]])?.compactMap { $0["id"] as? String }
    #expect(ids == ["plan", "manual"])
}

@Test func acpAnswersBadMessagesWithErrors() throws {
    let editor = Editor()
    editor.send(#"{"jsonrpc":"2.0","id":1,"method":"session/new","params":{"cwd":"/tmp","mcpServers":[]}}"#)
    #expect(code(editor.answer(1)) == -32600) // before initialize
    editor.send("not json")
    #expect(code(editor.messages.last) == -32700)
    editor.send(#"{"jsonrpc":"2.0","id":2,"method":"initialize","params":{"protocolVersion":9}}"#)
    #expect((editor.answer(2)?["result"] as? [String: Any])?["protocolVersion"] as? Int == 1)
    editor.send(#"{"jsonrpc":"2.0","id":3,"method":"nope"}"#)
    #expect(code(editor.answer(3)) == -32601)
    editor.send(#"{"jsonrpc":"2.0","id":4,"method":"session/new","params":{"cwd":"relative","mcpServers":[]}}"#)
    #expect(code(editor.answer(4)) == -32602)
    editor.prompt("missing", "hi", id: 5)
    #expect(code(editor.answer(5)) == -32002)
    let count = editor.messages.count
    editor.send(#"{"jsonrpc":"2.0","method":"unknown/notification"}"#)
    editor.send(#"{"jsonrpc":"2.0","id":"p99","result":{}}"#)
    #expect(editor.messages.count == count)
}
