import Foundation
import Testing
@testable import SiriCore

@Test(arguments: Background.all.map(\.key) + ["#000000", "#808080", "#ffee00"]) func textIsReadableOnEveryBackground(key: String) throws {
    let background = try #require(Background(choice: key))
    #expect(contrast(background.ink, background.rgb) >= 4.5)
    for look in Settings.Look.allCases {
        for stop in Theme.stops(for: look) { #expect(contrast(background.readable(stop, at: 3), background.rgb) >= 3) }
    }
    for color in Theme.styleColors.values { #expect(contrast(background.readable(color, at: 4.5), background.rgb) >= 4.5) }
}

@Test func backgroundsAreChosenByNameOrColor() {
    #expect(Background(choice: " Bondi ")?.title == "Bondi Blue")
    #expect(Background(choice: "bondi blue")?.key == "bondi blue")
    #expect(Background(choice: "FF8800")?.key == "#ff8800")
    for wrong in ["", "b", "nothing", "#12345", "#12345g", "#ff8800\u{1B}]0;x"] { #expect(Background(choice: wrong) == nil, "\(wrong)") }
    #expect(Background(choice: "white")?.escape == "\u{1B}]11;#ffffff\u{1B}\\\u{1B}]10;#000000\u{1B}\\")
}

@Test func olderSettingsStillLoad() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("siri-settings-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: url) }
    try Data(#"{"look":"blue","choseLook":true}"#.utf8).write(to: url)
    var settings = Settings.load(from: url)
    #expect(settings.look == .blue && settings.background == nil)
    settings.background = "lime"
    try settings.save(to: url)
    #expect(Settings.load(from: url).background == "lime")
}
