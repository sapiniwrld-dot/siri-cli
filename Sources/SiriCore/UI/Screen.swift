import Foundation
import Synchronization

private let savedTerminal = Mutex<termios?>(nil)
private let changedBackground = Mutex(false)

/// Puts the terminal back to normal. Runs on every exit, including signals.
private func restoreTerminal() {
    savedTerminal.withLock { saved in
        guard var settings = saved else { return }
        tcsetattr(STDIN_FILENO, TCSAFLUSH, &settings)
        if changedBackground.withLock({ $0 }) { FileHandle.standardOutput.write(Data(Background.restore.utf8)) }
        FileHandle.standardOutput.write(Data("\u{1B}[?1000l\u{1B}[?1006l\u{1B}[?2004l\u{1B}[?25h\u{1B}[0m\n\n\n".utf8))
        saved = nil
    }
}

/// The chat view: finished text scrolls up as normal terminal output, while
/// the message box at the bottom is redrawn in place.
public final class Screen: Sendable {
    public enum Event: Sendable { case message(String), interrupt, close }

    struct Question {
        var text: String
        var asked: ContinuousClock.Instant
        var answer: Bool?
        var selectedYes = false
        var navigated = false
    }

    struct State {
        var theme: Theme
        var editor = InputEditor()
        var decoder = KeyDecoder()
        var partial = ""            // the reply line still being written
        var activity: String?       // set while the model works
        var question: Question?
        var usage = ""
        var phase = 0.0
        var columns = 80, rows = 24
        var drawn: [Int] = []       // widths of the lines now in the bottom area
        var cursorRow = 0, cursorColumn = 0
        var lastKey = ContinuousClock.now - .seconds(10)
    }

    /// Typing must pause this long before a question accepts an answer.
    static let quietTime = Duration.milliseconds(500)

    private let state: Mutex<State>
    private let modes: ModeSwitch
    private let onEvent: @Sendable (Event) -> Void

    public init(modes: ModeSwitch, look: Settings.Look, background: Background? = nil, onEvent: @escaping @Sendable (Event) -> Void) {
        state = Mutex(State(theme: Theme(look: look, background: background)))
        self.modes = modes
        self.onEvent = onEvent
    }

    // MARK: Output

    public func start(subtitle: String) {
        var settings = termios()
        tcgetattr(STDIN_FILENO, &settings)
        savedTerminal.withLock { $0 = settings }
        atexit { restoreTerminal() }
        settings.c_lflag &= ~tcflag_t(ICANON | ECHO | ISIG | IEXTEN)
        settings.c_iflag &= ~tcflag_t(ICRNL | IXON)
        tcsetattr(STDIN_FILENO, TCSAFLUSH, &settings)
        state.withLock { state in
            measure(&state)
            paint(state.theme.background)
            // Scroll old content up, so the box starts at the bottom.
            emit("\u{1B}[?2004h" + String(repeating: "\n", count: state.rows))
            redraw(&state, adding: Self.header(state, subtitle: subtitle))
        }
        let thread = Thread { [self] in readKeys() }
        thread.start()
    }

    /// Nil gives the terminal its own colors back.
    private func paint(_ background: Background?) {
        if let background {
            changedBackground.withLock { $0 = true }
            emit(background.escape)
        } else if changedBackground.withLock({ let old = $0; $0 = false; return old }) {
            emit(Background.restore)
        }
    }

    /// Switches the colors of the text and the background.
    public func setLook(_ look: Settings.Look, background: Background?, subtitle: String) {
        state.withLock { state in
            state.theme = Theme(look: look, background: background)
            paint(background)
            redraw(&state, adding: Self.header(state, subtitle: subtitle))
        }
    }

    static func header(_ state: State, subtitle: String) -> [Line] {
        let theme = state.theme
        let name = theme.glow("siri", span: 8, bold: true) + theme.text("  unofficial", .dim)
        let labels = [Line.empty, .empty, name, theme.text(fit(subtitle, state.columns - 20), .dim), theme.text("/help for commands", .dim), .empty, .empty]
        return zip(theme.symbol(rows: 7), labels).map { theme.text("  ") + $0 + theme.text("  ") + $1 } + [.empty]
    }

