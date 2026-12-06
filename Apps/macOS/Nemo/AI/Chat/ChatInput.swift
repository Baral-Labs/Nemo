import AppKit
import NemoCore
import SwiftUI

/// Handles Return in the native editor before SwiftUI's field editor can consume it.
struct ChatInput: NSViewRepresentable {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    let placeholder: String
    let canSend: Bool
    let send: () -> Void
    let cancelEdit: (() -> Void)?
    var queue: (() -> Void)? = nil
    var pasteAttachments: (() -> Bool)? = nil
    var handleKey: ((UInt16) -> Bool)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let editor = Editor()
        editor.delegate = context.coordinator
        editor.isRichText = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.drawsBackground = false
        editor.font = .systemFont(ofSize: 13.5)
        editor.textColor = .labelColor
        editor.insertionPointColor = .controlAccentColor
        editor.textContainerInset = NSSize(width: 0, height: 2)
        editor.textContainer?.lineFragmentPadding = 0
        editor.textContainer?.widthTracksTextView = true
        editor.isHorizontallyResizable = false
        editor.isVerticallyResizable = true
        editor.autoresizingMask = [.width]
        editor.minSize = .zero
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.setAccessibilityLabel(placeholder)
        editor.string = text
        editor.onFocus = { [weak coordinator = context.coordinator] value in
            guard let coordinator else { return }
            coordinator.parent.focused.wrappedValue = value
        }
        scroll.documentView = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let editor = scroll.documentView as? Editor else { return }
        if editor.string != text, !editor.hasMarkedText() {
            editor.string = text
            editor.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        }
        editor.placeholder = placeholder
        editor.setAccessibilityLabel(placeholder)
        editor.canSend = canSend
        editor.send = send
        editor.cancelEdit = cancelEdit
        editor.queue = queue
        editor.pasteAttachments = pasteAttachments
        editor.handleKey = handleKey
        editor.needsDisplay = true
        if focused.wrappedValue, editor.window?.firstResponder !== editor {
            Task { @MainActor [weak editor, weak coordinator = context.coordinator] in
                guard let editor, coordinator?.parent.focused.wrappedValue == true else { return }
                editor.window?.makeFirstResponder(editor)
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView scroll: NSScrollView, context: Context) -> CGSize? {
        guard let editor = scroll.documentView as? Editor, let layout = editor.layoutManager,
              let container = editor.textContainer else { return nil }
        let width = proposal.width ?? 400
        container.containerSize = NSSize(width: max(1, width), height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let lineHeight = layout.defaultLineHeight(for: editor.font ?? .systemFont(ofSize: 13.5))
        let height = max(lineHeight, layout.usedRect(for: container).height) + 4
        return CGSize(width: width, height: min(height, lineHeight * 12 + 4))
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ChatInput
        init(_ parent: ChatInput) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? Editor else { return }
            parent.text = editor.string
            editor.needsDisplay = true
        }
    }

    final class Editor: NSTextView {
        var placeholder = ""
        var canSend = false
        var send: (() -> Void)?
        var cancelEdit: (() -> Void)?
        var onFocus: ((Bool) -> Void)?
        var queue: (() -> Void)?
        var pasteAttachments: (() -> Bool)?
        var handleKey: ((UInt16) -> Bool)?

        override func keyDown(with event: NSEvent) {
            let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
            if modifiers.isEmpty, !hasMarkedText(), !event.isARepeat, handleKey?(event.keyCode) == true { return }
            if event.keyCode == 36 || event.keyCode == 76 {
                let flags = event.modifierFlags
                if let queue, canSend, !hasMarkedText(), !event.isARepeat,
                   flags.contains(.option), !flags.contains(.shift), !flags.contains(.control), !flags.contains(.command) {
                    queue()
                    return
                }
                switch ChatReturnAction.resolve(
                    isComposing: hasMarkedText(), shift: flags.contains(.shift),
                    option: flags.contains(.option), control: flags.contains(.control),
                    isRepeat: event.isARepeat, canSend: canSend
                ) {
                case .native:
                    if hasMarkedText() {
                        super.keyDown(with: event)
                    } else {
                        insertNewline(nil)
                    }
                case .send: send?()
                case .ignore: break
                }
                return
            }
            if event.keyCode == 53, !hasMarkedText(), let cancelEdit {
                cancelEdit()
                return
            }
            super.keyDown(with: event)
        }

        override func paste(_ sender: Any?) {
            if pasteAttachments?() == true { return }
            super.paste(sender)
        }

        override func becomeFirstResponder() -> Bool {
            let accepted = super.becomeFirstResponder()
            if accepted { onFocus?(true) }
            return accepted
        }

        override func resignFirstResponder() -> Bool {
            let accepted = super.resignFirstResponder()
            if accepted { onFocus?(false) }
            return accepted
        }

        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            if string.isEmpty {
                (placeholder as NSString).draw(at: NSPoint(x: 0, y: textContainerInset.height), withAttributes: [
                    .font: font ?? .systemFont(ofSize: 13.5),
                    .foregroundColor: NSColor.placeholderTextColor,
                ])
            }
        }
    }
}
