import CoreGraphics
import Testing
@testable import NemoAI

@Suite("Cursor prompt")
struct CursorPromptTests {
    @Test func instructionAloneWithoutSelection() {
        #expect(CursorPrompt.message(instruction: "  write a haiku \n", selection: nil) == "write a haiku")
        #expect(CursorPrompt.message(instruction: "write a haiku", selection: "  \n") == "write a haiku")
    }

    @Test func selectionIsWrapped() {
        let message = CursorPrompt.message(instruction: "make it formal", selection: "hey there")
        #expect(message.hasPrefix("make it formal\n"))
        #expect(message.contains("<selection>\nhey there\n</selection>"))
    }

    @Test func stripsWrappingFence() {
        #expect(CursorPrompt.insertableText(from: "```swift\nlet x = 1\n```") == "let x = 1")
        #expect(CursorPrompt.insertableText(from: "```\nplain\n```\n") == "plain")
        #expect(CursorPrompt.insertableText(from: "Use `x` here") == "Use `x` here")
        #expect(CursorPrompt.insertableText(from: " hello ") == "hello")
    }

    @Test func placesBelowCaret() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let origin = CursorPrompt.origin(below: CGRect(x: 100, y: 400, width: 2, height: 18),
                                         size: CGSize(width: 300, height: 100), in: screen)
        #expect(origin == CGPoint(x: 100, y: 294))
    }

    @Test func flipsAboveNearBottomAndClampsRight() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let origin = CursorPrompt.origin(below: CGRect(x: 900, y: 50, width: 2, height: 18),
                                         size: CGSize(width: 300, height: 100), in: screen)
        #expect(origin == CGPoint(x: 700, y: 74))
    }
}
