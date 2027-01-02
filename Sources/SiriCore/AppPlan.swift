import Foundation
import FoundationModels

// The on-device model understands ideas well, but the code it writes for a whole
// app rarely works. So it only fills in a plan, and the app's code is ready-made.

@Generable
public enum Accent: String, Codable, Sendable, CaseIterable { case blue, pink, purple, red, orange, yellow, green, teal, graphite }

@Generable
public enum Backdrop: String, Codable, Sendable { case automatic, light, dark }

@Generable
public enum FieldKind: String, Codable, Sendable { case text, number, money, date, choice, checkbox, link, note }

@Generable
public struct FieldPlan: Codable, Equatable, Sendable {
    @Guide(description: "A short label, such as Company")
    public var name: String
    public var kind: FieldKind
    @Guide(description: "Only for the kind choice: the options, in the order things usually happen", .maximumCount(7))
    public var choices: [String]
}

/// An app that keeps a list of things: jobs, tasks, expenses, books.
@Generable
public struct TrackerPlan: Codable, Equatable, Sendable {
    @Guide(description: "The app's name, two to four words")
    public var title: String
    @Guide(description: "One short friendly sentence about what it is for")
    public var subtitle: String
    @Guide(description: "What one entry is, in the singular, such as job, task, expense")
    public var item: String
    @Guide(description: "The details of one entry. The first one names it.", .minimumCount(2), .maximumCount(7))
    public var fields: [FieldPlan]
    public var accent: Accent
    public var background: Backdrop
}

@Generable
public struct InputPlan: Codable, Equatable, Sendable {
    @Guide(description: "A variable name in small letters without spaces, such as bill")
    public var name: String
    @Guide(description: "The label, such as Bill amount")
    public var label: String
    @Guide(description: "A sensible first value")
    public var value: Double
}

@Generable
public enum ResultKind: String, Codable, Sendable { case number, money, percent }

@Generable
public struct ResultPlan: Codable, Equatable, Sendable {
    @Guide(description: "The label, such as Total per person")
    public var label: String
    @Guide(description: "Arithmetic with the input names, such as bill * tip / 100")
    public var formula: String
    public var kind: ResultKind
}

@Generable
public struct CalculatorPlan: Codable, Equatable, Sendable {
    public var title: String
    public var subtitle: String
    @Guide(.minimumCount(1), .maximumCount(6))
    public var inputs: [InputPlan]
    @Guide(.minimumCount(1), .maximumCount(5))
    public var results: [ResultPlan]
    public var accent: Accent
    public var background: Backdrop
}

/// Saved inside the page, so that a later wish can change it.
public enum AppPlan: Codable, Equatable, Sendable {
    case tracker(TrackerPlan), calculator(CalculatorPlan)
}

public enum AppKind: Equatable, Sendable { case site, tracker, calculator, other }

public func appKind(of original: String) -> AppKind {
    let idea = pageWords(original)
    if isSite(idea) { return .site }
    if idea.contains(/\b(?:calculators?|converters?|calculate|convert)\b/.ignoresCase()) { return .calculator }
    if idea.contains(/\b(?:games?|quiz(?:zes)?|timers?|stopwatch|clocks?|generators?|counters?|flash ?cards?|drawing|paint|music|player|chess|snake|tetris)\b/.ignoresCase()) { return .other }
    return .tracker
}

/// A request for both needs entries for both, even when the model plans only
/// one kind. Put the kind first among choices so the existing filter uses it.
func tasksAndGoals(_ original: TrackerPlan, idea: String) -> TrackerPlan {
    guard idea.contains(/\btasks?\b/.ignoresCase()), idea.contains(/\bgoals?\b/.ignoresCase()) else { return original }
    var plan = original
    plan.item = "item"
    if let first = plan.fields.first, first.kind == .text,
       first.name.wholeMatch(of: /(?:task|goal)(?: name)?/.ignoresCase()) != nil {
        plan.fields[0].name = "Name"
    }
    if let index = plan.fields.firstIndex(where: { $0.kind == .choice && Set($0.choices.map { $0.lowercased() }).isSuperset(of: ["task", "goal"]) }) {
        let field = plan.fields.remove(at: index)
        plan.fields.insert(field, at: min(1, plan.fields.count))
    } else {
        let names = Set(plan.fields.map { $0.name.lowercased() })
        let name = ["Type", "Kind", "Item type"].first { !names.contains($0.lowercased()) } ?? "Task or goal"
        plan.fields.insert(FieldPlan(name: name, kind: .choice, choices: ["Task", "Goal"]), at: min(1, plan.fields.count))
    }
    return plan
}

