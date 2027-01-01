import AppKit
import WebKit

/// Runs before the page's own code: keeps its errors and answers its dialogs.
private let listener = """
window.__problems = [];
const line = n => { const l = n && (window.__lines || [])[n - 1]; return l ? ' in the line: ' + l.trim().slice(0, 120) : ''; };
window.addEventListener('error', e => window.__problems.push(e.message ? e.message + line(e.lineno) : 'a file could not be loaded: ' + ((e.target && (e.target.src || e.target.href)) || '')), true);
window.addEventListener('unhandledrejection', e => window.__problems.push(String(e.reason)));
window.alert = () => { window.__said = (window.__said || 0) + 1; }; window.confirm = () => true; window.prompt = () => 'Sample';
"""

/// Uses the page the way a person would: fills in the fields and presses every button.
private let visitor = """
const found = [], wait = ms => new Promise(r => setTimeout(r, ms));
const seen = e => { const r = e.getBoundingClientRect(); return r.width > 0 && r.height > 0 && getComputedStyle(e).visibility !== 'hidden'; };
const state = () => document.body.innerHTML + [...document.querySelectorAll('input,select,textarea')].map(e => e.value + e.checked).join() + (window.__said || 0) + JSON.stringify(localStorage) + document.body.className + document.documentElement.className + document.documentElement.getAttribute('style');
const errors = () => window.__problems.splice(0);
for (const e of new Set(errors())) found.push('When the page opens: ' + e);
if (document.body.innerText.trim().length < 15) found.push('The page is almost empty.');
function fill() {
  for (const e of document.querySelectorAll('input,select,textarea')) {
    if (!seen(e) || e.disabled || e.readOnly) continue;
    if (e.tagName === 'SELECT') { if (!e.value && e.options.length) e.selectedIndex = e.options.length - 1; }
    else if (!e.value) {
      const kinds = { number: String(Math.max(Number(e.min) || 5, Math.min(5, Number(e.max) || 5))), range: '5', date: '2027-01-15', 'datetime-local': '2027-01-15T10:00', month: '2027-01', time: '10:00', email: 'a@example.com', url: 'https://example.com', tel: '5550100', password: 'Sample1234' };
      if (['checkbox', 'radio', 'file', 'hidden', 'submit', 'button'].includes(e.type)) continue;
      e.value = kinds[e.type] || (/amount|price|cost|salary|qty|quantity|number|age|bill|percent/i.test(e.id + e.name + e.placeholder) ? '5' : 'Sample');
    } else continue;
    e.dispatchEvent(new Event('input', { bubbles: true })); e.dispatchEvent(new Event('change', { bubbles: true }));
  }
}
const label = e => (e.innerText || e.value || e.title || e.getAttribute('aria-label') || e.id || e.className || e.tagName).toString().trim().replace(/\\s+/g, ' ').slice(0, 40);
const buttons = () => [...document.querySelectorAll('button,input[type=submit],input[type=button],[onclick],[role=button]')].filter(e => seen(e) && !e.disabled && !('checked' in e.dataset));
const where = e => label(e) + '|' + (e.closest('li,td,tr') ? 'item' : '');
async function press(e) {
  fill(); await wait(20);
  const before = state(), name = label(e);
  e.click(); await wait(120);
  let bad = errors(), same = state() === before;
  if (same && !bad.length) { await wait(1000); bad = errors(); same = state() === before; }
  return { name, bad, same };
}
const done = new Set(), quiet = [];
for (let turn = 0; turn < 20; turn++) {
  const next = buttons().filter(e => !done.has(where(e))).sort((a, b) => /delete|remove|clear|reset/i.test(label(a)) - /delete|remove|clear|reset/i.test(label(b)))[0];
  if (!next) break;
  done.add(where(next));
  const key = where(next), r = await press(next);
  for (const b of new Set(r.bad)) found.push('Pressing "' + r.name + '": ' + b);
  if (r.same && !r.bad.length) quiet.push(key);
}
// "Reset" may have had nothing to do the first time.
for (const key of quiet) {
  const again = buttons().find(e => where(e) === key);
  if (!again) continue;
  if (/reset|clear/i.test(label(again))) {
    for (const e of document.querySelectorAll('input[type=number]')) {
      if (!seen(e) || e.disabled || e.readOnly) continue;
      const before = e.value;
      try { e.stepUp(); if (e.value === before) e.stepDown(); } catch {
        const n = Number(e.value), min = e.min === '' ? -Infinity : Number(e.min), max = e.max === '' ? Infinity : Number(e.max);
        const next = n + 1 <= max ? n + 1 : n - 1 >= min ? n - 1 : n;
        if (Number.isFinite(next)) e.value = String(next);
      }
      if (e.value !== before) { e.dispatchEvent(new Event('input', { bubbles: true })); e.dispatchEvent(new Event('change', { bubbles: true })); }
    }
  }
  const r = await press(again);
  if (r.same && !r.bad.length) found.push('Pressing "' + r.name + '" does nothing.');
}
const odd = document.body.innerText.match(/\\bNaN\\b|\\bundefined\\b|\\[object \\w+\\]/);
if (odd) found.push('The page shows "' + odd[0] + '" in place of a real value.');
if (isApp) {
  const blank = document.body.innerText.match(/\\[[A-Za-z][^\\]\\n]{2,40}\\]/);
  if (blank) found.push('The page shows the placeholder "' + blank[0] + '". Show real data from the script there.');
  if (!document.querySelector('button,canvas,[onclick],input[type=button],input[type=submit]') && !document.querySelector('input,select,textarea')) found.push('There is nothing to use: no fields and no buttons. This has to be a working app, not a text about one.');
}
const code = [...document.scripts].map(s => s.textContent).join('\\n');
for (const e of document.querySelectorAll('[id]')) {
  if (['DIV', 'UL', 'OL', 'TBODY', 'SECTION', 'MAIN'].includes(e.tagName) && !e.children.length && !e.textContent.trim() && code.includes(e.id) && !done.size) found.push('The part with the id "' + e.id + '" stays empty.');
}
if (!document.querySelector('button,input,a,canvas,svg,img,section,p,table')) found.push('The page has no content.');
return [...new Set(found)].slice(0, 8);
"""

