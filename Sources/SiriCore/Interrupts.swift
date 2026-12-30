import Dispatch
import Foundation
import Synchronization

/// Ctrl-C handling: cancels the running reply, or quits when there is none.
/// Kept out of main.swift, where the handler would be main-actor isolated and
/// crash when the signal arrives on a background queue.
public final class Interrupts: Sendable {
    private let running = Mutex<Task<Bool, Never>?>(nil)
    private let source: any DispatchSourceSignal

    public init() {
        signal(SIGINT, SIG_IGN)
        source = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
        source.setEventHandler { [weak self] in
            if let task = self?.running.withLock({ $0 }) {
                task.cancel()
            } else {
                print()
                exit(130)
            }
        }
        source.resume()
    }

    public func run(_ work: @escaping @Sendable () async -> Bool) async -> Bool {
        let task = Task.detached { await work() }
        running.withLock { $0 = task }
        defer { running.withLock { $0 = nil } }
        return await task.value
    }
}
