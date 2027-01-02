import Foundation
import FoundationModels

/// How a request goes on after the model stopped.
public enum Resume: Equatable, Sendable {
    /// Finished.
    case done
    /// Not finished; the text says what is already done and how to go on.
    case with(String)
    /// Cut short, and going on would not help.
    case stop
}

public actor Agent {
    public typealias TokenCounter = @Sendable ([Transcript.Entry]) async throws -> Int

    private let model: any LanguageModel
    private let tools: [any Tool]
    private let instructions: String
    private let contextSize: Int
    private let countTokens: TokenCounter
    private var session: LanguageModelSession
    private var memories: [String] = []
    private var guide: String?

    public init(model: any LanguageModel, tools: [any Tool] = [], instructions: String, contextSize: Int, countTokens: @escaping TokenCounter) {
        self.model = model
        self.tools = tools
        self.instructions = instructions
        self.contextSize = contextSize
        self.countTokens = countTokens
        session = LanguageModelSession(model: model, tools: tools, instructions: instructions)
    }

    public var transcript: Transcript { session.transcript }

    public func reset() { restart(with: []) }

    /// Continues a saved chat, with the current instructions and tools.
    public func resume(_ saved: Transcript) { restart(with: saved) }

    /// Sets what the assistant knows about the user, now and in later chats.
    /// `guide` is what the project says about itself; see ProjectGuide.swift.
    public func remember(_ memories: [String], guide: String? = nil) {
        self.memories = memories
        self.guide = guide
        restart(with: session.transcript)
    }

    public func usage() async throws -> (used: Int, limit: Int) {
        (try await countTokens(Array(session.transcript)), contextSize)
    }

    /// Sends a prompt and passes each new piece of the reply to `onText`.
    /// Makes room first when needed, so a chat can go on without end.
    /// When a big request fills the memory or uses up its tool calls, `resume`
    /// says how to go on in a fresh session. `start` is added to the first part only.
    public func send(_ prompt: String, start: String? = nil, withoutTools: Bool = false, resume: @Sendable (_ interrupted: Bool) async -> Resume = { $0 ? .stop : .done }, onCompact: @Sendable () -> Void = {}, onText: @Sendable (String) -> Void) async throws {
        try await makeRoom(onCompact: onCompact)
        var before = session.transcript, message = prompt + (start.map { "\n\n" + $0 } ?? "")
        let usesTools = withoutTools ? false : await needsTools(prompt)
        for part in 0... {
            var full: (any Error)?
            do {
                try await stream(message, usesTools: usesTools, onText: onText)
            } catch {
                guard isOutOfRoom(error) else { throw error }
                full = error
            }
            switch await resume(full != nil) {
            case .done:
                // A session that ran out of memory also lost the chat before it.
                if full != nil { restart(with: closing(before, message, "I worked on this as far as I could.")) }
                return
            case .with(let note) where part < Self.maxParts:
                message = prompt + "\n\n" + note
                onText("\n")
            default:
                guard let full else { return }
                restart(with: closing(before, message, "I ran out of room before this was finished."))
                throw full
            }
            // The next part starts without what this one read. The chat before it
            // is only shortened when it takes much room.
            do {
                try Task.checkCancellation()
                restart(with: before)
                if try await countTokens(Array(before)) > contextSize / 4 { try await compact(keeping: 0) }
                before = session.transcript
            } catch {
                // Stopped by the user: the chat still has to know what was done.
                restart(with: closing(before, message, "I was stopped before this was finished."))
                throw error
            }
        }
    }

    /// The chat up to now, with a request that has no reply of its own.
    private func closing(_ before: Transcript, _ message: String, _ reply: String) -> [Transcript.Entry] {
        Array(before) + [.prompt(.init(segments: [.text(.init(content: message))])), .response(.init(assetIDs: [], segments: [.text(.init(content: reply))]))]
    }

    /// A last safeguard; `resume` itself ends much earlier.
    static let maxParts = 200

    /// Above half full, old tool results go. If that is not enough, older turns
    /// become a summary.
    func makeRoom(onCompact: @Sendable () -> Void) async throws {
        guard try await countTokens(Array(session.transcript)) > contextSize / 2 else { return }
        restart(with: droppingOldResults(turns(in: session.transcript)).flatMap { $0 })
        guard try await countTokens(Array(session.transcript)) > contextSize / 2 else { return }
        onCompact()
        try await compact()
    }

    private func stream(_ prompt: String, usesTools: Bool, onText: @Sendable (String) -> Void) async throws {
        var printed = ""
        // Without a limit the model occasionally repeats itself forever.
        let options = GenerationOptions(maximumResponseTokens: contextSize / 4, toolCallingMode: usesTools ? .allowed : .disallowed)
        for try await snapshot in session.streamResponse(to: prompt, options: options) {
            try Task.checkCancellation()
            let piece = newText(in: snapshot.content, after: printed)
            if !piece.isEmpty { onText(piece) }
            printed = snapshot.content
        }
        try Task.checkCancellation()
    }

    /// Looks for bugs in one file's changes, one changed spot at a time. It has no
    /// tools, so it can not change anything, and its own sessions, so a big review
    /// does not fill the chat. `complete` is false when a part was not read.
    public func review(_ file: String, change: String) async throws -> (findings: [String], complete: Bool) {
        let spots = changedSpots(in: change)
        var findings: [String] = [], complete = spots.count <= maxSpots
        for spot in spots.prefix(maxSpots) {
            try Task.checkCancellation()
            if spot.count > maxReview { complete = false }
            let reviewer = LanguageModelSession(model: model, instructions: reviewInstructions)
            let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 700)
            do {
                let review = try await reviewer.respond(to: "File: \(file)\n\nThe change:\n\(trim(spot, to: maxReview))", generating: Review.self, options: options).content
                if let finding = review.finding { findings.append(finding) }
            } catch {
                try Task.checkCancellation()
                complete = false
            }
        }
        return (findings, complete)
    }

    /// One request in a session of its own, without tools or the chat so far.
    func writeAlone(_ message: String, instructions: String, limit: Int) async throws -> String {
        let model = model
        return try await limited(.seconds(75)) {
            try await LanguageModelSession(model: model, instructions: instructions).respond(to: message, options: GenerationOptions(maximumResponseTokens: limit)).content
        }
    }

    /// One answer in a fixed form, in a session of its own.
    func writePlan<Plan: Generable & Sendable>(_ kind: Plan.Type, _ message: String, _ instructions: String) async throws -> Plan {
        let model = model
        return try await limited(.seconds(45)) {
            try await LanguageModelSession(model: model, instructions: instructions).respond(to: message, generating: kind, options: GenerationOptions(maximumResponseTokens: 900)).content
        }
    }

    /// Adds work done outside the chat, so that later messages can refer to it.
    public func record(_ prompt: String, reply: String) { restart(with: closing(session.transcript, prompt, reply)) }

    /// Explains finished work and suggests a next step. Uses no tools, so it can
    /// not change anything, and its own session, so it does not fill the chat.
    public func talk(about request: String, change: String, news: [String], onText: @Sendable (String) -> Void) async throws {
        let partner = LanguageModelSession(model: model, instructions: talkInstructions)
        let facts = talkFacts(request: request, change: change, news: news)
        var printed = ""
        for try await snapshot in partner.streamResponse(to: facts, options: GenerationOptions(maximumResponseTokens: 200)) {
            try Task.checkCancellation()
            let piece = newText(in: snapshot.content, after: printed)
            if !piece.isEmpty { onText(piece) }
            printed = snapshot.content
        }
    }

    /// Whether a message is about the project. Without this check the model
    /// sometimes creates files in reply to small talk. Unsure means yes.
    func needsTools(_ prompt: String) async -> Bool {
        guard !tools.isEmpty, !isPlainStatement(prompt) else { return false }
        if isFileCreationRequest(prompt) { return true }
        let judge = LanguageModelSession(model: model, instructions: routingInstructions)
        let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 50)
        let answer = try? await judge.respond(to: "Message: \(prompt.prefix(1_000))", generating: Routing.self, options: options)
        return answer?.content.kind != .chat
    }

    /// Replaces older turns with a summary.
    func compact(keeping budget: Int? = nil) async throws {
        let (old, recent) = try await split(turns(in: session.transcript).filter { !isMemoryTurn($0) }, keeping: budget ?? contextSize / 4, count: countTokens)
        guard !old.isEmpty else { return }
        // About 3 characters per token leaves room for the reply.
        let text = trim(plainText(old.flatMap { $0 }), to: contextSize * 3 / 2)
        let writer = LanguageModelSession(model: model, instructions: "You summarize conversations.")
        // Without a summary the recap still lists the user's own messages.
        let summary = (try? await writer.respond(
            to: "Summarize this conversation in under 150 words. Keep facts the user stated, file names, changes made and unfinished requests.\n\n\(text)"
        ).content) ?? "Not available."
        try Task.checkCancellation()
        restart(with: summaryTurn(summary, of: old) + recent.flatMap { $0 })
    }

    private func restart(with history: some Sequence<Transcript.Entry>) {
        let fresh = LanguageModelSession(model: model, tools: tools, instructions: instructions)
        // Notes always come first and are never repeated or summarized.
        let past = turns(in: history).filter { !isMemoryTurn($0) }.flatMap { $0 }
        let entries = Array(fresh.transcript) + memoryTurn(memories, guide: guide) + past
        session = LanguageModelSession(model: model, tools: tools, transcript: Transcript(entries: entries))
    }
}

