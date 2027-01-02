import Testing
@testable import SiriCore

@Test func decodesKeysInAnySplit() {
    let input = Array("a\u{1B}[Z\u{1B}[Aé🙂\r\u{1B}[200~x\r\ny\u{1B}[201~\u{03}".utf8)
    let expected: [Key] = [.text("a"), .shiftTab, .up, .text("é"), .text("🙂"), .enter, .paste("x\ny"), .interrupt]
    var whole = KeyDecoder()
    #expect(whole.feed(input) == expected)
    var single = KeyDecoder()
    #expect(input.flatMap { single.feed([$0]) } == expected)
}

@Test func loneEscapeIsAKeyAfterAPause() {
    var decoder = KeyDecoder()
    #expect(decoder.feed([0x1B]).isEmpty)
    #expect(decoder.isWaiting)
    #expect(decoder.flush() == [.escape])
    #expect(decoder.feed([0xFF, 0x61]) == [.text("a")])
}

@Test func pastedEnterDoesNotSubmit() {
    var decoder = KeyDecoder()
    #expect(!decoder.feed(Array("\u{1B}[200~rm x\r\u{1B}[201~".utf8)).contains(.enter))
}

@Test func editorEditsAndRecallsHistory() {
    var editor = InputEditor()
    for key: Key in [.text("a"), .text("c"), .left, .text("b"), .end, .text("d"), .backspace] { editor.handle(key) }
    #expect(editor.text == "abc")
    #expect(editor.submit() == "abc")
    #expect(editor.submit() == nil)
    editor.handle(.text("draft"))
    editor.handle(.up); #expect(editor.text == "abc")
    editor.handle(.up); #expect(editor.text == "abc")
    editor.handle(.down); #expect(editor.text == "draft")
    editor.handle(.text(" two words")); editor.handle(.deleteWord)
    #expect(editor.text == "draft two ")
    editor.handle(.paste("\u{1B}[31m\tx"))
    #expect(editor.text == "draft two [31m    x")
}

@Test func editorLayoutTracksCursorAcrossWideText() {
    var editor = InputEditor()
    editor.handle(.text("ab日本"))
    #expect(editor.layout(4).rows == ["ab日", "本"])
    #expect(editor.layout(4).row == 1 && editor.layout(4).column == 2)
    editor.handle(.left)
    #expect(editor.layout(4).row == 1 && editor.layout(4).column == 0)
    editor.set("abcd")
    #expect(editor.layout(4).rows == ["abcd", ""])
    editor.set("a\n")
    #expect(editor.layout(4).row == 1 && editor.layout(4).column == 0)
}

@Test func wrapKeepsWordsAndFits() {
    #expect(wrap("the quick brown fox", 9) == ["the quick", "brown fox"])
    #expect(wrap("abcdefghij", 4) == ["abcd", "efgh", "ij"])
    #expect(wrap("", 4) == [""])
    #expect(wrap("    let x = 1", 8) == ["    let", "x = 1"])
    for row in wrap("日本語 mixed with words 🙂🙂🙂🙂", 7) { #expect(width(row) <= 7) }
}

@Test func boxesLineUpWithWideText() {
    let theme = Theme(color: .none)
    let box = theme.box([theme.text("日本"), theme.text("ab\u{1B}[2J")], title: "stats.py", columns: 24)
    #expect(box.allSatisfy { width($0.ansi) == 24 && $0.width == 24 })
    #expect(!box.contains { $0.ansi.contains("\u{1B}") })
}

@Test func colorFollowsTheTerminal() {
    #expect(Theme.detect(["NO_COLOR": "1", "COLORTERM": "truecolor"]) == .none)
    #expect(Theme.detect(["COLORTERM": "truecolor"]) == .full)
    #expect(Theme.detect(["TERM": "xterm-256color"]) == .indexed)
}

@Test func mousePressesDecodeAcrossChunks() {
    var decoder = KeyDecoder()
    let bytes = Array("\u{1B}[<0;6;20M".utf8)
    #expect(bytes.flatMap { decoder.feed([$0]) } == [.mouse(x: 6, y: 20)])
    #expect(decoder.feed(Array("\u{1B}[<64;6;20M".utf8)).isEmpty)
    #expect(decoder.feed(Array("\u{1B}[<0;6;20m".utf8)).isEmpty)
}
