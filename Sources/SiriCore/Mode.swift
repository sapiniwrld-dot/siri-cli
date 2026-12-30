import Foundation
import Synchronization

public enum Mode: String, CaseIterable, Sendable {
    /// Read only.
    case plan
    /// Asks before every change and command.
    case manual
    /// Applies file changes at once, asks before every command.
    case edit
    /// Like edit, and also runs the test command and harmless commands, sealed off.
    case auto

    public var title: String { rawValue.capitalized + " mode" }
    var appliesChanges: Bool { self == .edit || self == .auto }
}

/// The current mode, shared by the interface and the tools.
public final class ModeSwitch: Sendable {
    private let mode = Mutex(Mode.manual)
    public let allowsAll: Bool

    /// Edit and Auto are refused in the home folder and above it, where one
    /// wrong change could hit anything.
    public init(root: String, home: String = NSHomeDirectory()) {
        let home = realpath(home, nil).map { pointer in defer { free(pointer) }; return String(cString: pointer) } ?? home
        allowsAll = root != "/" && root != home && !home.hasPrefix(root + "/")
    }

    public var current: Mode { mode.withLock { $0 } }

    /// Returns false when the mode is not allowed here.
    @discardableResult
    public func set(_ new: Mode) -> Bool {
        guard allowsAll || !new.appliesChanges else { return false }
        mode.withLock { $0 = new }
        return true
    }

    /// Manual, Edit, Auto, Plan, and around again, skipping what is not allowed.
    public func cycle() {
        mode.withLock { mode in
            mode = switch mode {
            case .plan: .manual
            case .manual: allowsAll ? .edit : .plan
            case .edit: .auto
            case .auto: .plan
            }
        }
    }
}
