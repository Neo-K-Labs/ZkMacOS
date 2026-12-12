import Foundation

struct DeveloperShortcut {
    enum Action { case passThrough, consume, toggle }

    private var presses = 0
    private var deadline: TimeInterval = 0
    private var suppressRepeat = false

    // AppKit beeps on unhandled letters. Swallow only the About shortcut's
    // prefix, its held-key repeats and the Return that completes the sequence.
    mutating func route(_ key: String, at time: TimeInterval, repeated: Bool = false,
                        modified: Bool = false, editing: Bool = false) -> Action {
        guard !editing, !modified else {
            self = DeveloperShortcut()
            return .passThrough
        }
        if repeated {
            presses = 0
            return key == "d" && suppressRepeat ? .consume : .passThrough
        }
        if time > deadline { presses = 0 }
        suppressRepeat = false
        if key == "d", presses < 3 {
            presses += 1
            suppressRepeat = true
            // One second for the three presses, then one second for Return.
            if presses == 1 || presses == 3 { deadline = time + 1 }
            return .consume
        }
        defer { presses = 0 }
        return presses == 3 && (key == "\r" || key == "\u{3}") ? .toggle : .passThrough
    }
}
