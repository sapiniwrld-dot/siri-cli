import Foundation
import FoundationModels

struct CommandResult {
    enum End: Equatable { case exited(Int32), signalled(Int32), timedOut, cancelled }
    var output: String
    var end: End
    /// Whether the middle of the output was left out.
    var cut = false
}

/// Runs a shell command in its own process group, so that a timeout or
/// Ctrl-C stops the command and what it started. Keeps the first and the last
/// `keep` bytes of the output.
func runShell(_ command: String, in folder: String, timeout: TimeInterval, profile: String? = nil, keep: Int = Toolbox.maxOutput) throws -> CommandResult {
    var pipeEnds: [Int32] = [0, 0]
    guard pipe(&pipeEnds) == 0 else { throw ToolError("Cannot run commands right now.") }
    defer { close(pipeEnds[0]) }

    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_adddup2(&actions, pipeEnds[1], STDOUT_FILENO)
    posix_spawn_file_actions_adddup2(&actions, pipeEnds[1], STDERR_FILENO)
    posix_spawn_file_actions_addchdir(&actions, folder)

    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    var defaults = sigset_t()
    sigemptyset(&defaults)
    // This app ignores these signals; the command should not.
    for number in [SIGINT, SIGTERM, SIGHUP] { sigaddset(&defaults, number) }
    posix_spawnattr_setsigdefault(&attributes, &defaults)
    posix_spawnattr_setpgroup(&attributes, 0)
    posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_CLOEXEC_DEFAULT))

    var arguments: [UnsafeMutablePointer<CChar>?] = ((profile.map { ["/usr/bin/sandbox-exec", "-p", $0] } ?? []) + ["/bin/zsh", profile == nil ? "-c" : "-fc", command]).map { strdup($0) } + [nil]
    defer { arguments.forEach { free($0) } }
    var pid: pid_t = 0
    let status = posix_spawn(&pid, arguments[0], &actions, &attributes, &arguments, environ)
    close(pipeEnds[1])
    guard status == 0 else { throw ToolError("Cannot start the command.") }

    _ = fcntl(pipeEnds[0], F_SETFL, O_NONBLOCK)
    var head = Data(), tail = Data(), total = 0
    var chunk = [UInt8](repeating: 0, count: 65536)
    func drain() {
        // Bounded, so endless output cannot block the timeout check.
        for _ in 0..<64 {
            let count = read(pipeEnds[0], &chunk, chunk.count)
            guard count > 0 else { return }
            total += count
            let room = max(0, keep - head.count)
            head.append(contentsOf: chunk[..<min(room, count)])
            if count > room { tail = (tail + chunk[room..<count]).suffix(keep) }
        }
    }

    let deadline = ContinuousClock.now + .seconds(timeout)
    var code: Int32 = 0
    var end: CommandResult.End?
    while true {
        var descriptor = pollfd(fd: pipeEnds[0], events: Int16(POLLIN), revents: 0)
        poll(&descriptor, 1, 20)
        drain()
        if waitpid(pid, &code, WNOHANG) == pid { break }
        if descriptor.revents & Int16(POLLHUP) != 0 { usleep(20_000) }
        if end == nil, Task.isCancelled || ContinuousClock.now >= deadline {
            end = Task.isCancelled ? .cancelled : .timedOut
            kill(-pid, SIGKILL)
        }
    }
    kill(-pid, SIGKILL) // anything the command left running in its group
    drain()
    let signal = code & 0x7F
    let hidden = total - head.count - tail.count
    var output = String(decoding: head, as: UTF8.self)
    if hidden > 0 { output += "\n[... \(hidden) bytes removed ...]\n" }
    output += String(decoding: tail, as: UTF8.self)
    return CommandResult(output: output, end: end ?? (signal == 0 ? .exited((code >> 8) & 0xFF) : .signalled(signal)), cut: hidden > 0)
}

extension Toolbox {
    func runCommand(_ command: String, timeout: TimeInterval = 60) -> String {
        attempt {
            let command = command.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !command.isEmpty, !command.contains("\0") else { throw ToolError("The command is empty or invalid.") }
            guard command.count <= 2_000 else { throw ToolError("The command is too long. Put it in a script file.") }
            guard modes.current != .plan else { return Self.planOnly }
            let preview = command.components(separatedBy: "\n").map { PreviewLine(text: "$ " + $0, style: nil) }
                + [PreviewLine(text: "Runs with your full user permissions, not limited to this folder. /undo cannot reverse it.", style: .yellow)]
            // `swift` seals itself off and cannot run inside another seal, so it asks.
            let isTest = command == testCommand
            let sealed = modes.current == .auto && !command.hasPrefix("swift ") && (isHarmless(command) || isTest && trustsTests)
            if sealed {
                ui.note("Running \(command)")
            } else {
                guard ui.approve("run command", preview: preview, question: "Run this command?") else { return Self.refusal }
                if isTest { trustsTests = true }
            }
            // Noted before it starts: a command must never run twice by itself.
            let entry = log.count
            log.append("Ran \(command.prefix(200))")
            forgetLooks()
            let result = try runShell(command, in: workspace.root, timeout: timeout, profile: sealed ? sealedProfile(root: workspace.root) : nil)
            let ending = switch result.end {
            case .exited(let code): "exit code \(code)"
            case .signalled(let signal): "stopped by signal \(signal)"
            case .timedOut: "stopped after \(Int(timeout)) seconds"
            case .cancelled: "stopped by the user"
            }
            log[entry] += " [\(ending)]"
            ui.output(result.output)
            ui.note(ending)
            return "[\(ending)]\n" + trim(result.output)
        }
    }
}

struct RunCommand: Tool {
    let toolbox: Toolbox
    let name = "run_command"
    let description = "Run a shell command in the project folder, for example to run tests."
    @Generable struct Arguments { var command: String }
    func call(arguments: Arguments) async -> String { await toolbox.runCommand(arguments.command) }
}
