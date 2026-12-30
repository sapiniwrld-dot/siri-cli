import Foundation
import Synchronization

public enum Mode: String, CaseIterable, Sendable {
    /// Read only. / Asks before each change. / Applies file changes at once, still asks for commands.
    case plan, edit, auto

    public var title: String { rawValue.capitalized + " mode" }
}

/// The current mode, shared by the interface and the tools.
public final class ModeSwitch: Sendable {
    private let mode = Mutex(Mode.edit)
    public let allowsAuto: Bool

    /// Auto is refused in the home folder and above it, where one wrong edit could hit anything.
    public init(root: String, home: String = NSHomeDirectory()) {
        let home = realpath(home, nil).map { pointer in defer { free(pointer) }; return String(cString: pointer) } ?? home
        allowsAuto = root != "/" && root != home && !home.hasPrefix(root + "/")
    }

    public var current: Mode { mode.withLock { $0 } }

    /// Returns false when the mode is not allowed here.
    @discardableResult
    public func set(_ new: Mode) -> Bool {
        guard new != .auto || allowsAuto else { return false }
        mode.withLock { $0 = new }
        return true
    }

    /// Plan, Edit, Auto, and around again, skipping Auto where it is not allowed.
    public func cycle() {
        mode.withLock { mode in
            mode = switch mode {
            case .plan: .edit
            case .edit: allowsAuto ? .auto : .plan
            case .auto: .plan
            }
        }
    }
}