/// Uses a tracker for what it is there for. Each step is one visit to the page;
/// between steps it is opened again, as after closing the browser.
private let trackerVisit = """
const found = [], wait = ms => new Promise(r => setTimeout(r, ms));
const plan = JSON.parse(document.getElementById('siri-plan').textContent).plan.tracker._0, form = document.getElementById('form');
const rows = () => [...document.querySelectorAll('#rows tr')], inputs = () => [...form.querySelectorAll('input,select,textarea')];
const shown = row => row ? [...row.cells].map(c => { const e = c.querySelector('select,input'); return e ? (e.type === 'checkbox' ? String(e.checked) : e.value) : c.textContent; }).join(' | ') : '';
const row = name => rows().find(r => r.cells[0].textContent === name);
const fire = e => { e.dispatchEvent(new Event('input', { bubbles: true })); e.dispatchEvent(new Event('change', { bubbles: true })); };
const button = (area, text) => [...(area || document).querySelectorAll('button')].find(b => b.textContent.startsWith(text));
const expect = (ok, text) => { if (!ok) found.push(text); };
const values = { number: '7', money: '7', date: '2027-01-15', link: 'https://example.com', note: 'Some note' };
async function add(name, choice) {
  plan.fields.forEach((f, i) => { const e = inputs()[i]; if (f.kind === 'choice') e.selectedIndex = Math.min(choice, e.options.length - 1); else if (f.kind === 'checkbox') e.checked = choice === 1; else e.value = i === 0 ? name : values[f.kind] || 'Word ' + i; });
  button(form, 'Add').click(); await wait(30);
}
async function search(text) { const e = document.getElementById('search'); e.value = text; fire(e); await wait(30); }
if (step === 'seed') { await add('Zebra old', 1); expect(row('Zebra old'), 'Adding an entry does not work.'); return found; }
if (step === 'kept') {
  expect(row('Zebra old'), 'An entry saved before the change is gone.');
  const all = shown(row('Zebra old'));
  for (const name of filled) { const i = plan.fields.findIndex(f => f.name === name); expect(i < 0 || !row('Zebra old') || shown(row('Zebra old')).split(' | ')[i], 'The saved value of "' + name + '" is gone after the change.'); }
  return found;
}
if (step === 'use') {
  expect(rows().length === 0, 'A new app starts with entries nobody made.');
  await add('Zebra one', 0); await add('Quokka two', 1);
  expect(rows().length === 2 && row('Zebra one') && row('Quokka two'), 'Adding an entry does not work.');
  await search('zebra'); expect(rows().length === 1 && row('Zebra one'), 'Searching does not find an entry.');
  await search('nothing like this'); expect(rows().length === 0, 'Searching shows entries that do not match.');
  await search('');
  const filter = document.getElementById('filter'), choice = plan.fields.findIndex(f => f.kind === 'choice');
  if (choice >= 0) {
    filter.value = plan.fields[choice].choices[1]; fire(filter); await wait(30);
    expect(rows().length === 1 && row('Quokka two'), 'The filter shows the wrong entries.');
    filter.value = ''; fire(filter); await wait(30);
    // One entry has the first choice, one the second. Each box counts its own, and adds up its money.
    const boxes = [...document.querySelectorAll('#tiles .tile')].slice(-plan.fields[choice].choices.length), money = plan.fields.some(f => f.kind === 'money');
    expect(boxes.slice(0, 2).every(b => { const text = b.querySelector('b').textContent; return /^1(?!\\d)/.test(text) && (!money || / · .*7/.test(text)); }), 'The box for a choice does not show how many entries it has' + (money ? ' and their sum.' : '.'));
  }
  const edit = button(row('Zebra one'), 'Edit');
  expect(edit, 'An entry has no Edit button.');
  if (edit) { edit.click(); await wait(30); inputs()[0].value = 'Yak three'; button(form, 'Save').click(); await wait(30); }
  expect(row('Yak three') && !row('Zebra one') && rows().length === 2, 'Editing an entry does not work.');
  return found;
}
if (step === 'again') {
  expect(rows().length === 2 && row('Yak three'), 'Entries are gone after the page is opened again.');
  const remove = button(row('Yak three'), 'Delete');
  expect(remove, 'An entry has no Delete button.');
  if (remove) { remove.click(); await wait(30); }
  expect(!row('Yak three') && row('Quokka two'), 'Deleting an entry does not work.');
  return found;
}
expect(rows().length === 1 && row('Quokka two'), 'A deleted entry comes back after the page is opened again.');
return found;
"""

