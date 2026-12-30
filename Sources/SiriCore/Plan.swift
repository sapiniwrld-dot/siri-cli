import CryptoKit
import Foundation
import FoundationModels

/// A goal and the steps to it, kept as a Markdown checklist the user can edit.
public struct Plan: Equatable, Sendable {
    public struct Step: Equatable, Sendable {
        public var text: String
        public var done = false
    }
    static let maxSteps = 6
    public var goal: String
    public var steps: [Step]

    init(goal: String, steps: [String]) {
        self.goal = goal.split(whereSeparator: \.isNewline).joined(separator: " ")
        self.steps = steps.map { Step(text: $0) }
    }

    public var markdown: String { "# \(goal)\n\n" + steps.map { "- [\($0.done ? "x" : " ")] \($0.text)\n" }.joined() }

    /// Reads checklists, and also plain bullets and numbers added by hand.
    init?(markdown: String) {
        goal = ""
        steps = []
        for line in markdown.components(separatedBy: "\n").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if goal.isEmpty, line.hasPrefix("# ") {
                goal = String(line.dropFirst(2))
            } else if let match = line.firstMatch(of: /^(?:[-*]|\d+[.)])\s+(?:\[([ xX])\]\s*)?(.*)$/) {
                let text = match.2.trimmingCharacters(in: .whitespaces)
                if !text.isEmpty { steps.append(Step(text: text, done: match.1.map { $0 != " " } ?? false)) }
            }
        }
        if goal.isEmpty || steps.isEmpty { return nil }
    }

    /// Index of the first open step.
    public var next: Int? { steps.firstIndex { !$0.done } }

    /// Later steps are left out: the model starts on everything it is told about.
    public func request(for index: Int) -> String {
        let earlier = steps[..<index].filter(\.done).map { "- " + $0.text }.joined(separator: "\n")
        return "Do only this step now: \(steps[index].text)\n\n(It is part of this goal: \(goal))" + (earlier.isEmpty ? "" : "\nAlready done:\n\(earlier)") + "\n\nKeep all other code. If the step uses something from another file, import it at the top."
    }
}

/// One plan per project, outside the project so that the tools can not touch it.
public struct PlanStore: Sendable {
    public let url: URL

    public init(root: String, folder: URL = appFolder.appendingPathComponent("plans")) {
        let hash = SHA256.hash(data: Data(root.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
        url = folder.appendingPathComponent((root as NSString).lastPathComponent + "-" + hash + ".md")
    }

    public func load() -> Plan? { (try? String(contentsOf: url, encoding: .utf8)).flatMap(Plan.init(markdown:)) }
    public func save(_ plan: Plan) throws { try writePrivately(Data(plan.markdown.utf8), to: url) }
}

@Generable
struct PlanDraft {
    @Guide(description: "Steps in order. Each is one change to one file and names the file and function.", .maximumCount(6))
    var steps: [String]
}

let planInstructions = """
You split a programming request into steps for an assistant that can only make one small change at a time.
Each step changes one file. Write it as a plain sentence a person would say, with the file, the function and the exact names and values from the request. Do not write code. For example: "In cart.py, make total() add the shipping cost." or "Create tax.py with a function rate() that returns 0.2."
Put a change before the steps that depend on it.
Cover everything the user asked and nothing else. Do not add steps for importing, reading, testing, running or saving. Stop when the request is covered; most requests need one to four steps.
"""

/// Writes a plan. `facts` describes the project, see `Toolbox.projectFacts`.
public func makePlan(for request: String, facts: String, model: any LanguageModel) async throws -> Plan? {
    let planner = LanguageModelSession(model: model, instructions: planInstructions)
    let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 700)
    let draft = try await planner.respond(to: "\(facts)\n\nThe request: \(request.prefix(2_000))", generating: PlanDraft.self, options: options).content
    let steps = draft.steps.map { $0.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    return steps.isEmpty ? nil : Plan(goal: request, steps: Array(steps.prefix(Plan.maxSteps)))
}

extension Toolbox {
    /// File names, and the text of files that the request names or that are small.
    public func projectFacts(for request: String) -> String {
        guard let root = try? workspace.resolve(".") else { return "" }
        let files = workspace.files(under: root).paths, names = files.map(workspace.relative)
        var facts = "Files in the project:\n" + (names.isEmpty ? "(none)" : names.prefix(60).joined(separator: "\n")), room = 6_000
        let named = Set(zip(files, names).filter { request.localizedCaseInsensitiveContains(($0.1 as NSString).lastPathComponent) }.map(\.0))
        for file in files.filter(named.contains) + files.filter({ !named.contains($0) }) {
            guard room > 0, let data = try? workspace.data(at: file), let text = try? workspace.text(data, name: ""), !text.isEmpty else { continue }
            guard text.count <= room || named.contains(file) else { continue }
            let part = trim(text, to: room)
            facts += "\n\n\(workspace.relative(file)):\n\(part)"
            room -= part.count
        }
        return facts
    }
}
