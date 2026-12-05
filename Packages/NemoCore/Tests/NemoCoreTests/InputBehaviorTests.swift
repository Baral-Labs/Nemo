import Testing
@testable import NemoCore

struct InputBehaviorTests {
    @Test func quitRequiresTwoDistinctPresses() {
        var guardState = DoublePressConfirmation()
        let results = [
            guardState.press(at: 10, isRepeat: false),
            guardState.press(at: 10.5, isRepeat: true),
            guardState.press(at: 11, isRepeat: false),
            guardState.press(at: 11.5, isRepeat: false),
            guardState.press(at: 14, isRepeat: false),
            guardState.press(at: 15, isRepeat: false),
        ]
        #expect(results == [false, false, true, false, false, true])
    }

    @Test func unrelatedInputResetsQuitConfirmation() {
        var guardState = DoublePressConfirmation()
        let first = guardState.press(at: 10, isRepeat: false)
        guardState.reset()
        let second = guardState.press(at: 11, isRepeat: false)
        #expect(!first && !second)
    }

    @Test func chatReturnBehavior() {
        func action(composing: Bool = false, shift: Bool = false, option: Bool = false,
                    control: Bool = false, repeating: Bool = false, canSend: Bool = true) -> ChatReturnAction {
            .resolve(isComposing: composing, shift: shift, option: option, control: control,
                     isRepeat: repeating, canSend: canSend)
        }
        #expect(action() == .send)
        #expect(action(composing: true) == .native)
        #expect(action(shift: true) == .native)
        #expect(action(option: true) == .native)
        #expect(action(control: true) == .native)
        #expect(action(repeating: true) == .ignore)
        #expect(action(canSend: false) == .ignore)
    }
}