    /// The numbered list of looks, each drawn in its own colors.
    public func looks() {
        add { current, _ in
            Settings.Look.allCases.enumerated().map { index, look in
                let theme = Theme(look: look, background: current.background)
                return theme.text("  \(index + 1)  ") + theme.glow("●●●●●●", span: 6) + theme.text("  \(look.title)")
            }
        }
    }

    /// Shows an image file, scaled to the window.
    public func picture(_ file: URL, title: String) {
        let columns = state.withLock { min(72, $0.columns - 8) }
        // Pages are 1200 by 800, and a character is about twice as high as wide.
        guard let colors = pixels(of: file, columns: columns, rows: columns / 3) else { return }
        add { theme, _ in
            let rows = theme.picture(colors)
            return rows.isEmpty ? [] : theme.box(rows, title: title, columns: columns + 4).map { theme.text("  ") + $0 }
        }
    }

    public func line(_ text: String = "", _ style: Style? = nil) {
        state.withLock { state in
            let theme = state.theme
            let rows = text.components(separatedBy: "\n").flatMap { wrap(sanitize($0), state.columns - 2) }
            redraw(&state, adding: rows.map { theme.text("  ") + theme.text($0, style) })
        }
    }

    func add(_ lines: @Sendable (Theme, Int) -> [Line]) {
        state.withLock { state in redraw(&state, adding: lines(state.theme, state.columns)) }
    }

    /// Adds a piece of the reply. Full rows move into the scrollback.
    public func stream(_ piece: String) {
        state.withLock { state in
            let theme = state.theme
            state.partial += sanitize(piece.replacingOccurrences(of: "\r\n", with: "\n").replacing("\t", with: "    "))
            var done: [Line] = []
            var parts = state.partial.components(separatedBy: "\n")
            let last = wrap(parts.removeLast(), state.columns - 2)
            for row in parts.flatMap({ wrap($0, state.columns - 2) }) + last.dropLast() { done.append(theme.text("  " + row)) }
            state.partial = last.last ?? ""
            redraw(&state, adding: done)
        }
    }

    public func endStream() {
        state.withLock { state in
            let theme = state.theme
            let rest = state.partial
            state.partial = ""
            redraw(&state, adding: rest.isEmpty ? [.empty] : [theme.text("  " + rest), .empty])
        }
    }

    public func setActivity(_ text: String?) {
        state.withLock { $0.activity = text; redraw(&$0) }
    }

    public func setUsage(_ text: String) {
        state.withLock { $0.usage = text; redraw(&$0) }
    }

    /// Blocks until the user answers. Cancelling the task counts as no.
    func ask(_ text: String) -> Bool {
        state.withLock { $0.question = Question(text: text, asked: .now); redraw(&$0); emit("\u{1B}[?1000h\u{1B}[?1006h") }
        while true {
            if Task.isCancelled || state.withLock({ $0.question?.answer != nil }) { break }
            usleep(20_000)
        }
        return state.withLock { state in
            let theme = state.theme
            let yes = state.question?.answer == true && !Task.isCancelled
            state.question = nil
            emit("\u{1B}[?1000l\u{1B}[?1006l")
            redraw(&state, adding: [theme.text("  " + (yes ? "✓ Approved" : "✗ Not approved"), .dim)])
            return yes
        }
    }

    // MARK: Drawing

    private func emit(_ text: String) {
        FileHandle.standardOutput.write(Data(text.utf8))
    }

    private func measure(_ state: inout State) {
        var size = winsize()
        guard ioctl(STDOUT_FILENO, TIOCGWINSZ, &size) == 0, size.ws_col > 0 else { return }
        // One column is left free, so lines never wrap by themselves.
        state.columns = max(20, Int(size.ws_col) - 1)
        state.rows = max(8, Int(size.ws_row))
    }

