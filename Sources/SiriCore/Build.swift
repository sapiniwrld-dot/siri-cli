import Foundation
import FoundationModels

/// What to build, when a message is an idea for a small app or page. The user
/// gives the idea; everything else is decided here.
public struct BuildIdea: Equatable, Sendable {
    /// The user's words.
    public var text: String
    /// A new folder for it, such as "job-tracker".
    public var folder: String
}

/// Things that can be a single web page.
private let buildable = #"(?:web ?)?(?:apps?|applications?)|dashboards?|web ?sites?|sites?|web ?pages?|landing pages?|home ?pages?|pages?|games?|trackers?|calculators?|planners?|timers?|stopwatch|portfolios?|quiz(?:zes)?|(?:to[ -]?do|shopping|packing|grocery|reading|wish) ?lists?|to-?dos?|clocks?|calendars?|galler(?:y|ies)|converters?|generators?|counters?|flash ?cards?|journals?|organi[sz]ers?|invoices?|menus?|resumes?|notes? app|something (?:to|that) (?:(?:keep|keeps) track of|track|plan|organi[sz]e|manage|count|calculate|convert)s?"#

/// Correct a single missing, extra, wrong or transposed letter in known page
/// words. Only used for routing; the original request is kept for the model.
func pageWords(_ text: String) -> String {
    let words = ["build", "create", "develop", "design", "dashboard", "website", "calculator", "tracker", "planner", "calendar", "portfolio", "generator", "converter"]
    func near(_ a: String, _ b: String) -> Bool {
        let x = Array(a), y = Array(b)
        guard abs(x.count - y.count) <= 1 else { return false }
        if x.count == y.count {
            let mismatch = x.indices.filter { x[$0] != y[$0] }
            if mismatch.count == 1 { return true }
            return mismatch.count == 2 && mismatch[1] == mismatch[0] + 1 && x[mismatch[0]] == y[mismatch[1]] && x[mismatch[1]] == y[mismatch[0]]
        }
        let longer = x.count > y.count ? x : y, shorter = x.count > y.count ? y : x
        var i = 0, j = 0, skipped = false
        while i < longer.count && j < shorter.count {
            if longer[i] == shorter[j] { i += 1; j += 1 }
            else if skipped { return false }
            else { skipped = true; i += 1 }
        }
        return true
    }
    var result = text.lowercased()
    for match in result.matches(of: /[a-z]+/).reversed() {
        let word = String(match.0)
        guard !words.contains(word), word.count >= 5 else { continue }
        let candidates = words.filter { near(word, $0) }
        if candidates.count == 1 { result.replaceSubrange(match.range, with: candidates[0]) }
    }
    return result.replacing(/\bmaking\b/, with: "make")
}