/// Tries out a page in a separate process (`siri --check-page`), like the
/// pictures: no internet, nothing saved, and it can not freeze the chat.
@MainActor
public final class PageChecker: NSObject, WKNavigationDelegate {
    private let view: WKWebView
    private var loaded = false
    private var reloads = false

    private init(rules: WKContentRuleList, lines: String) {
        let settings = WKWebViewConfiguration()
        settings.websiteDataStore = .nonPersistent()
        settings.userContentController.add(rules)
        settings.userContentController.addUserScript(WKUserScript(source: "window.__lines = \(lines);\n" + listener, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        view = WKWebView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800), configuration: settings)
        super.init()
        view.navigationDelegate = self
    }

    public func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard loaded else { return .allow }
        // Leaving the page would end the test and, for the user, lose the input.
        if action.navigationType == .formSubmitted || action.navigationType == .formResubmitted { reloads = true }
        return action.navigationType == .linkActivated && action.request.url?.fragment != nil && action.request.url?.path == webView.url?.path ? .allow : .cancel
    }

    private func open(_ text: String) async {
        loaded = false
        // For a page from a file, WebKit reports every mistake as just "Script error.".
        view.loadHTMLString(text, baseURL: URL(string: "https://page.invalid/"))
        try? await Task.sleep(for: .milliseconds(100))
        for _ in 0..<100 where view.isLoading { try? await Task.sleep(for: .milliseconds(50)) }
        try? await Task.sleep(for: .milliseconds(200))
        loaded = true
    }

    private func run(_ script: String, _ values: [String: Any]) async -> [String]? {
        try? await view.callAsyncJavaScript(script, arguments: values, contentWorld: .page) as? [String]
    }

    /// What does not work, in words for the model. Nil when it could not be tried.
    /// `before` is the version that a changed tracker replaces: what was saved with
    /// it has to be there still.
    static func check(_ text: String, isApp: Bool, before: String? = nil) async -> [String]? {
        NSApplication.shared.setActivationPolicy(.prohibited)
        guard let rules = await offlineRules() else { return nil }
        func checker() -> PageChecker {
            PageChecker(rules: rules, lines: (try? JSONEncoder().encode(text.components(separatedBy: "\n"))).map { String(decoding: $0, as: UTF8.self) } ?? "[]")
        }
        let first = checker()
        await first.open(text)
        guard var found = await first.run(visitor, ["isApp": isApp]) else { return nil }
        if first.reloads { found.insert("A form reloads the page, which loses the input. Call event.preventDefault() when it is submitted.", at: 0) }
        guard let (plan, _, renames) = savedPlan(in: text), case .tracker = plan else { return found }
        // Each has a browser memory of its own.
        let user = checker()
        for step in ["use", "again", "end"] {
            await user.open(text)
            guard let more = await user.run(trackerVisit, ["step": step, "filled": []]) else { return found + ["The list can not be used."] }
            found += more
            if !more.isEmpty { return found }
        }
        guard let before, case .tracker(let old)? = savedPlan(in: before)?.plan else { return found }
        let owner = checker()
        await owner.open(before)
        guard await owner.run(trackerVisit, ["step": "seed", "filled": []]) == [] else { return found }
        await owner.open(text)
        // The names these fields have now.
        let names = old.fields.filter { $0.kind != .link }.map { field in renames.reduce(field.name) { $0 == $1[0] ? $1[1] : $0 } }
        return found + (await owner.run(trackerVisit, ["step": "kept", "filled": names]) ?? ["Saved entries could not be checked."])
    }
}

