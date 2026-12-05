import Foundation

/// What each feature currently offers the menu bar status item.
public struct StatusInputs: Sendable, Equatable {
    public var timerRemaining: TimeInterval?
    public var timerLabel: String
    /// Running timers beyond the one shown.
    public var otherTimers: Int
    public var focusRemaining: TimeInterval?
    /// Ready-made meeting text. Its countdown is in whole minutes, so the meeting service refreshes it on the
    /// minute rather than needing the 1 Hz ticker.
    public var meetingText: String?

    public init(timerRemaining: TimeInterval? = nil, timerLabel: String = "", otherTimers: Int = 0,
                focusRemaining: TimeInterval? = nil, meetingText: String? = nil) {
        self.timerRemaining = timerRemaining
        self.timerLabel = timerLabel
        self.otherTimers = otherTimers
        self.focusRemaining = focusRemaining
        self.meetingText = meetingText
    }
}

/// The status item's compact text and icon.
public struct StatusDisplay: Sendable, Equatable {
    /// Nil shows just the icon.
    public var text: String?
    public var symbolName: String
    /// Whether the text changes every second, so a 1 Hz ticker is needed while it's shown.
    public var needsTicker: Bool

    public static let defaultSymbol = "magnifyingglass.circle"

    /// Timer first, then Focus, then the next meeting, then the default icon.
    public static func compose(_ inputs: StatusInputs) -> StatusDisplay {
        if let remaining = inputs.timerRemaining {
            var text = DurationFormatter.clock(remaining)
            if inputs.otherTimers > 0 { text += " +\(inputs.otherTimers)" }
            let label = inputs.timerLabel.trimmingCharacters(in: .whitespaces)
            if !label.isEmpty {
                let room = MeetingStatusText.maximumLength - text.count - 1
                if room >= 3 { text = MeetingStatusText.shorten(label, to: min(room, 10)) + " " + text }
            }
            return StatusDisplay(text: text, symbolName: "timer", needsTicker: true)
        }
        if let remaining = inputs.focusRemaining {
            return StatusDisplay(text: "Focus " + DurationFormatter.clock(remaining), symbolName: "moon.fill", needsTicker: true)
        }
        if let meeting = inputs.meetingText {
            return StatusDisplay(text: MeetingStatusText.shorten(meeting, to: MeetingStatusText.maximumLength),
                                 symbolName: "calendar", needsTicker: false)
        }
        return StatusDisplay(text: nil, symbolName: defaultSymbol, needsTicker: false)
    }
}