    private func redraw(_ state: inout State, adding finished: [Line] = []) {
        // After the window narrows, the terminal has wrapped the old lines.
        let real = state.columns + 1
        let above = state.drawn.prefix(state.cursorRow).reduce(0) { $0 + max(1, ($1 + real - 1) / real) } + state.cursorColumn / real
        var out = "\u{1B}[?2026h\u{1B}[?25l"
        if above > 0 { out += "\u{1B}[\(above)A" }
        out += "\r\u{1B}[J"
        for line in finished { out += line.ansi + "\n" }

        let area = Self.area(state, mode: modes.current)
        // Keep the box at the bottom when this area gets shorter.
        let missing = min(state.rows - 1, state.drawn.count - finished.count) - area.lines.count
        let lines = Array(repeating: Line.empty, count: max(0, missing)) + area.lines
        let cursorRow = area.row + max(0, missing)
        out += lines.map(\.ansi).joined(separator: "\n")
        if lines.count - 1 > cursorRow { out += "\u{1B}[\(lines.count - 1 - cursorRow)A" }
        out += "\r\u{1B}[\(area.column)C\u{1B}[?25h\u{1B}[?2026l"
        emit(out)
        state.drawn = lines.map(\.width)
        state.cursorRow = cursorRow
        state.cursorColumn = area.column
    }

    static func isArmed(_ question: Question, lastKey: ContinuousClock.Instant, now: ContinuousClock.Instant) -> Bool {
        question.navigated || now - max(question.asked, lastKey) >= quietTime
    }

    /// The bottom area: unfinished reply line, status, message box, footer.
    static func area(_ state: State, mode: Mode, now: ContinuousClock.Instant = .now) -> (lines: [Line], row: Int, column: Int) {
        let theme = state.theme
        let columns = state.columns
        var lines: [Line] = state.partial.isEmpty ? [] : [theme.text("  " + state.partial)]
        if let question = state.question {
            let armed = isArmed(question, lastKey: state.lastKey, now: now)
            lines.append(theme.text("  " + question.text, .bold) + theme.text(armed ? "  y / N" : "  …", armed ? .yellow : .dim))
            lines.append(theme.text("  " + (question.selectedYes ? "›" : " ") + " Yes     " + (question.selectedYes ? " " : "›") + " No", armed ? .yellow : .dim))
        } else if let activity = state.activity {
            let waves = theme.waves(columns: 12, time: state.phase * 8)
            lines.append(theme.text("  ") + waves[0])
            lines.append(theme.text("  ") + waves[1] + theme.text("  ")
                + theme.glow(fit(sanitize(activity), columns - 18), span: 40, phase: state.phase))
        } else {
            lines.append(.empty)
        }

        let inner = columns - 6
        let layout = state.editor.layout(inner)
        let visible = max(1, min(6, state.rows - 6))
        let first = max(0, layout.row - visible + 1)
        var rows = layout.rows[first..<min(layout.rows.count, first + visible)].map { theme.text($0) }
        if state.editor.characters.isEmpty { rows = [theme.text(fit(placeholder(mode), inner), .dim)] }
        let prompts = rows.enumerated().map { index, row in
            (index == 0 ? theme.glow("❯ ", span: columns, phase: state.phase, bold: true) : theme.text("  ")) + row
        }
        let cursorRow = lines.count + 1 + layout.row - first
        lines += theme.box(prompts, columns: columns, phase: state.phase)

        let left = theme.text("  ") + theme.orb(phase: state.phase, busy: false) + theme.text(" \(mode.title)", .bold)
        let hint = theme.text(" · Shift-Tab to switch", .dim)
        let right = theme.text(state.usage, .dim)
        var footer = left
        if footer.width + hint.width + right.width + 3 <= columns { footer = footer + hint }
        let gap = columns - 2 - footer.width - right.width
        if gap > 0 { footer = footer + theme.text(String(repeating: " ", count: gap)) + right }
        lines.append(footer)
        return (lines, cursorRow, 4 + layout.column)
    }

    private static func placeholder(_ mode: Mode) -> String {
        switch mode {
        case .plan: "Describe what to plan"
        case .manual: "Ask anything"
        case .edit: "Ask anything. File changes apply at once"
        case .auto: "Ask anything. File changes and tests run by themselves"
        }
    }

    // MARK: Keys

