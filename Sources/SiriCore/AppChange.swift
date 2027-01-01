import Foundation

/// The parts of a wish that need no model: renaming and removing a field, and
/// features that every tracker has. `rest` is what is left for the model.
struct TrackerChange: Sendable {
    var plan: TrackerPlan
    var renames: [[String]] = []
    var notes: [String] = []
    var rest = ""

    init(wish: String, plan: TrackerPlan) {
        self.plan = plan
        var left: [String] = []
        for clause in clauses(wish) {
            if let (index, name) = rename(in: clause) {
                let old = self.plan.fields[index].name
                self.plan.fields[index].name = name
                renames.append([old, name])
                notes.append("\(old) is now called \(name). Saved entries keep their values.")
            } else if let index = removal(in: clause) {
                let field = self.plan.fields.remove(at: index)
                notes.append("\(field.name) is no longer shown. Values already saved in it are kept, and come back if you add \(field.name) again.")
            } else if let note = existing(clause, in: self.plan) {
                notes.append(note)
            } else { left.append(clause) }
        }
        rest = left.count == clauses(wish).count ? wish : left.joined(separator: ", ")
    }

    private func field(_ name: some StringProtocol) -> Int? {
        let name = name.trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”‘’`")).lowercased()
        return plan.fields.firstIndex { $0.name.lowercased() == name }
    }

    private func rename(in clause: String) -> (Int, String)? {
        let patterns = [/\brename\s+(?:the\s+)?(.+?)(?:\s+(?:field|column))?\s+(?:to|as|into)\s+(.+)$/.ignoresCase(), /\bchange\s+the\s+(?:name|label)\s+of\s+(?:the\s+)?(.+?)(?:\s+(?:field|column))?\s+(?:to|into)\s+(.+)$/.ignoresCase()]
        var found = patterns.lazy.compactMap { clause.firstMatch(of: $0) }.first.map { (String($0.1), String($0.2)) }
        if found == nil, let call = clause.firstMatch(of: /\bcall\s+(?:the\s+)?(.+)$/.ignoresCase()) {
            // "call Applied on Date": only a known field shows where its name ends.
            let text = String(call.1)
            if let name = plan.fields.map(\.name).filter({ text.lowercased().hasPrefix($0.lowercased() + " ") }).max(by: { $0.count < $1.count }) { found = (name, String(text.dropFirst(name.count))) }
        }
        guard let found, let index = field(found.0) else { return nil }
        let name = found.1.trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”‘’`.!"))
        guard (1...30).contains(name.count), name.split(separator: " ").count <= 4, name != "id", field(name) == nil || field(name) == index else { return nil }
        return (index, name.prefix(1).uppercased() + name.dropFirst())
    }

    private func removal(in clause: String) -> Int? {
        guard plan.fields.count > 1, let found = clause.firstMatch(of: /\b(?:remove|delete|drop|hide)\s+(?:the\s+)?(.+?)(?:\s+(?:field|column))?[.!]?$/.ignoresCase()), let index = field(found.1) else { return nil }
        // The first field names an entry, so it can only be renamed.
        return index == 0 ? nil : index
    }
}

private func clauses(_ wish: String) -> [String] {
    wish.split(separator: /\s*(?:,\s*(?:and\s+|then\s+)?|;|\.\s+|\s+and\s+(?=(?:add|make|remove|rename|call|change|show|let|use|delete|hide|put|give)\b))\s*/.ignoresCase()).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
}

private let small: Set<String> = ["a", "an", "the", "it", "me", "my", "to", "with", "can", "could", "you", "please", "add", "make", "include", "want", "i", "need", "have", "let", "so", "that", "also", "some", "box", "bar", "field", "button", "option", "function", "feature", "look", "looks", "like", "more", "be", "should", "there", "give", "put", "in", "of", "for", "entries", "everything", "all", "them", "things", "style", "styled", "design", "feel", "and", "is", "able", "say", "would", "just", "something", "soemthing", "one"]

private func uses(_ clause: String, only words: Set<String>) -> Bool {
    let said = Set(clause.lowercased().split { !($0.isLetter || $0.isNumber) }.map(String.init))
    return !said.isDisjoint(with: words) && said.subtracting(small).isSubset(of: words)
}

/// Says where a feature is that the app has already. Nil for anything else.
private func existing(_ clause: String, in plan: TrackerPlan) -> String? {
    if uses(clause, only: ["apple", "coded", "ios", "mac", "macos", "iphone"]) { return appleNote }
    if uses(clause, only: ["quick", "easy", "fast", "access", "accessible", "use", "open"]) { return "That is how it is made: one page, no account and no installing. Say \"open my \(plan.title.lowercased())\" any time." }
    if uses(clause, only: ["search", "searching", "searchable", "find"]) { return "It already has a search box above the list: type any word, and only matching entries stay." }
    if uses(clause, only: ["edit", "editing", "change"]), !clause.lowercased().hasPrefix("change") { return "Every entry already has an Edit button." }
    if uses(clause, only: ["export", "csv", "download", "excel", "spreadsheet"]) { return "The Export button above the list already saves everything as a CSV file." }
    if uses(clause, only: ["filter", "filtering"]), plan.fields.contains(where: { $0.kind == .choice }) { return "The menu beside the search box already filters the list." }
    if uses(clause, only: ["save", "saved", "remember", "data", "store"]) { return "It already saves every entry in this browser by itself." }
    if plan.background == .automatic, uses(clause, only: ["dark", "mode"]), clause.lowercased().contains("mode") { return "It already turns dark when your Mac is in dark mode." }
    return nil
}

private let appleNote = "It already uses Apple's system font, colors and rounded cards, and follows light and dark mode."

func calculatorNotes(for wish: String) -> [String]? {
    let found = clauses(wish).map { clause -> String? in
        if uses(clause, only: ["apple", "coded", "ios", "mac", "macos"]) { return appleNote }
        if uses(clause, only: ["clear", "clears", "reset", "resets", "start", "over"]) { return "The Reset button already puts all numbers back to where they started." }
        return nil
    }
    return found.isEmpty || found.contains(nil) ? nil : found.compactMap(\.self)
}

/// Puts back fields that the model left out without being asked. One field that
/// was swapped for another of the same kind in the same place is a rename.
/// `dropped` are names just renamed or removed, which the model likes to add again.
func reconcile(new: TrackerPlan, old: TrackerPlan, dropped: [String] = []) -> (plan: TrackerPlan, renames: [[String]]) {
    var plan = new
    plan.fields.removeAll { field in dropped.contains { $0.lowercased() == field.name.lowercased() } && !old.fields.contains { $0.name.lowercased() == field.name.lowercased() } }
    func has(_ name: String, _ fields: [FieldPlan]) -> Bool { fields.contains { $0.name.lowercased() == name.lowercased() } }
    // Entries are saved under the exact name.
    for index in plan.fields.indices { if let same = old.fields.first(where: { $0.name.lowercased() == plan.fields[index].name.lowercased() }) { plan.fields[index].name = same.name } }
    let gone = old.fields.indices.filter { !has(old.fields[$0].name, plan.fields) }, added = plan.fields.indices.filter { !has(plan.fields[$0].name, old.fields) }
    if gone.count == 1, gone == added, old.fields.count == plan.fields.count, old.fields[gone[0]].kind == plan.fields[gone[0]].kind { return (plan, [[old.fields[gone[0]].name, plan.fields[gone[0]].name]]) }
    for index in gone { plan.fields.insert(old.fields[index], at: min(index, plan.fields.count)) }
    return (plan, [])
}