// MARK: - Making a plan usable

extension TrackerPlan {
    /// Repairs what the model got slightly wrong. Nil when nothing useful is left.
    var checked: TrackerPlan? {
        var plan = self, names = Set<String>()
        func clean(_ text: String, _ limit: Int) -> String { String(text.replacing("\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit)) }
        plan.fields = fields.compactMap { field in
            var field = field
            field.name = clean(field.name, 30)
            guard !field.name.isEmpty, names.insert(field.name.lowercased()).inserted else { return nil }
            var seen = Set<String>()
            field.choices = field.kind == .choice ? field.choices.map { clean($0, 30) }.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted } : []
            if field.kind == .choice, field.choices.count < 2 { (field.kind, field.choices) = (.text, []) }
            return field
        }
        guard !plan.fields.isEmpty else { return nil }
        // The name of an entry has to be something one can type.
        if let first = plan.fields.firstIndex(where: { $0.kind == .text }) { plan.fields.insert(plan.fields.remove(at: first), at: 0) }
        else { plan.fields.insert(FieldPlan(name: "Name", kind: .text, choices: []), at: 0) }
        plan.item = clean(item, 24).lowercased()
        if plan.item.isEmpty { plan.item = "entry" }
        (plan.title, plan.subtitle) = (clean(title, 50), clean(subtitle, 120))
        if plan.title.isEmpty { plan.title = "My list" }
        return plan
    }
}

extension CalculatorPlan {
    /// Formulas become code, so they may hold only numbers, the input names and arithmetic.
    var checked: CalculatorPlan? {
        var plan = self, names = Set<String>()
        plan.inputs = inputs.filter { $0.name.wholeMatch(of: /[A-Za-z][A-Za-z0-9_]{0,29}/) != nil && !$0.name.hasPrefix("__") && $0.value.isFinite && names.insert($0.name).inserted }
        plan.results = results.filter { isArithmetic($0.formula, names: names) }
        guard !plan.inputs.isEmpty, !plan.results.isEmpty, plan.results.count == results.count else { return nil }
        if plan.title.isEmpty { plan.title = "Calculator" }
        return plan
    }
}

private let mathNames: Set<String> = ["round", "floor", "ceil", "sqrt", "pow", "min", "max", "abs"]

func isArithmetic(_ formula: String, names: Set<String>) -> Bool {
    guard (1...200).contains(formula.count), formula.wholeMatch(of: /[A-Za-z0-9_+\-*\/%().,\s]+/) != nil, !formula.contains("//"), !formula.contains("/*") else { return false }
    let rest = formula.replacing(/\bMath\.(\w+)/) { mathNames.contains(String($0.1)) ? " " : " ?" }
    let parts = rest.matches(of: /[A-Za-z_]\w*|\d+(?:\.\d+)?/).map { String($0.0) }
    // A dot that belongs to no number would reach into an object.
    guard !rest.contains("?"), !rest.replacing(/[A-Za-z_]\w*|\d+(?:\.\d+)?/, with: " ").contains(".") else { return false }
    let words = parts.filter { !$0.first!.isNumber }
    return !words.isEmpty && words.allSatisfy(names.contains) && formula.filter { $0 == "(" }.count == formula.filter { $0 == ")" }.count
}

// MARK: - The page

public func page(for plan: AppPlan, id: String, currency: String = Locale.current.currency?.identifier ?? "USD", renames: [[String]] = []) -> String {
    let (title, accent, background) = switch plan {
    case .tracker(let plan): (plan.title, plan.accent, plan.background)
    case .calculator(let plan): (plan.title, plan.accent, plan.background)
    }
    struct Saved: Codable { var id: String, currency: String, renames: [[String]], plan: AppPlan }
    let coder = JSONEncoder()
    coder.outputFormatting = .sortedKeys
    // "<" could end the script early.
    let data = String(decoding: (try? coder.encode(Saved(id: id, currency: currency, renames: renames, plan: plan))) ?? Data(), as: UTF8.self).replacing("<", with: "\\u003c")
    let body: String
    switch plan { case .tracker: body = trackerBody; case .calculator: body = calculatorBody }
    return wholePage("<script type=\"application/json\" id=\"siri-plan\">\(data)</script>\n\(colors(accent, background))\n\(body)", title: title)
}

/// The plan inside a page that was built from one.
public func savedPlan(in page: String) -> (plan: AppPlan, id: String, renames: [[String]])? {
    struct Saved: Codable { var id: String, renames: [[String]]?, plan: AppPlan }
    guard let found = page.firstMatch(of: /<script type="application\/json" id="siri-plan">(.*?)<\/script>/), let saved = try? JSONDecoder().decode(Saved.self, from: Data(found.1.utf8)) else { return nil }
    return (saved.plan, saved.id, saved.renames ?? [])
}

private func colors(_ accent: Accent, _ background: Backdrop) -> String {
    let pair = switch accent {
    case .blue: ("#0071e3", "#0a84ff"); case .pink: ("#d6246e", "#ff5c9a"); case .purple: ("#8944ab", "#bf5af2")
    case .red: ("#d70015", "#ff453a"); case .orange: ("#c04c00", "#ff9f0a"); case .yellow: ("#8a6a00", "#ffd60a")
    case .green: ("#1d7d35", "#30d158"); case .teal: ("#00757f", "#40c8e0"); case .graphite: ("#515154", "#aeaeb2")
    }
    let light = "--bg:#f5f5f7;--card:#fff;--text:#1d1d1f;--muted:#6e6e73;--line:#d2d2d7;--soft:#e8e8ed;--on:#fff;--accent:\(pair.0)", dark = "--bg:#000;--card:#1c1c1e;--text:#f5f5f7;--muted:#98989d;--line:#38383a;--soft:#2c2c2e;--on:#000;--accent:\(pair.1)"
    let rules = switch background {
    case .automatic: ":root{\(light)}@media(prefers-color-scheme:dark){:root{\(dark)}}"
    case .light: ":root{color-scheme:light;\(light)}"
    case .dark: ":root{color-scheme:dark;\(dark)}"
    }
    return "<style>\(rules)button{color:var(--on)}button.plain{background:var(--soft);color:var(--text)}button.danger{background:none;color:var(--red)}.tiles{display:grid;grid-template-columns:repeat(auto-fit,minmax(130px,1fr));gap:12px}.tile{background:var(--card);border-radius:18px;padding:16px 20px;box-shadow:0 2px 12px rgba(0,0,0,.06)}.tile b{display:block;font-size:30px;letter-spacing:-.02em}.tile.both b{font-size:22px;line-height:36px}.tile span{color:var(--muted);font-size:14px}.scroll{overflow-x:auto}td select{padding:6px 10px;font-size:15px}td:last-child{white-space:nowrap;text-align:right}header{display:block}[hidden]{display:none!important}label.check{display:flex;align-items:center;gap:10px;flex:0 1 auto;padding:10px 0}textarea{min-height:46px}.done{opacity:.55}</style>"
}

private let trackerBody = #"""
<header><h1 id="title"></h1><p class="muted" id="subtitle"></p></header>
<main>
<section class="tiles" id="tiles"></section>
<form id="form" autocomplete="off"></form>
<section class="card">
<div class="row"><input id="search" type="search" placeholder="Search" aria-label="Search"><select id="filter" aria-label="Filter" hidden></select><button class="plain" id="export" type="button" data-checked>Export</button></div>
<div class="scroll"><table><thead id="head"></thead><tbody id="rows"></tbody></table></div>
<p class="muted" id="empty" style="margin:20px 0 4px"></p>
</section>
</main>
<script>
const saved = JSON.parse(document.getElementById('siri-plan').textContent), plan = saved.plan.tracker._0, fields = plan.fields;
const $ = id => document.getElementById(id), store = 'siri-' + saved.id;
const make = (tag, text, props) => Object.assign(document.createElement(tag), text == null ? {} : { textContent: text }, props || {});
const money = value => new Intl.NumberFormat(undefined, { style: 'currency', currency: saved.currency }).format(value);
const many = count => count + ' ' + plan.item + (count === 1 ? '' : 's');
let entries = [], editing = null;
try { entries = JSON.parse(localStorage.getItem(store)) || []; } catch { entries = []; }
// Fields renamed since an entry was saved.
for (const [from, to] of saved.renames || []) for (const entry of entries) if (from in entry && !(to in entry)) { entry[to] = entry[from]; delete entry[from]; }
if ((saved.renames || []).length && entries.length) localStorage.setItem(store, JSON.stringify(entries));
const status = fields.find(f => f.kind === 'choice'), sums = fields.filter(f => f.kind === 'money' || f.kind === 'number').slice(0, 1), tick = fields.find(f => f.kind === 'checkbox');
$('title').textContent = plan.title; $('subtitle').textContent = plan.subtitle;

const inputs = fields.map((field, index) => {
  const label = make('label', field.name), kinds = { text: 'text', number: 'number', money: 'number', date: 'date', checkbox: 'checkbox', link: 'url' };
  const input = field.kind === 'choice' ? make('select') : field.kind === 'note' ? make('textarea') : make('input', null, { type: kinds[field.kind] });
  if (field.kind === 'choice') for (const choice of field.choices) input.append(make('option', choice));
  if (field.kind === 'money' || field.kind === 'number') input.step = 'any';
  if (field.kind === 'link') input.placeholder = 'https://';
  if (index === 0) input.required = true;
  if (field.kind === 'checkbox') { label.className = 'check'; label.prepend(input); } else label.append(input);
  $('form').append(label);
  return input;
});
const add = make('button', 'Add ' + plan.item), stop = make('button', 'Cancel', { type: 'button', className: 'plain', hidden: true });
$('form').append(add, stop);
const clear = () => { editing = null; $('form').reset(); add.textContent = 'Add ' + plan.item; stop.hidden = true; };
stop.onclick = clear;
$('form').onsubmit = event => {
  event.preventDefault();
  const entry = editing || { id: Date.now() + '-' + Math.random().toString(36).slice(2, 8) };
  fields.forEach((field, i) => { if (field.kind === 'checkbox') entry[field.name] = inputs[i].checked;
    // A value this kind of field can not show stays, unless a new one is typed.
    else if (!(editing && !inputs[i].value && inputs[i].dataset.kept)) entry[field.name] = inputs[i].value.trim(); });
  if (!editing) entries.unshift(entry);
  clear(); save(); inputs[0].focus();
};
if (status) {
  $('filter').hidden = false;
  $('filter').append(make('option', 'All', { value: '' }), ...status.choices.map(c => make('option', c)));
}
$('search').oninput = $('filter').onchange = draw;

function save() { localStorage.setItem(store, JSON.stringify(entries)); draw(); }
function tile(value, text, both) { const box = make('div', null, { className: both ? 'tile both' : 'tile' }); box.append(make('b', value), make('span', text)); $('tiles').append(box); }
function show(field, entry) {
  const value = entry[field.name], cell = make('td');
  if (field.kind === 'choice') {
    const select = make('select', null, { ariaLabel: field.name });
    for (const choice of new Set([...field.choices, ...(value ? [value] : [])])) select.append(make('option', choice));
    select.value = value || field.choices[0];
    select.onchange = () => { entry[field.name] = select.value; save(); };
    cell.append(select);
  } else if (field.kind === 'checkbox') {
    const box = make('input', null, { type: 'checkbox', checked: !!value, ariaLabel: field.name });
    box.onchange = () => { entry[field.name] = box.checked; save(); };
    cell.append(box);
  } else if (!value) cell.textContent = '';
  else if (field.kind === 'money' && Number.isFinite(Number(value))) cell.textContent = money(Number(value));
  else if (field.kind === 'date' && /^\d{4}-\d\d-\d\d$/.test(value)) cell.textContent = new Date(value + 'T12:00').toLocaleDateString();
  else if (field.kind === 'link' && /^https?:\/\//i.test(value)) cell.append(make('a', 'Open', { href: value, target: '_blank', rel: 'noopener' }));
  else cell.textContent = value;
  return cell;
}
function draw() {
  $('tiles').replaceChildren();
  tile(entries.length, entries.length === 1 ? plan.item : plan.item + 's');
  if (tick) tile(entries.filter(e => e[tick.name]).length, tick.name.toLowerCase());
  for (const sum of sums) { const total = entries.reduce((all, e) => all + (Number(e[sum.name]) || 0), 0); tile(sum.kind === 'money' ? money(total) : total.toLocaleString(), 'total ' + sum.name.toLowerCase()); }
  if (status) for (const choice of status.choices) {
    const same = entries.filter(e => e[status.name] === choice), sum = sums.find(s => s.kind === 'money');
    // Jobs are counted and expenses are added up, so both are shown.
    tile(sum ? same.length + ' · ' + money(same.reduce((all, e) => all + (Number(e[sum.name]) || 0), 0)) : same.length, choice, !!sum);
  }
  const words = $('search').value.toLowerCase().split(/\s+/).filter(Boolean);
  const found = entries.filter(e => (!$('filter').value || e[status.name] === $('filter').value) && words.every(w => fields.some(f => String(e[f.name] ?? '').toLowerCase().includes(w))));
  const head = make('tr');
  head.append(...fields.map(f => make('th', f.name)), make('th'));
  $('head').replaceChildren(...(found.length ? [head] : []));
  $('rows').replaceChildren(...found.map(entry => {
    const row = make('tr', null, { className: tick && entry[tick.name] ? 'done' : '' }), last = make('td');
    const edit = make('button', 'Edit', { type: 'button', className: 'plain' }), remove = make('button', 'Delete', { type: 'button', className: 'danger' });
    edit.onclick = () => {
      editing = entry;
      fields.forEach((field, i) => { if (field.kind === 'checkbox') inputs[i].checked = !!entry[field.name]; else { const value = entry[field.name] ?? ''; inputs[i].value = value; if (value && !inputs[i].value) inputs[i].dataset.kept = '1'; else delete inputs[i].dataset.kept; } });
      add.textContent = 'Save changes'; stop.hidden = false;
      $('form').scrollIntoView({ behavior: 'smooth', block: 'center' }); inputs[0].focus();
    };
    remove.onclick = () => { if (!confirm('Delete "' + entry[fields[0].name] + '"?')) return; entries = entries.filter(e => e !== entry); if (editing === entry) clear(); save(); };
    last.append(edit, ' ', remove);
    row.append(...fields.map(f => show(f, entry)), last);
    return row;
  }));
  $('empty').textContent = found.length ? '' : entries.length ? 'Nothing matches.' : 'No ' + plan.item + 's yet. Add your first one above.';
}
$('export').onclick = () => {
  // A leading = + - @ would run as a formula in a spreadsheet.
  const quote = v => { const text = String(v ?? ''); return '"' + (/^[=+@\t\r]|^-(?!\d)/.test(text) ? "'" : '') + text.replace(/"/g, '""') + '"'; };
  const text = [fields.map(f => quote(f.name)), ...entries.map(e => fields.map(f => quote(e[f.name])))].map(r => r.join(',')).join('\r\n');
  const link = make('a', null, { href: URL.createObjectURL(new Blob(['\ufeff' + text], { type: 'text/csv' })), download: plan.title + '.csv' });
  link.click();
};
draw();
</script>
"""#

private let calculatorBody = #"""
<header><h1 id="title"></h1><p class="muted" id="subtitle"></p></header>
<main><form id="form"></form><section class="tiles" id="results"></section></main>
<script>
const saved = JSON.parse(document.getElementById('siri-plan').textContent), plan = saved.plan.calculator._0;
const $ = id => document.getElementById(id), make = (tag, text, props) => Object.assign(document.createElement(tag), text == null ? {} : { textContent: text }, props || {});
$('title').textContent = plan.title; $('subtitle').textContent = plan.subtitle;
const inputs = plan.inputs.map(item => {
  const label = make('label', item.label), input = make('input', null, { type: 'number', step: 'any', value: item.value, inputMode: 'decimal' });
  label.append(input); $('form').append(label); input.oninput = draw;
  return input;
});
const reset = make('button', 'Reset', { type: 'button', className: 'plain' });
reset.onclick = () => { inputs.forEach((input, i) => { input.value = plan.inputs[i].value; }); draw(); };
$('form').append(reset);
$('form').onsubmit = event => event.preventDefault();
// The formulas were checked when this page was made: numbers, names and arithmetic only.
const rules = plan.results.map(r => new Function(...plan.inputs.map(i => i.name), 'return (' + r.formula + ')'));
function draw() {
  const values = inputs.map(i => Number(i.value) || 0);
  $('results').replaceChildren(...plan.results.map((r, i) => {
    const value = rules[i](...values), box = make('div', null, { className: 'tile' });
    const text = !Number.isFinite(value) ? '–' : r.kind === 'money' ? new Intl.NumberFormat(undefined, { style: 'currency', currency: saved.currency }).format(value) : value.toLocaleString(undefined, { maximumFractionDigits: 2 }) + (r.kind === 'percent' ? ' %' : '');
    box.append(make('b', text), make('span', r.label));
    return box;
  }));
}
draw();
</script>
"""#

// MARK: - Asking the model

let trackerInstructions = """
You plan small apps that keep a list. The user gives an idea; you decide which details one entry needs, as an experienced designer would. Use four to six fields when the idea allows it, and the right kind for each: money for amounts, date for days, choice when there are a few fixed options, checkbox for done or not, link for web addresses, note for longer text.
Example, a job tracker: item job; fields Company (text), Role (text), Status (choice: Applied, Interview, Offer, Rejected), Applied on (date), Link (link), Notes (note).
Example, a to-do list: item task; fields Task (text), Done (checkbox), Priority (choice: Low, Medium, High), Due (date).
Accent blue and background automatic, unless the user names a color or look.
"""

let calculatorInstructions = """
You plan calculators. The user gives an idea; you choose the inputs and the results a person wants. Each formula uses only the input names, numbers, + - * / ( ) and Math.round, Math.floor, Math.ceil, Math.sqrt, Math.pow, Math.min, Math.max.
Example, a tip calculator: inputs bill (Bill, 50), tip (Tip in percent, 15), people (People, 2); results Tip = bill * tip / 100, Total = bill * (1 + tip / 100), Per person = bill * (1 + tip / 100) / people, all money.
Accent blue and background automatic, unless the user names a color or look.
"""

extension Agent {
    /// The plan for an idea, or `current` changed as the user wishes.
    public func planApp(_ idea: String, current: AppPlan? = nil, change: String? = nil) async throws -> AppPlan {
        var message = "The idea: \(idea.prefix(1_500))"
        if let change { message += "\n\nThe user now says: \(change.prefix(1_000))\nGive the whole new plan. Change only what the user asks for, and repeat everything else exactly." }
        func known(_ plan: some Encodable) -> String { (try? JSONEncoder().encode(plan)).map { "\n\nThe present plan: " + String(decoding: $0, as: UTF8.self) } ?? "" }
        for _ in 1...3 {
            if case .calculator(let plan)? = current {
                if let plan = try await writePlan(CalculatorPlan.self, message + known(plan), calculatorInstructions).checked { return .calculator(plan) }
            } else if current == nil, appKind(of: idea) == .calculator {
                if let plan = try await writePlan(CalculatorPlan.self, message, calculatorInstructions).checked { return .calculator(plan) }
            } else {
                var text = message
                if case .tracker(let plan)? = current { text += known(plan) }
                if let plan = try await writePlan(TrackerPlan.self, text, trackerInstructions).checked { return .tracker(current == nil ? tasksAndGoals(plan, idea: idea) : plan) }
            }
        }
        throw ToolError("No usable plan came out of this idea.")
    }
}