    private func readKeys() {
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            var descriptor = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, state.withLock { $0.activity != nil } ? 45 : 80)
            var events: [Event] = []
            if ready > 0 {
                let count = read(STDIN_FILENO, &chunk, chunk.count)
                if count <= 0 {
                    if count < 0, errno == EINTR { continue }
                    onEvent(.close)
                    return
                }
                state.withLock { state in
                    let keys = state.decoder.feed(chunk[..<count])
                    for key in keys { if let event = Self.apply(key, to: &state, modes: modes) { events.append(event) } }
                    if !keys.isEmpty { redraw(&state) }
                }
            } else {
                state.withLock { state in
                    let old = (state.columns, state.rows)
                    measure(&state)
                    let keys = state.decoder.flush()
                    for key in keys { if let event = Self.apply(key, to: &state, modes: modes) { events.append(event) } }
                    let busy = state.activity != nil || state.question != nil
                    if busy { state.phase += 0.0065 }
                    if busy || !keys.isEmpty || old != (state.columns, state.rows) { redraw(&state) }
                }
            }
            // Outside the lock: handlers may print or exit.
            events.forEach(onEvent)
        }
    }

    /// Applies one key. Kept free of drawing and input, so it can be tested.
    static func apply(_ key: Key, to state: inout State, modes: ModeSwitch, now: ContinuousClock.Instant = .now) -> Event? {
        defer { state.lastKey = now }
        if key == .interrupt { return interrupt(&state) }
        if key == .shiftTab { modes.cycle(); return nil }
        if var question = state.question {
            guard isArmed(question, lastKey: state.lastKey, now: now) else {
                // Still typing a message: these keys belong to it, not to the question.
                state.editor.handle(key)
                return nil
            }
            switch key {
            case .text("y"), .text("Y"): question.answer = true
            case .text("n"), .text("N"), .escape: question.answer = false
            case .enter: question.answer = question.selectedYes
            case .up, .left: question.selectedYes = true; question.navigated = true
            case .down, .right: question.selectedYes = false; question.navigated = true
            case .mouse(let x, let y):
                let area = Self.area(state, mode: modes.current, now: now)
                let row = state.rows - area.lines.count + (state.partial.isEmpty ? 2 : 3)
                guard y == row else { return nil }
                if (3...8).contains(x) { question.answer = true }
                else if (13...17).contains(x) { question.answer = false }
                else { return nil }
            default: return nil
            }
            state.question = question
            return nil
        }
        switch key {
        case .enter: return state.activity == nil ? state.editor.submit().map(Event.message) : nil
        case .escape: return state.activity == nil ? nil : .interrupt
        case .endOfInput: return state.activity == nil && state.editor.characters.isEmpty ? .close : nil
        default: state.editor.handle(key); return nil
        }
    }

    private static func interrupt(_ state: inout State) -> Event? {
        if state.activity == nil, !state.editor.characters.isEmpty {
            state.editor.set("")
            return nil
        }
        return state.activity == nil ? .close : .interrupt
    }
}

/// Shows tool activity and approvals in the chat view.
public struct ScreenApprover: UserInterface {
    let screen: Screen
    public init(screen: Screen) { self.screen = screen }

    public func note(_ text: String) {
        screen.add { theme, columns in [theme.text("  ◌ " + fit(sanitize(text), columns - 6), .dim)] }
        screen.setActivity(text)
    }

    public func output(_ text: String) {
        screen.add { theme, columns in
            let lines = text.split(whereSeparator: \.isNewline)
            let shown = lines.prefix(40).map { theme.text("  │ " + fit(sanitize(String($0)), columns - 6), .dim) }
            return shown + (lines.count > 40 ? [theme.text("  │ … \(lines.count - 40) more lines", .dim)] : [])
        }
    }

    public func show(_ title: String, preview: [PreviewLine]) {
        screen.add { theme, columns in
            let rows = preview.flatMap { line in
                wrap(sanitize(line.text.replacing("\t", with: "    ")), columns - 6).map { theme.text($0, line.style) }
            }
            return [.empty] + theme.box(rows, title: sanitize(title), columns: columns - 2).map { theme.text("  ") + $0 }
        }
    }

    public func approve(_ title: String, preview: [PreviewLine], question: String) -> Bool {
        show(title, preview: preview)
        return screen.ask(question)
    }
}
