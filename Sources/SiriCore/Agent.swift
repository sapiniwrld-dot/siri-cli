import Foundation
import FoundationModels

public actor Agent {
    private let model: any LanguageModel
    private let tools: [any Tool]
    private let instructions: String
    private var session: LanguageModelSession

    public init(model: any LanguageModel, tools: [any Tool] = [], instructions: String) {
        self.model = model
        self.tools = tools
        self.instructions = instructions
        session = LanguageModelSession(model: model, tools: tools, instructions: instructions)
    }

    public func reset() {
        session = LanguageModelSession(model: model, tools: tools, instructions: instructions)
    }

    /// Sends a prompt and passes each new piece of the reply to `onText`.
    public func send(_ prompt: String, onText: @Sendable (String) -> Void) async throws {
        var printed = ""
        for try await snapshot in session.streamResponse(to: prompt) {
            try Task.checkCancellation()
            let piece = newText(in: snapshot.content, after: printed)
            if !piece.isEmpty { onText(piece) }
            printed = snapshot.content
        }
        try Task.checkCancellation()
    }
}

public func explain(_ error: any Error) -> String {
    if let error = error as? LanguageModelError {
        switch error {
        case .contextSizeExceeded: return "This chat is too long for the model. Use /new to start again."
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
