import Testing
@testable import SiriCore

@Test func sanitizeEscapesTerminalTricks() {
    #expect(sanitize("a\u{1B}[2Kb") == "a\\u{1b}[2Kb")
    #expect(sanitize("safe\rrm -rf") == "safe\\u{d}rm -rf")
    #expect(sanitize("x\u{202E}y\u{200B}z") == "x\\u{202e}y\\u{200b}z")
    #expect(sanitize("a\r\nb") == "a\\u{d}\nb")
}

@Test func sanitizeKeepsNormalText() {
    #expect(sanitize("tab\tline\né 日本 🙂") == "tab\tline\né 日本 🙂")
}

@Test func newTextPrintsOnlyTheAddition() {
    #expect(newText(in: "Hello wor", after: "Hello") == " wor")
    #expect(newText(in: "Hello", after: "Hello") == "")
    #expect(newText(in: "Other", after: "Hello") == "\nOther")
}
