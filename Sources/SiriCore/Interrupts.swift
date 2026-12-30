import Dispatch
import Foundation
import Synchronization

/// Ctrl-C handling: cancels the running reply, or quits when there is none.
/// Kept out of main.swift, where the handler would be main-actor isolated and
/// crash when the signal arrives on a background queue.
public final class Interrupts: Sendable {
    private let running = Mutex<Task<Bool, Never>?>(nil)
    private let source: any DispatchSourceSignal
    private let terminate: [any DispatchSourceSignal]

    public init() {
        terminate = [SIGTERM, SIGHUP].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { exit(128 + number) } // exit, so the terminal is restored
            source.resume()
            return source
        }
        signal(SIGINT, SIG_IGN)
        source = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
        source.setEventHandler { [weak self] in
            if self?.cancel() != true {
                print()
                exit(130)
            }
        }
        source.resume()
    }

    /// Stops the running reply. Returns false when there is none.
    @discardableResult
    public func cancel() -> Bool {
        guard let task = running.withLock({ $0 }) else { return false }
        task.cancel()
        return true
    }

    public func run(_ work: @escaping @Sendable () async -> Bool) async -> Bool {
        let task = Task.detached { await work() }
        running.withLock { $0 = task }
        defer { running.withLock { $0 = nil } }
        return await task.value
    }
}
