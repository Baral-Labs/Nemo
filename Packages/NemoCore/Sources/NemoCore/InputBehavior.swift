import Foundation

/// A second distinct press within the interval confirms; holding a key never does.
public struct DoublePressConfirmation: Sendable {
    private var firstPress: TimeInterval?
    public let interval: TimeInterval

    public init(interval: TimeInterval = 2) {
        self.interval = interval
    }

    public mutating func press(at time: TimeInterval, isRepeat: Bool) -> Bool {
        guard !isRepeat else { return false }
        if let firstPress, time >= firstPress, time - firstPress <= interval {
            self.firstPress = nil
            return true
        }
        firstPress = time
        return false
    }

    public mutating func reset() {
        firstPress = nil
    }
}

public enum ChatReturnAction: Sendable {
    case native, send, ignore

    public static func resolve(
        isComposing: Bool, shift: Bool, option: Bool, control: Bool,
        isRepeat: Bool, canSend: Bool
    ) -> Self {
        if isComposing || shift || option || control { return .native }
        return !isRepeat && canSend ? .send : .ignore
    }
}