/// Whether the model ran out of memory. While it writes, the framework throws the
/// documented error. When a prompt or a tool result alone is too big, it throws an
/// internal type, which can only be told by its text.
func isOutOfRoom(_ error: any Error) -> Bool {
    if let error = error as? LanguageModelError { if case .contextSizeExceeded = error { return true }; return false }
    guard String(describing: type(of: error)) == "GenerativeError" else { return false }
    return String(reflecting: error).contains(/tokens, but the maximum allowed is|token context window/)
}

public func explain(_ error: any Error) -> String {
    if isOutOfRoom(error) { return "This step was too big for the model's memory. Your files and this chat are fine, and you can keep going: ask for one file or one function at a time." }
    if let error = error as? LanguageModelError {
        switch error {
        case .guardrailViolation: return "Apple's safety filter blocked this request or reply."
        case .refusal: return "The model declined this request."
        case .rateLimited: return "The model is busy. Try again shortly."
        case .unsupportedLanguageOrLocale: return "The model does not support this language."
        default: break
        }
    }
    return "Error: \(error.localizedDescription)"
}

public func explain(_ reason: SystemLanguageModel.Availability.UnavailableReason) -> String {
    switch reason {
    case .appleIntelligenceNotEnabled: "Turn on Apple Intelligence in System Settings, then try again."
    case .deviceNotEligible: "This Mac does not support Apple Intelligence."
    case .modelNotReady: "The model is not ready. It may still be downloading. Try again later."
    @unknown default: "The on-device model is not available."
    }
}