/// For `--check-page app|site FILE [OLD-FILE]`: prints the problems as JSON.
public func checkPageCommand(_ arguments: [String]) async -> Int32 {
    let pages = arguments.dropFirst().map { try? String(contentsOfFile: $0, encoding: .utf8) }
    guard (1...2).contains(pages.count), let page = pages[0], let found = await PageChecker.check(page, isApp: arguments[0] == "app", before: pages.count > 1 ? pages[1] : nil),
          let data = try? JSONEncoder().encode(found.map { String($0.prefix(300)) }) else { return 1 }
    FileHandle.standardOutput.write(data)
    return 0
}

/// Tries out a page outside the project, in a folder of its own, so that it can
/// see no other files. Nil when that was not possible.
public func tryOut(_ page: String, isApp: Bool, before: String? = nil) async -> [String]? {
    let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("siri-page-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("index.html")
    guard let program = Bundle.main.executableURL, (try? writePrivately(Data(page.utf8), to: file)) != nil else { return nil }
    var files = [file.path]
    if let before {
        let old = folder.appendingPathComponent("before.html")
        guard (try? writePrivately(Data(before.utf8), to: old)) != nil else { return nil }
        files.append(old.path)
    }
    let process = Process(), pipe = Pipe()
    process.executableURL = program
    process.arguments = ["--check-page", isApp ? "app" : "site"] + files
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return nil }
    let end = ContinuousClock.now + .seconds(30)
    while process.isRunning {
        if Task.isCancelled || ContinuousClock.now > end {
            kill(process.processIdentifier, SIGKILL)
            return Task.isCancelled ? nil : ["The page did not finish its test in 30 seconds. A loop in its code may never end."]
        }
        try? await Task.sleep(for: .milliseconds(50))
    }
    guard process.terminationStatus == 0, let data = try? pipe.fileHandleForReading.readToEnd() else { return nil }
    return try? JSONDecoder().decode([String].self, from: data)
}
