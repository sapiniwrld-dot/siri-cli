import Foundation
import FoundationModels

public struct Memory: Codable, Equatable, Sendable {
    public var text: String
    /// The project it belongs to. Nil means everywhere.
    public var folder: String?

    public init(text: String, folder: String?) {
        self.text = text
        self.folder = folder
    }
}

/// Facts and preferences kept between chats.
public struct MemoryStore: Sendable {
    static let maxLength = 200
    static let maxTotal = 1_800 // characters given to a chat, about 600 tokens
    static let maxCount = 200

    let url: URL
    let folder: String
    private let vault: Vault
    private var all: [Memory]

    public init(folder: String, vault: Vault, url: URL = appFolder.appendingPathComponent("memory.json")) throws {
        self.vault = vault
        self.folder = folder
        self.url = url
        if FileManager.default.fileExists(atPath: url.path) {
            // A damaged file is reported, not silently replaced.
            guard let saved = try? JSONDecoder().decode([Memory].self, from: vault.read(url)) else {
                throw ToolError("Cannot read \(url.path). It was damaged, changed, or encrypted with another key. Restore or remove it to use memory.")
            }
            all = saved
        } else {
            all = []
        }
    }

    /// Memories that apply in this folder, oldest first.
    public var current: [Memory] { all.filter { $0.folder == nil || $0.folder == folder } }

    /// The newest memories that fit in a chat.
    public var forChat: [String] {
        var used = 0
        return current.reversed().prefix { used += $0.text.count + 3; return used <= Self.maxTotal }.reversed().map(\.text)
    }

    public mutating func add(_ text: String, everywhere: Bool, replacing old: Memory? = nil) throws {
        let text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !text.isEmpty else { throw ToolError("Nothing to remember.") }
        guard text.count <= Self.maxLength else { throw ToolError("That is too long to remember. Keep it under \(Self.maxLength) characters.") }
        guard !looksSecret(text) else { throw ToolError("That looks like a password or key, so it was not saved.") }
        var new = all.filter { $0 != old && !($0.text.lowercased() == text.lowercased() && ($0.folder == nil || $0.folder == folder)) }
        new.append(Memory(text: text, folder: everywhere ? nil : folder))
        try save(new.suffix(Self.maxCount))
    }

    /// Removes by the number shown in the list, starting at 1.
    public mutating func forget(_ number: Int) throws -> Memory {
        guard current.indices.contains(number - 1) else { throw ToolError("There is no memory \(number). Use /memory to see the list.") }
        let memory = current[number - 1]
        try save(all.filter { $0 != memory })
        return memory
    }

    private mutating func save(_ new: some Collection<Memory>) throws {
        try vault.write(JSONEncoder().encode(Array(new)), to: url)
        all = Array(new)
    }
}

/// Errs on the side of not saving.
func looksSecret(_ text: String) -> Bool {
    if text.contains(/(?i)\b(pass(word|code|phrase)?|secret|token|api.?key|private key|credential|pin|ssn|social security|credit card|cvv)\b/) { return true }
    if text.contains(/\b(?:\d[ -]?){9,}\b/) { return true }
    if text.contains(/\b(sk|pk|rk|ghp|gho|ghs|github_pat|glpat|xox[a-z]|AKIA|AIza)[-_A-Za-z0-9]{6,}/) { return true }
    return text.split(whereSeparator: { $0.isWhitespace || $0 == "\"" }).contains { word in
        word.count >= 16 && word.contains(where: \.isNumber) && word.contains(where: \.isLetter) && !word.contains("/")
    }
}

public struct Lesson: Equatable, Sendable {
    public var text: String
    public var everywhere: Bool
    public var replaces: Memory?
}

@Generable
struct LessonDraft {
    @Guide(description: "What the message says about the user or project, as one short sentence") var learned: String
}

/// The model words a memory well, but in testing it called every message worth
/// remembering. So `statesSomethingLasting` decides, and the model only writes.
let lessonInstructions = """
You keep notes about a user for a coding assistant. Given one message, write down what it says about the user, their project or how they like things done.
Examples:
"I like short names" -> The user likes short variable names.
"I'm Sam" -> The user's name is Sam.
"Never use semicolons" -> The user never wants semicolons.
"We use pytest here" -> The project uses pytest.
"""

private let stopWords: Set<String> = ["user", "users", "project", "this", "that", "the", "their", "they", "them", "with", "uses", "wants", "prefers", "always", "should", "using", "called", "named", "have", "from", "over", "for", "and", "are", "not", "has"]

private func keyWords(_ text: String) -> Set<String> {
    Set(text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count >= 3 && !stopWords.contains($0) })
}

