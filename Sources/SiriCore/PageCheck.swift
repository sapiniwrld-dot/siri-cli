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

    /// What does not work, in words for the model. Nil when it could not be tried.
    public static func check(_ page: URL, isApp: Bool) async -> [String]? {
        NSApplication.shared.setActivationPolicy(.prohibited)
        guard let rules = await offlineRules() else { return nil }
        // For a page from a file, WebKit reports every mistake as just "Script error.".
        guard let text = try? String(contentsOf: page, encoding: .utf8) else { return nil }
        let lines = (try? JSONEncoder().encode(text.components(separatedBy: "\n"))).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        let checker = PageChecker(rules: rules, lines: lines)
        checker.view.loadHTMLString(text, baseURL: URL(string: "https://page.invalid/"))
        try? await Task.sleep(for: .milliseconds(100))
        for _ in 0..<100 where checker.view.isLoading { try? await Task.sleep(for: .milliseconds(50)) }
        try? await Task.sleep(for: .milliseconds(300))
        checker.loaded = true
        guard let found = try? await checker.view.callAsyncJavaScript(visitor, arguments: ["isApp": isApp], contentWorld: .page) as? [String] else { return nil }
        return (checker.reloads ? ["A form reloads the page, which loses the input. Call event.preventDefault() when it is submitted."] : []) + found
    }
}

/// For `--check-page`: prints the problems as JSON.
public func checkPageCommand(_ arguments: [String]) async -> Int32 {
    guard arguments.count == 2, let found = await PageChecker.check(URL(fileURLWithPath: arguments[1]), isApp: arguments[0] == "app"), let data = try? JSONEncoder().encode(found.map { String($0.prefix(300)) }) else { return 1 }
    FileHandle.standardOutput.write(data)
    return 0
}

/// Tries out a page outside the project, in a folder of its own, so that it can
/// see no other files. Nil when that was not possible.
public func tryOut(_ page: String, isApp: Bool) async -> [String]? {
    let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("siri-page-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("index.html")
    guard let program = Bundle.main.executableURL, (try? writePrivately(Data(page.utf8), to: file)) != nil else { return nil }
    let process = Process(), pipe = Pipe()
    process.executableURL = program
    process.arguments = ["--check-page", isApp ? "app" : "site", file.path]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return nil }
    let end = ContinuousClock.now + .seconds(45)
    while process.isRunning {
        if Task.isCancelled || ContinuousClock.now > end {
            kill(process.processIdentifier, SIGKILL)
            return Task.isCancelled ? nil : ["The page freezes: a loop in its code never ends."]
        }
        try? await Task.sleep(for: .milliseconds(50))
    }
    guard process.terminationStatus == 0, let data = try? pipe.fileHandleForReading.readToEnd() else { return nil }
    return try? JSONDecoder().decode([String].self, from: data)
}
