import Foundation
import FoundationModels

public actor Agent {
    public typealias TokenCounter = @Sendable ([Transcript.Entry]) async throws -> Int

    private let model: any LanguageModel
    private let tools: [any Tool]
    private let instructions: String
    private let contextSize: Int
    private let countTokens: TokenCounter
    private var session: LanguageModelSession
    private var memories: [String] = []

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
    public func remember(_ memories: [String]) {
        self.memories = memories
        restart(with: session.transcript)
    }

    public func usage() async throws -> (used: Int, limit: Int) {
        (try await countTokens(Array(session.transcript)), contextSize)
    }

    /// Sends a prompt and passes each new piece of the reply to `onText`.
    /// Makes room first when needed, so a chat can go on without end.
    /// `canRetry` says whether sending the prompt a second time is harmless.
    public func send(_ prompt: String, canRetry: @Sendable () async -> Bool = { false }, onCompact: @Sendable () -> Void = {}, onText: @Sendable (String) -> Void) async throws {
        try await makeRoom(onCompact: onCompact)
        let before = session.transcript
        do {
            try await stream(prompt, onText: onText)
        } catch let error as LanguageModelError {
            guard case .contextSizeExceeded = error else { throw error }
            onCompact()
            guard await canRetry() else {
                // Changes may already have been approved, so the user decides.
                try await compact()
                throw error
            }
            restart(with: before)
            try await compact(keeping: 0)
            try await stream(prompt, onText: onText)
        }
    }

    /// Above half full, old tool results go. If that is not enough, older turns
    /// become a summary.
    func makeRoom(onCompact: @Sendable () -> Void) async throws {
        guard try await countTokens(Array(session.transcript)) > contextSize / 2 else { return }
        restart(with: droppingOldResults(turns(in: session.transcript)).flatMap { $0 })
        guard try await countTokens(Array(session.transcript)) > contextSize / 2 else { return }
        onCompact()
        try await compact()
    }

    private func stream(_ prompt: String, onText: @Sendable (String) -> Void) async throws {
        var printed = ""
        // Without a limit the model occasionally repeats itself forever.
        let options = GenerationOptions(maximumResponseTokens: contextSize / 4, toolCallingMode: await needsTools(prompt) ? .allowed : .disallowed)
        for try await snapshot in session.streamResponse(to: prompt, options: options) {
            try Task.checkCancellation()
            let piece = newText(in: snapshot.content, after: printed)
            if !piece.isEmpty { onText(piece) }
            printed = snapshot.content
        }
        try Task.checkCancellation()
    }

    /// Explains finished work and suggests a next step. Uses no tools, so it can
    /// not change anything, and its own session, so it does not fill the chat.
    public func talk(about request: String, change: String, news: [String], onText: @Sendable (String) -> Void) async throws {
        let partner = LanguageModelSession(model: model, instructions: talkInstructions)
        let facts = "The user asked: \(request.prefix(1_000))\n\nThe change:\n\(trim(change, to: 4_000))" + (news.isEmpty ? "" : "\n\nAfterwards: " + news.joined(separator: "; "))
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
        let summary = try await writer.respond(
            to: "Summarize this conversation in under 150 words. Keep facts the user stated, file names, changes made and unfinished requests.\n\n\(text)"
        ).content
        restart(with: summaryTurn(summary, of: old) + recent.flatMap { $0 })
    }

    private func restart(with history: some Sequence<Transcript.Entry>) {
        let fresh = LanguageModelSession(model: model, tools: tools, instructions: instructions)
        // Notes always come first and are never repeated or summarized.
        let past = turns(in: history).filter { !isMemoryTurn($0) }.flatMap { $0 }
        let entries = Array(fresh.transcript) + memoryTurn(memories) + past
        session = LanguageModelSession(model: model, tools: tools, transcript: Transcript(entries: entries))
    }
}

public func explain(_ error: any Error) -> String {
    if let error = error as? LanguageModelError {
        switch error {
        case .contextSizeExceeded: return "That request needed more text than the model can hold. The chat was shortened; check any changes, then ask for a smaller step."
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