/// Nil when the message is about code that exists, asks a question, or wants
/// something that is not a page.
public func buildIdea(in message: String, inWebProject: Bool = false) -> BuildIdea? {
    let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
    let lower = pageWords(text)
    func has(_ pattern: String) -> Bool { lower.range(of: pattern, options: .regularExpression) != nil }
    guard text.count <= 2_000, !text.hasPrefix("/"),
          has(#"\b(?:build|make|creat\w*|develop|design|code|program|write|need|want|give me|let'?s (?:do|have)|set up|put together)\b(?:\W+\w+){0,10}?\W+(?:\#(buildable))\b"#),
          // Files, other languages, and work on what is there already.
          !has(#"\w\.(?!com\b|io\b|org\b|net\b)[a-z]{1,5}\b"#),
          !has(#"\b(?:python|swift(?:ui)?|rust|java|kotlin|golang|ruby|php|react|vue|django|flask|node|script|function|class|method|unit tests?|command[- ]line|cli|terminal|ios|android|native|api|backend|database schema)\b"#),
          !has(#"^(?:how|why|what|when|where|who|which|is|are|does|did|explain|tell me)\b"#),
          // "A tracker that opens the website" is new; "a plan for the app" is not.
          !has(#"\b(?:the|this|my|our|your|its) (?:existing |current )?(?:\#(buildable))\b"#) || has(#"\b(?:a|an|another|new|some)\s+(?:(?!the\b|this\b|my\b|our\b|your\b|for\b|to\b|of\b|that\b)\S+\s+){0,5}?(?:\#(buildable))\b"#),
          !has(#"\b(?:fix|rename|remove|delete|refactor)\b"#),
          !has(#"^(?:(?:please|can you|could you)\s+)*add\b|\b(?:want|need|like)\s+(?:you\s+)?to\s+add\b"#),
          // There, a page is a part of the site, in the site's own way.
          !inWebProject || !has(#"\b(?:pages?|sites?|websites?)\b"#)
    else { return nil }
    return BuildIdea(text: text, folder: folderName(for: lower))
}

private let fillers: Set<String> = [
    "a", "an", "the", "can", "cna", "could", "we", "you", "i", "me", "my", "us", "our", "please", "alright", "okay", "ok", "hey", "hi", "so", "now", "just", "some", "something", "new", "another",
    "build", "make", "create", "develop", "design", "code", "program", "write", "need", "want", "would", "like", "to", "give", "let", "lets", "do", "have", "set", "up", "for", "of", "with", "and", "that", "which", "simple", "small", "quick", "easy",
    "serverless", "severless", "go", "ahead", "it", "is", "nice", "cool", "modern", "beautiful", "clean", "little", "basic", "really", "very", "web", "app", "application", "website", "site", "page", "webpage", "s",
]

/// The two or three words that name the thing.
private func folderName(for text: String) -> String {
    let words = text.split { !$0.isASCII || !($0.isLetter || $0.isNumber) }.map(String.init)
    let end = words.firstIndex { ["with", "that", "which", "where", "so"].contains($0) && words.firstIndex(of: $0)! > 4 } ?? words.count
    let name = words[..<end].filter { !fillers.contains($0) }.prefix(3).joined(separator: "-")
    return name.isEmpty ? "my-app" : String(name.prefix(40))
}

/// Whether a message wants a change to the app that was just built.
public func changesBuild(_ message: String) -> Bool {
    let lower = message.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    func has(_ pattern: String) -> Bool { lower.range(of: pattern, options: .regularExpression) != nil }
    guard !lower.hasPrefix("/"), !has(#"\w\.[a-z]{1,5}\b"#), !has(#"\b(?:readme|project|repo|repository)\b"#),
          // "Should I use this?" wants an answer; "Can you add that?" wants a change.
          !lower.hasSuffix("?") || has(#"^(?:\w+ )?(?:can|could|would|will) (?:you|we|it)\b"#), !has(#"^(?:how|why|what|when|where|who|which|is|are|does|did|explain|tell me|thanks|thank you|hi|hello)\b"#),
          !has(#"\b(?:run|test|commit|push|review|undo|open)\b"#) else { return false }
    return has(#"\b(?:make|change|add|remove|delete|use|put|move|set|give|show|hide|turn|fix|replace|want|need|should|could|can|would|more|less|bigger|smaller|simpler|darker|lighter|instead|also|doesn'?t|does not|isn'?t|not working|broken|color|colour|font|button|style|look|looks)\b"#)
}

/// Whether a short message asks to open what was just built, such as "run it now".
public func opensBuild(_ message: String) -> Bool {
    let words = message.lowercased().replacing("’", with: "'").trimmingCharacters(in: CharacterSet(charactersIn: " .!?\n"))
    return words.wholeMatch(of: /(?:(?:ok|okay|alright|great|please|now|so|and|then|let's|lets|go ahead|can you|could you|let me|i want to)[, ]+)*(?:run|open|launch|start|show|see|try|view)(?: (?:it|me|this|that|(?:the|my) (?:app|application|page|website|site|game|dashboard|tracker|calculator|result)))*(?: (?:up|now|again|please|in (?:the|my) browser|for me|to me))*/) != nil
}

/// Whether a reply says that a file was changed. The model sometimes claims it
/// although every attempt failed.
public func claimsChange(_ reply: String) -> Bool {
    reply.contains(/\b(?:(?:has|have) been|(?:was|were|is|are) (?:now |successfully )?|I(?:'ve| have)?(?: now| successfully)? )\s*(?:successfully )?(?:rewritten|written|created|updated|changed|edited|modified|added|fixed|saved|replaced|renamed|implemented)\b/.ignoresCase())
}

/// Whether a reply says that something was run or opened.
public func claimsRun(_ reply: String) -> Bool {
    reply.contains(/\bI(?:'ve| have)?(?: now| just| successfully| also)? (?:ran|run|opened|launched|started|executed|tested|tried (?:running|opening|it))\b|\b(?:has been|have been|was|were|is now|it's now) (?:successfully )?(?:opened|launched|executed|running)\b|\b(?:and|so) it (?:opened|ran|started|worked)\b/.ignoresCase())
}

/// Writes, tries out and repairs a page, and keeps the version with the fewest
/// problems. `problems` is nil when the page could not be tried out.
nonisolated(nonsending) public func bestPage(tries: Int = 3, draft: nonisolated(nonsending) (_ current: String?, _ problems: [String]) async throws -> String, check: nonisolated(nonsending) (String) async -> [String]?) async throws -> (page: String, problems: [String]?) {
    var best: (page: String, problems: [String]?)?
    for attempt in 1...tries {
        do {
            let page = try await draft(best?.page, best?.problems ?? [])
            try Task.checkCancellation()
            guard let problems = await check(page) else { return best ?? (page, nil) }
            if best == nil || problems.count < best!.problems!.count { best = (page, problems) }
            if problems.isEmpty { break }
        } catch {
            // A failed repair still leaves the version before it.
            if Task.isCancelled || (attempt == tries && best == nil) { throw error }
        }
    }
    try Task.checkCancellation()
    return best!
}

private let lookNotes = """
The page already has a finished, beautiful style. Write no CSS and no style attributes. Tags that look good: header with h1 and p, main, section class="card", form, label around each input, select, button, table, ul and li. Classes: grid (cards side by side), row, badge, big (a large number), muted, danger (a red button).
Only if the user asks for a color or look, put one short <style> first, such as <style>:root{--accent:#ff2d55;--bg:#fff0f3}</style>. The variables are --accent, --bg, --card, --text, --muted, --line.
"""

let siteInstructions = """
You write websites for people and small businesses. You write only what goes inside <body>, as plain HTML: a header with h1 and a short p, then main with four to six section class="card". Reply with that and nothing else. No script and no forms.
\(lookNotes)
Write warm, specific, finished text, as a good copywriter would, with real examples of what is offered. Only for facts that nobody told you, such as an address, a phone number or opening hours, write the kind of fact in square brackets: [your address].
"""

let appInstructions = """
You build small web apps that really work. You write only what goes inside <body>: plain HTML, then one <script>. Reply with that and nothing else.
\(lookNotes)
First decide what a person needs to do with this app and which details matter. A job tracker, for example, needs the company, the role, a status that can be changed (applied, interview, offer, rejected), a date, and how many there are of each status. Then write all of it. The user types in the real data, so never write sample text, placeholders or square brackets in its place.
Build the main thing well and leave out extras: no refresh or save button when the page updates by itself, and no second form for editing.
A game or calculator keeps its state in variables and draws it after each move. Other apps keep their records in one list, save it with localStorage and draw it with one function. Buttons for a record are made inside that function, with the record in the call, as in this example for a reading list:

<header><h1>Reading list</h1><p class="muted">Books to read next.</p></header>
<main>
<form id="form"><label>Title<input id="title" required></label><button>Add</button></form>
<section class="card"><ul id="list"></ul></section>
</main>
<script>
let books = JSON.parse(localStorage.getItem('books') || '[]');
const list = document.getElementById('list');
function draw() {
  localStorage.setItem('books', JSON.stringify(books));
  list.innerHTML = books.length ? '' : '<li class="muted">No books yet. Add your first one.</li>';
  for (const book of books) {
    const row = document.createElement('li');
    row.append(book.title);
    const button = document.createElement('button');
    button.textContent = 'Delete'; button.className = 'danger';
    button.onclick = () => { books = books.filter(b => b !== book); draw(); };
    row.append(button); list.append(row);
  }
}
document.getElementById('form').onsubmit = event => {
  event.preventDefault();
  books.push({ title: document.getElementById('title').value });
  event.target.reset(); draw();
};
draw();
</script>
"""

/// The look of every built page: system font, soft cards, light and dark.
let pageStyle = """
<style id="siri-base">
:root{color-scheme:light dark;--bg:#f5f5f7;--card:#fff;--text:#1d1d1f;--muted:#6e6e73;--line:#d2d2d7;--accent:#0071e3;--red:#d70015;--soft:#e8e8ed}
@media(prefers-color-scheme:dark){:root{--bg:#000;--card:#1c1c1e;--text:#f5f5f7;--muted:#98989d;--line:#38383a;--accent:#2997ff;--red:#ff453a;--soft:#2c2c2e}}
*{box-sizing:border-box}
body{margin:0;background:var(--bg);color:var(--text);font:17px/1.47 -apple-system,BlinkMacSystemFont,"SF Pro Text","Helvetica Neue",Arial,sans-serif;-webkit-font-smoothing:antialiased}
header,main,footer{max-width:980px;margin:0 auto;padding:24px 22px}
header{padding-top:56px;padding-bottom:0}main{display:grid;gap:20px}footer{color:var(--muted);font-size:14px}
h1{font-size:44px;line-height:1.1;letter-spacing:-.02em;font-weight:700;margin:0 0 8px}h2{font-size:24px;letter-spacing:-.01em;margin:0 0 14px}h3{font-size:19px;margin:0 0 6px}p{margin:0 0 12px}
.card,main>form,main>table{background:var(--card);border-radius:18px;padding:24px;box-shadow:0 2px 12px rgba(0,0,0,.06)}
.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(200px,1fr));gap:16px}
body>:not(header,main,footer,script,style){max-width:936px;margin:20px auto}
.row,form{display:flex;flex-wrap:wrap;gap:12px;align-items:end}label{display:grid;gap:6px;font-size:14px;color:var(--muted);flex:1 1 160px}
input,select,textarea{font:inherit;color:var(--text);background:var(--bg);border:1px solid var(--line);border-radius:12px;padding:10px 14px;min-width:0;flex:1 1 160px}
input[type=checkbox],input[type=radio]{flex:none;width:20px;height:20px;accent-color:var(--accent)}input[type=color]{padding:4px;height:46px}
input:focus,select:focus,textarea:focus{outline:3px solid color-mix(in srgb,var(--accent) 35%,transparent);border-color:var(--accent)}
button{font:inherit;font-weight:500;color:#fff;background:var(--accent);border:0;border-radius:980px;padding:10px 20px;cursor:pointer;transition:transform .1s,filter .15s}button:hover{filter:brightness(1.08)}button:active{transform:scale(.97)}button:disabled{opacity:.4;cursor:default}
td button,li button{padding:6px 14px;font-size:14px}.danger{background:var(--red)}
table{width:100%;border-collapse:collapse}th{text-align:left;color:var(--muted);font-weight:500;font-size:14px}th,td{padding:12px 10px;border-bottom:1px solid var(--line)}tr:last-child td{border-bottom:0}
ul{list-style:none;margin:0;padding:0}li{display:flex;flex-wrap:wrap;gap:12px;align-items:center;justify-content:space-between;padding:12px 0;border-bottom:1px solid var(--line)}li:last-child{border-bottom:0}
.badge{display:inline-block;background:var(--soft);border-radius:980px;padding:4px 12px;font-size:14px}.big{font-size:40px;font-weight:700;letter-spacing:-.02em}.muted{color:var(--muted)}a{color:var(--accent);text-decoration:none}img{max-width:100%;border-radius:18px}
</style>
"""

/// What goes inside the body, from a reply or a saved page, without the text and
/// code marks around it. Nil when it is cut off or is no page.
func pageBody(in reply: String) -> String? {
    var text = reply
    if let start = text.firstRange(of: /<body[^>]*>/.ignoresCase()) {
        text = String(text[start.upperBound...])
        if let end = text.range(of: "</body>", options: [.caseInsensitive, .backwards]) { text = String(text[..<end.lowerBound]) }
    }
    guard let first = text.firstIndex(of: "<"), let last = text.lastIndex(of: ">"), first < last else { return nil }
    text = String(text[first...last])
    for tag in ["script", "main", "style"] where text.matches(of: try! Regex("(?i)<\(tag)\\b")).count != text.matches(of: try! Regex("(?i)</\(tag)>")).count { return nil }
    guard text.firstRange(of: /<(?:h1|main|section|div|canvas|form|p|svg)\b/.ignoresCase()) != nil else { return nil }
    return text
}

/// Takes out the styles the model wrote, for a page that should have the finished look.
func withoutStyles(_ body: String) -> String {
    body.replacing(/<style[^>]*>[\s\S]*?<\/style>\s*/.ignoresCase(), with: "")
}

/// Whether the user asked for a certain look.
func asksForLook(_ text: String) -> Bool {
    text.contains(/\b(?:colou?r\w*|dark|black|white|red|green|blue|pink|purple|orange|yellow|brown|gold|teal|gr[ae]y|pastel|neon|retro|theme|style|look|looks|background|font|bigger|smaller|larger)\b/.ignoresCase())
}

/// The title of a page built here.
public func pageTitle(_ page: String) -> String {
    let title = page.firstMatch(of: /<title>(.*?)<\/title>/).map { String($0.1).replacing("&lt;", with: "<").replacing("&amp;", with: "&") } ?? ""
    return title.isEmpty ? "My page" : title
}

/// A complete file around the body.
func wholePage(_ body: String, title: String? = nil) -> String {
    let heading = title.map { $0.replacing("&", with: "&amp;").replacing("<", with: "&lt;") } ?? body.firstMatch(of: /<h1[^>]*>([\s\S]*?)<\/h1>/.ignoresCase()).map { String($0.1).replacing(/<[^>]*>/, with: "").trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
    return """
    <!DOCTYPE html>
    <html lang="en">
    <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>\(heading.isEmpty ? "My page" : heading)</title>
    \(pageStyle)
    </head>
    <body>
    \(body)
    </body>
    </html>

    """
}

/// A website is there to be read, an app to be used.
public func isSite(_ idea: String) -> Bool {
    let idea = pageWords(idea)
    return idea.contains(/\b(?:web ?)?(?:sites?|pages?)\b|\b(?:portfolio|resume|menu)s?\b/.ignoresCase()) && !idea.contains(/\b(?:apps?|dashboard|tracker|calculator|game|planner|timer|list|quiz|generator|converter)s?\b/.ignoresCase())
}

extension Agent {
    /// Writes a page, or a new version of `current`. In its own session, so that
    /// the whole memory is free for it.
    public func writePage(_ idea: String, current: String? = nil, change: String? = nil, problems: [String] = []) async throws -> String {
        var message = "The user's idea: \(idea.prefix(1_500))"
        if let body = current.flatMap(pageBody) { message += "\n\nThe present page:\n\(body)" }
        if let change { message += "\n\nThe user now says: \(change.prefix(1_000))\nChange the page to fit, and keep everything else." }
        if !problems.isEmpty { message += "\n\nThe page was tried out, and these things are wrong:\n" + problems.prefix(5).map { "- \($0)" }.joined(separator: "\n") + "\nFind the cause of each and fix it. If a button is not needed, take it out." }
        message += current == nil ? "\n\nWrite the page now." : "\n\nReply with the whole new page."
        guard let body = pageBody(in: try await writeAlone(message, instructions: isSite(idea) ? siteInstructions : appInstructions, limit: 3_000)) else { throw ToolError("The page was not finished.") }
        return wholePage(asksForLook(idea + " " + (change ?? "")) ? body : withoutStyles(body))
    }
}

/// The tracker template has date fields, but no calendar view.
func missingTrackerFeatures(_ idea: String) -> [String] {
    idea.contains(/\bcalendars?\b/.ignoresCase()) ? ["I could not add a calendar view; this page uses a list instead."] : []
}

func trackerTitle(_ title: String, idea: String) -> String {
    missingTrackerFeatures(idea).isEmpty ? title : title.replacing(/\bcalendars?\b/.ignoresCase(), with: "List")
}

public struct BuiltPage: Sendable {
    public var page: String
    /// Nil when it could not be tried out.
    public var problems: [String]?
    /// The wish changed nothing in the plan.
    public var unchanged = false
    /// What to tell the user: what was there already, and what was not possible.
    public var notes: [String] = []
}

extension Agent {
    /// Turns an idea into a page that was tried out, or changes `current`.
    public func buildPage(_ idea: String, current: String? = nil, change: String? = nil, known: [String] = [], step: @escaping @Sendable (String) -> Void = { _ in }) async throws -> BuiltPage {
        let old = current.flatMap(savedPlan), kind = appKind(of: idea)
        if old != nil || (current == nil && (kind == .tracker || kind == .calculator)) {
            step("Planning the app")
            var best: BuiltPage?
            for _ in 1...3 {
                var plan: AppPlan, notes: [String] = old == nil && kind == .tracker ? missingTrackerFeatures(idea) : [], renames = old?.renames ?? []
                switch (old?.plan, change) {
                case (.tracker(let before)?, let wish?):
                    let done = TrackerChange(wish: wish, plan: before)
                    (plan, notes) = (.tracker(done.plan), done.notes)
                    renames += done.renames
                    if !done.rest.isEmpty, case .tracker(let new) = try await planApp(idea, current: plan, change: done.rest) {
                        let whole = reconcile(new: new, old: done.plan, dropped: before.fields.map(\.name).filter { name in !done.plan.fields.contains { $0.name == name } })
                        plan = .tracker(whole.plan)
                        renames += whole.renames
                        if whole.plan == done.plan { notes.append("I could not do this part: \(done.rest). I can add, rename and remove details, and change the choices, name and colors.") }
                    }
                case (.calculator?, let wish?) where calculatorNotes(for: wish) != nil:
                    (plan, notes) = (old!.plan, calculatorNotes(for: wish)!)
                default: plan = try await planApp(idea, current: old?.plan, change: change)
                }
                if old == nil, case .tracker(var tracker) = plan {
                    tracker.title = trackerTitle(tracker.title, idea: idea)
                    plan = .tracker(tracker)
                }
                if let old, plan == old.plan, let current { return BuiltPage(page: current, problems: [], unchanged: true, notes: notes) }
                // The entries stay with the id, so a changed app still has them.
                let text = SiriCore.page(for: plan, id: old?.id ?? String(UUID().uuidString.prefix(8)), renames: renames)
                step("Trying it out")
                let problems = await tryOut(text, isApp: true, before: current)
                try Task.checkCancellation()
                best = BuiltPage(page: text, problems: problems, notes: notes)
                if problems?.isEmpty ?? true { break }
            }
            return best!
        }
        let result = try await bestPage(tries: kind == .site ? 3 : 2, draft: { draft, problems in
            step(problems.isEmpty ? "Writing the page" : "Repairing the page")
            return try await writePage(idea, current: draft ?? current, change: change, problems: draft == nil ? known : problems)
        }, check: { page in
            step("Trying it out")
            return await tryOut(page, isApp: kind != .site)
        })
        return BuiltPage(page: result.page, problems: result.problems)
    }
}