/// Whether a message states a fact or preference that should outlive the chat.
/// Misses are fine, since `/remember` exists. Wrong memories are worse.
func statesSomethingLasting(_ message: String) -> Bool {
    let text = message.lowercased().replacing("\u{2019}", with: "'").trimmingCharacters(in: .whitespacesAndNewlines)
    guard text.count <= 600, !text.hasSuffix("?") else { return false }
    if text.contains(/\b(this time|for now|just now|today|right now|in this case|for this one|i think|i guess|maybe)\b/) { return false }
    let lasting: [String] = [
        #"\bfrom now on\b"#, #"\bin (?:the )?future\b"#, #"^(?:please )?remember\b"#,
        #"\bi(?: always| never| usually| really)? prefer\b"#, #"\bi (?:always|never|usually) "#,
        #"^(?:please )?(?:always|never) "#, #"\byou should (?:always|never) "#,
        #"\bi (?:like|love|hate|dislike) (?!it\b|that\b|this\b|the\b)"#,
        #"\bmy name is\b"#, #"\bcall me\b"#, #"\bi(?:'m| am) (?:a|an) (?!bit\b|little\b|lot\b)"#, #"\bi(?:'m| am) (?:new to|learning|studying)\b"#,
        #"\bi (?:work|study|live) (?:at|in|as|for|with|on)\b"#, #"\bi use \w"#,
        #"\bwe (?:always |never |usually )?(?:use|deploy|ship|target|support|follow) "#,
        #"\b(?:my|our|this|the) (?:project|app|site|repo|game|bot|team) (?:is called|is named|uses|targets|supports|runs on|deploys)\b"#,
    ]
    return lasting.contains { text.range(of: $0, options: .regularExpression) != nil }
}

/// A lasting statement that asks for nothing, such as "My app is called Orbit."
func isPlainStatement(_ message: String) -> Bool {
    statesSomethingLasting(message) && message.range(of: #"(?i)\b(fix|add|change|create|make|write|run|test|read|open|update|remove|delete|rename|move|explain|show|find|check|look|build|set|refactor|convert|implement)\b"#, options: .regularExpression) == nil
}

/// "We" and "this project" mean this folder; anything else is about the user.
func isAboutProject(_ message: String) -> Bool {
    message.range(of: #"(?i)\b(we|we're|we’re|our|(this|the|my) (project|app|site|repo|game|bot))\b"#, options: .regularExpression) != nil
}

/// Checks a draft against the message, so the model cannot invent a memory.
func accept(_ draft: LessonDraft, from message: String, known: [Memory]) -> Lesson? {
    let fact = draft.learned.trimmingCharacters(in: .whitespacesAndNewlines)
    let words = keyWords(fact), said = keyWords(message)
    // Compare word starts, so "deployment" matches "deploy" and "adds" matches "add".
    let grounded = words.filter { word in said.contains { $0.hasPrefix(word) || word.hasPrefix($0) || $0.prefix(4) == word.prefix(4) } }
    guard !words.isEmpty, Double(grounded.count) >= Double(words.count) * 0.7 else { return nil }
    guard fact.count <= MemoryStore.maxLength, !looksSecret(message), !looksSecret(fact) else { return nil }
    guard !known.contains(where: { keyWords($0.text) == words }) else { return nil }
    return Lesson(text: fact, everywhere: !isAboutProject(message))
}

@Generable
struct Conflict {
    @Guide(description: "Number of the old note that can no longer be true, or 0 when both can be true") var number: Int
}

/// Looks for something to remember in the user's own message. File text and
/// command output are never passed in, so they cannot plant a memory.
public func findLesson(in message: String, known: [Memory], model: any LanguageModel) async -> Lesson? {
    guard statesSomethingLasting(message), !looksSecret(message) else { return nil }
    let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 120)
    let judge = LanguageModelSession(model: model, instructions: lessonInstructions)
    guard let draft = try? await judge.respond(to: "Message: \(message)", generating: LessonDraft.self, options: options).content,
          var lesson = accept(draft, from: message, known: known)
    else { return nil }
    // Only notes that share a word can be replaced, which limits mistakes.
    let related = known.filter { !keyWords($0.text).isDisjoint(with: keyWords(lesson.text)) || $0.text.lowercased().contains("prefer") && lesson.text.lowercased().contains("prefer") }
    if !related.isEmpty {
        let list = related.enumerated().map { "\($0 + 1). \($1.text)" }.joined(separator: "\n")
        let checker = LanguageModelSession(model: model, instructions: "You find old notes that a new note contradicts.")
        if let answer = try? await checker.respond(to: "Old notes:\n\(list)\n\nNew note: \(lesson.text)", generating: Conflict.self, options: options).content,
           related.indices.contains(answer.number - 1) {
            lesson.replaces = related[answer.number - 1]
        }
    }
    return lesson
}

private let memoryHeading = "Notes from our earlier chats. Follow my preferences when they apply:"

/// Memories as an ordinary exchange, like `summaryTurn`.
func memoryTurn(_ memories: [String], guide: String? = nil) -> [Entry] {
    guard !memories.isEmpty || guide != nil else { return [] }
    // The user's own notes come last, so they win over the project's.
    let text = memoryHeading + "\n" + ([guide].compactMap { $0 } + memories.map { "- " + $0 }).joined(separator: "\n")
    return [
        .prompt(.init(segments: [.text(.init(content: text))])),
        .response(.init(assetIDs: [], segments: [.text(.init(content: "Understood. I will keep these in mind."))])),
    ]
}

func isMemoryTurn(_ turn: [Entry]) -> Bool {
    guard case .prompt(let prompt)? = turn.first, case .text(let part)? = prompt.segments.first else { return false }
    return part.content.hasPrefix(memoryHeading)
}
