import Foundation

/// Shows a reply sentence by sentence and keeps back a claim that a file was
/// changed, or something was run, until the app knows whether that is true.
public struct ClaimFilter: Sendable {
    private var open = ""
    private var held: [String] = []

    public init() {}

    /// What can be shown now.
    public mutating func take(_ piece: String) -> String {
        open += piece
        var shown = ""
        while let end = open.firstRange(of: /[.!?:]["')*`]*\s+|\n+/) {
            shown += judge(String(open[..<end.upperBound]))
            open = String(open[end.upperBound...])
        }
        return shown
    }

    private mutating func judge(_ sentence: String) -> String {
        // After a held sentence the rest waits too, so that the order stays.
        if held.isEmpty, !claimsChange(sentence), !claimsRun(sentence) { return sentence }
        held.append(sentence)
        return ""
    }

    /// The rest, without claims that the app's own record shows to be false.
    /// `correction` says what is true instead.
    public mutating func finish(changed: Bool, ran: Bool) -> (text: String, correction: String?) {
        let last = judge(open)
        defer { self = ClaimFilter() }
        var wrong: [String] = []
        let kept = held.filter { sentence in
            let falseChange = claimsChange(sentence) && !changed, falseRun = claimsRun(sentence) && !ran && !changed
            if falseChange, !wrong.contains("changed") { wrong.append("changed") }
            if falseRun, !wrong.contains("run or opened") { wrong.append("run or opened") }
            return !falseChange && !falseRun
        }
        let facts = ["changed": "No file was changed.", "run or opened": "Nothing was run or opened."]
        return (kept.joined() + last, wrong.isEmpty ? nil : wrong.compactMap { facts[$0] }.joined(separator: " "))
    }
}

/// Whether the user wants something changed. In an answer to a question, "the
/// cache is updated" is no claim about files.
public func asksForChange(_ message: String) -> Bool {
    !message.contains(/^\s*(?:how|why|what|when|where|who|which|does|do|is|are|explain|describe|tell me)\b/.ignoresCase())
}

/// Ends with an error after the time limit, even when the work ignores that.
func limited<Value: Sendable>(_ limit: Duration, _ work: @escaping @Sendable () async throws -> Value) async throws -> Value {
    let task = Task(operation: work)
    let (results, sink) = AsyncStream.makeStream(of: Result<Value, any Error>.self)
    let waiter = Task { sink.yield(await task.result) }
    let timer = Task { try await Task.sleep(for: limit); sink.yield(.failure(ToolError("This took longer than \(limit.components.seconds) seconds, so I stopped it."))) }
    defer { task.cancel(); timer.cancel(); waiter.cancel(); sink.finish() }
    for await result in results {
        try Task.checkCancellation()
        return try result.get()
    }
    throw CancellationError()
}
