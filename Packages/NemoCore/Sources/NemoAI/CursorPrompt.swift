import CoreGraphics
import Foundation

/// AI at the cursor: the prompt sent for an instruction typed next to the text cursor,
/// and where the small prompt window goes.
public enum CursorPrompt {
    public static let systemPrompt = """
    You are Nemo's inline writing assistant. Your answer is inserted directly into the user's document \
    at the text cursor. Return only the text to insert — no preamble, explanations, quotes, or Markdown code fences \
    unless the user asks for code.
    """

    /// The user message for `instruction`. With a selection, the answer replaces it.
    public static func message(instruction: String, selection: String?) -> String {
        let instruction = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let selection, !selection.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return instruction
        }
        return """
        \(instruction)

        Apply this to the selected text below. Return only the replacement text.

        <selection>
        \(selection)
        </selection>
        """
    }

    /// Strips a single wrapping code fence some models add even when told not to.
    public static func insertableText(from answer: String) -> String {
        var text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("```"), text.hasSuffix("```"), text.count >= 6 else { return text }
        text.removeLast(3)
        if let newline = text.firstIndex(of: "\n") {
            text = String(text[text.index(after: newline)...])
        } else {
            text.removeFirst(3)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Origin (bottom-left, AppKit coordinates) for a window of `size` just below `caret`,
    /// flipped above it when there's no room below, and kept inside `visibleFrame`.
    public static func origin(below caret: CGRect, size: CGSize, in visibleFrame: CGRect, gap: CGFloat = 6) -> CGPoint {
        var x = caret.minX
        var y = caret.minY - gap - size.height
        if y < visibleFrame.minY { y = caret.maxY + gap }
        x = min(max(x, visibleFrame.minX), visibleFrame.maxX - size.width)
        y = min(max(y, visibleFrame.minY), visibleFrame.maxY - size.height)
        return CGPoint(x: x, y: y)
    }
}
