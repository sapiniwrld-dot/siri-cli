import Testing
@testable import SiriCore

private let start = ContinuousClock.now
private func modes() -> ModeSwitch { ModeSwitch(root: "/Users/me/app", home: "/Users/me") }
private func press(_ keys: [Key], _ state: inout Screen.State, at time: Duration = .seconds(5), _ modes: ModeSwitch = modes()) -> [Screen.Event] {
    keys.compactMap { Screen.apply($0, to: &state, modes: modes, now: start + time) }
}

@Test func typingWhenAQuestionAppearsDoesNotAnswerIt() {
    var state = Screen.State(theme: Theme(color: .none))
    state.activity = "Thinking"
    state.question = .init(text: "Run?", asked: start, answer: nil)
    // A burst of typing that starts right after the question appears.
    for (index, letter) in ["y", "e", "s"].enumerated() { _ = press([.text(letter)], &state, at: .milliseconds(100 + index * 300)) }
    _ = press([.enter], &state, at: .milliseconds(900))
    #expect(state.question?.answer == nil)
    #expect(state.editor.text == "yes")
    // After a pause, y is an answer.
    _ = press([.text("y")], &state, at: .milliseconds(1500))
    #expect(state.question?.answer == true)
    #expect(state.editor.text == "yes")
}

@Test(arguments: [Key.enter, .escape, .text("n")]) func otherAnswersMeanNo(key: Key) {
    var state = Screen.State(theme: Theme(color: .none))
    state.question = .init(text: "Run?", asked: start, answer: nil)
    _ = press([key], &state)
    #expect(state.question?.answer == false)
}

@Test func pasteCannotAnswerAQuestion() {
    var state = Screen.State(theme: Theme(color: .none))
    state.question = .init(text: "Run?", asked: start, answer: nil)
    _ = press([.paste("y")], &state)
    #expect(state.question?.answer == nil)
}

@Test func enterWaitsWhileTheModelWorks() {
    var state = Screen.State(theme: Theme(color: .none))
    state.activity = "Thinking"
    #expect(press([.text("hi"), .enter], &state).isEmpty)
    #expect(state.editor.text == "hi")
    state.activity = nil
    guard case .message("hi")? = press([.enter], &state).first else { Issue.record("not sent"); return }
}

@Test func interruptStopsThenClearsThenCloses() {
    var state = Screen.State(theme: Theme(color: .none))
    state.activity = "Thinking"
    guard case .interrupt? = press([.interrupt], &state).first else { Issue.record("not stopped"); return }
    state.activity = nil
    #expect(press([.text("draft"), .interrupt], &state).isEmpty)
    #expect(state.editor.text.isEmpty)
    guard case .close? = press([.interrupt], &state).first else { Issue.record("not closed"); return }
}

@Test func shiftTabSwitchesMode() {
    var state = Screen.State(theme: Theme(color: .none))
    let modes = modes()
    _ = press([.shiftTab], &state, modes)
    #expect(modes.current == .edit)
}

@Test(arguments: [20, 34, 80, 200]) func bottomAreaFitsAnyWidth(columns: Int) {
    var state = Screen.State(theme: Theme(color: .none))
    state.columns = columns
    state.usage = "12% full"
    state.activity = String(repeating: "Reading a long name ", count: 10)
    state.editor.set(String(repeating: "日本 text ", count: 60))
    for mode in Mode.allCases {
        let area = Screen.area(state, mode: mode)
        #expect(area.lines.allSatisfy { $0.width <= columns && width($0.ansi) == $0.width })
        #expect(area.lines.count <= 11)
        #expect(area.lines[area.row].ansi.hasPrefix("│") && area.column < columns)
    }
}

@Test func monoLookHasNoGradientButKeepsChangeColors() {
    let mono = Theme(color: .mono), color = Theme(color: .full)
    #expect(!mono.symbol(rows: 7).contains { $0.ansi.contains("38;2") || $0.ansi.contains("38;5") })
    #expect(color.symbol(rows: 7).contains { $0.ansi.contains("38;2") })
    #expect(mono.text("+ x", .green).ansi.contains("[32m"))
    #expect(mono.symbol(rows: 7).allSatisfy { $0.width == 14 })
}

@Test func wavesMoveAndKeepTheirSize() {
    let theme = Theme(color: .none)
    let first = theme.waves(columns: 12, time: 0), later = theme.waves(columns: 12, time: 0.4)
    #expect(first != later)
    #expect((first + later).allSatisfy { $0.width == 12 })
}

@Test func arrowsSelectApprovalAndEnterConfirms() {
    var state = Screen.State(theme: Theme(color: .none))
    state.question = .init(text: "Apply?", asked: start, answer: nil)
    _ = press([.up], &state)
    #expect(state.question?.answer == nil)
    _ = press([.enter], &state, at: .milliseconds(5050))
    #expect(state.question?.answer == true)
    state.question = .init(text: "Apply?", asked: start, answer: nil)
    _ = press([.up, .down, .enter], &state, at: .seconds(6))
    #expect(state.question?.answer == false)
}

@Test func mouseCanAnswerOnlyOnTheApprovalButtons() {
    var state = Screen.State(theme: Theme(color: .none))
    state.rows = 24
    state.question = .init(text: "Apply?", asked: start, answer: nil)
    let area = Screen.area(state, mode: .manual, now: start + .seconds(5))
    let row = state.rows - area.lines.count + 2
    _ = press([.mouse(x: 6, y: row)], &state)
    #expect(state.question?.answer == true)
    state.question = .init(text: "Apply?", asked: start, answer: nil)
    _ = press([.mouse(x: 15, y: row)], &state, at: .seconds(6))
    #expect(state.question?.answer == false)
}
