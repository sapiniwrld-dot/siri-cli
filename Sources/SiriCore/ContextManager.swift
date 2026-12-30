import Foundation
import FoundationModels

typealias Entry = Transcript.Entry

/// Groups entries into turns. Each turn starts with a user prompt.
func turns(in entries: some Sequence<Entry>) -> [[Entry]] {
    var turns: [[Entry]] = []
    for entry in entries {
        switch entry {
        case .instructions: continue
        case .prompt: turns.append([entry])
        default: if turns.isEmpty { turns.append([entry]) } else { turns[turns.count - 1].append(entry) }
        }
    }
    return turns
}

/// Splits turns into older ones to summarize and recent ones that fit `budget`.
func split(_ turns: [[Entry]], keeping budget: Int, count: ([Entry]) async throws -> Int) async rethrows -> (old: [[Entry]], recent: [[Entry]]) {
    var start = turns.count, used = 0
    while start > 0 {
        used += try await count(turns[start - 1])
        if used > budget { break }
        start -= 1
    }
    return (Array(turns[..<start]), Array(turns[start...]))
}

/// Replaces long tool results with a short note, except in the last `recent`
/// turns. Files can be read again, so this loses little and frees the most room.
func droppingOldResults(_ turns: [[Entry]], recent: Int = 1) -> [[Entry]] {
    turns.enumerated().map { index, turn in
        guard index < turns.count - recent else { return turn }
        return turn.map { entry in
            guard case .toolOutput(let output) = entry, plainText([entry], toolLimit: 1_000).count > 300 else { return entry }
            let note = "[old result removed to save space; call \(output.toolName) again if you need it]"
            return .toolOutput(.init(id: output.id, toolName: output.toolName, segments: [.text(.init(content: note))]))
        }
    }
}

/// Plain text of a conversation, for the summary request.
func plainText(_ entries: [Entry], toolLimit: Int = 300) -> String {
    func text(_ segments: [Transcript.Segment]) -> String {
        segments.compactMap { if case .text(let part) = $0 { part.content } else { nil } }.joined(separator: "\n")
    }
    return entries.compactMap { entry in
        switch entry {
        case .prompt(let prompt): "User: " + text(prompt.segments)
        case .response(let response): "Assistant: " + text(response.segments)
        case .toolCalls(let calls): calls.map { "Tool call: \($0.toolName) \(trim($0.arguments.jsonString, to: toolLimit))" }.joined(separator: "\n")
        case .toolOutput(let output): "Tool result: " + trim(text(output.segments), to: toolLimit)
        default: nil
        }
    }.joined(separator: "\n")
}

/// Older turns as one ordinary exchange. The model ignored the same summary
/// when it was part of the instructions.
func summaryTurn(_ summary: String, of old: [[Entry]]) -> [Entry] {
    let asked = old.compactMap { turn -> String? in
        guard case .prompt? = turn.first else { return nil }
        return "- " + trim(String(plainText([turn[0]]).dropFirst("User: ".count)), to: 200)
    }.suffix(10)
    let recap = "Recap of our conversation so far.\nMy messages:\n\(asked.joined(separator: "\n"))\nSummary:\n\(summary)"
    return [
        .prompt(.init(segments: [.text(.init(content: trim(recap, to: 3_000)))])),
        .response(.init(assetIDs: [], segments: [.text(.init(content: "Thanks, I will use this recap."))])),
    ]
}
