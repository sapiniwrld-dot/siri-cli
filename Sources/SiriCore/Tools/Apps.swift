import Foundation
import FoundationModels

/// Finds an installed app by name, such as "xcode" or "Visual Studio Code".
func findApp(_ name: String, in folders: [String] = ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities", NSHomeDirectory() + "/Applications"]) -> URL? {
    func plain(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
    var wanted = plain(name.replacing(".app", with: ""))
    wanted = ["vscode": "visualstudiocode", "code": "visualstudiocode", "chrome": "googlechrome", "intellij": "intellijidea"][wanted] ?? wanted
    guard !wanted.isEmpty else { return nil }
    if wanted == "safari", FileManager.default.fileExists(atPath: "/Applications/Safari.app") { return URL(fileURLWithPath: "/Applications/Safari.app") }
    let apps = folders.flatMap { folder in
        ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix(".app") }.map { URL(fileURLWithPath: folder + "/" + $0) }
    }
    let names = apps.map { (url: $0, name: plain($0.deletingPathExtension().lastPathComponent)) }
    // An exact name first. A shortened one only when it can mean a single app.
    let near = names.filter { $0.name.hasPrefix(wanted) }
    return names.first { $0.name == wanted }?.url ?? (near.count == 1 ? near[0].url : nil)
}

/// Files that an app may run instead of show.
private let runnable: Set<String> = ["app", "command", "tool", "sh", "zsh", "bash", "scpt", "scptd", "applescript", "workflow", "action", "pkg", "mpkg", "dmg", "jar", "terminal", "shortcut", "mobileconfig", "webloc", "inetloc", "fileloc", "prefpane"]

extension Toolbox {
    func openApp(_ name: String, file: String?) -> String {
        attempt {
            guard modes.current != .plan else { return Self.planOnly }
            guard let app = findApp(name) else { throw ToolError("No installed app is called \(name).") }
            let title = app.deletingPathExtension().lastPathComponent
            var arguments = ["-a", app.path], lines = ["Open \(title)"]
            if let file, !file.isEmpty {
                let url = try workspace.resolve(file)
                guard FileManager.default.fileExists(atPath: url.path) else { throw ToolError("There is no file \(file).") }
                guard !runnable.contains(url.pathExtension.lowercased()) else { throw ToolError("\(file) could run code when opened, so it cannot be opened this way.") }
                arguments.append(url.path)
                lines.append("with \(workspace.relative(url))")
            }
            // Asks in every mode: an app opening by itself is never expected.
            guard ui.approve("open app", preview: lines.map { PreviewLine(text: $0, style: nil) }, question: "Open it?") else { return Self.refusal }
            guard launch(arguments) else { throw ToolError("\(title) could not be opened.") }
            log.append("Opened \(title)")
            return "Opened \(title)."
        }
    }
}

public func launchApp(_ arguments: [String]) -> Bool {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return false }
    process.waitUntilExit()
    return process.terminationStatus == 0
}

struct OpenApp: Tool {
    let toolbox: Toolbox
    let name = "open_app"
    let description = "Open a Mac app, optionally with a project file."
    @Generable struct Arguments {
        @Guide(description: "App name, such as Safari or Xcode") var app: String
        @Guide(description: "Project file or folder to open in it") var file: String?
    }
    func call(arguments: Arguments) async -> String { await toolbox.openApp(arguments.app, file: arguments.file) }
}
