import AppKit
import ApplicationServices
import OSLog
import NemoAI
import NemoCore
import SwiftUI

/// AI at the cursor: a small prompt next to the text cursor in any app. The answer streams in and
/// ↵ inserts it there, replacing the selection when there is one.
@MainActor
final class CursorAIController: NSObject, NSWindowDelegate {
    private static let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "AI")
    static let width: CGFloat = 460

    var openAISettings: () -> Void = {}

    private let panel = CursorAIPanel()
    private let session = CursorAISession()
    private var hosting: NSHostingView<CursorAIView>?
    private var target: NSRunningApplication?
    private var topLeft: CGPoint = .zero

    override init() {
        super.init()
        session.close = { [weak self] in self?.hide() }
        session.insert = { [weak self] text in self?.insert(text) }
        let hosting = NSHostingView(rootView: CursorAIView(session: session) { [weak self] height in
            self?.resize(toHeight: height)
        })
        hosting.sizingOptions = []
        hosting.wantsLayer = true
        hosting.layer?.cornerRadius = LauncherTheme.cornerRadius
        hosting.layer?.cornerCurve = .continuous
        hosting.layer?.masksToBounds = true
        self.hosting = hosting
        panel.contentView = LauncherTheme.makeBackground(containing: hosting)
        panel.delegate = self
    }

    func toggle() {
        panel.isVisible ? hide() : show()
    }

    func show() {
        guard AISettings.shared.isConfigured else {
            openAISettings()
            return
        }
        guard PasteSimulator.canReadAccessibility else {
            PasteSimulator.requestAccess()
            HUD.show("Allow Nemo in Privacy & Security › Accessibility to use AI at the cursor.",
                     symbol: "lock.fill", duration: 4)
            return
        }
        target = AICommandRunner.targetApp()
        let element = target.flatMap { Self.focusedElement(pid: $0.processIdentifier) }
        let selection = element.flatMap(Self.selectedText)
        session.start(selection: selection, appName: target?.localizedName)
        Self.logger.info("AI at cursor for \(self.target?.bundleIdentifier ?? "none", privacy: .public)")

        let caret = element.flatMap(Self.caretRect) ?? CGRect(origin: NSEvent.mouseLocation, size: CGSize(width: 1, height: 1))
        let screen = NSScreen.screens.first { $0.frame.intersects(caret) } ?? NSScreen.main
        let size = CGSize(width: Self.width, height: max(panel.frame.height, 56))
        let origin = CursorPrompt.origin(below: caret, size: size, in: screen?.visibleFrame ?? .zero)
        topLeft = CGPoint(x: origin.x, y: origin.y + size.height)
        panel.setFrame(NSRect(origin: origin, size: size), display: false)
        panel.appearance = LauncherTheme.appearance
        panel.makeKeyAndOrderFront(nil)
        panel.invalidateShadow()
    }

    func hide() {
        guard panel.isVisible else { return }
        session.stop()
        panel.orderOut(nil)
    }

    func windowDidResignKey(_ notification: Notification) {
        hide()
    }

    /// Grows downward from the top edge, flipping above the caret only when the screen bottom is reached.
    private func resize(toHeight height: CGFloat) {
        guard panel.isVisible, abs(panel.frame.height - height) > 0.5 else { return }
        var frame = NSRect(x: topLeft.x, y: topLeft.y - height, width: Self.width, height: height)
        if let visible = panel.screen?.visibleFrame, frame.minY < visible.minY {
            frame.origin.y = visible.minY
        }
        panel.setFrame(frame, display: true)
        panel.invalidateShadow()
    }

    private func insert(_ text: String) {
        let target = self.target
        hide()
        guard let target else {
            copy(text, note: "Copied answer")
            return
        }
        Task {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier != target.processIdentifier {
                target.activate()
                try? await Task.sleep(for: .milliseconds(200))
            }
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier else {
                copy(text, note: "Copied answer — the app changed, so it wasn't inserted")
                return
            }
            await AICommandRunner.paste(text)
        }
    }

    private func copy(_ text: String, note: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        HUD.show(note, symbol: "doc.on.doc.fill", duration: 2.5)
    }

    // MARK: Accessibility

    private static func focusedElement(pid: pid_t) -> AXUIElement? {
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.25)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        return (focused as! AXUIElement)
    }

    private static func selectedText(_ element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &value) == .success,
              let text = value as? String, !text.isEmpty else { return nil }
        return text
    }

    /// The text cursor's screen rect in AppKit coordinates, falling back to the focused element's frame.
    private static func caretRect(_ element: AXUIElement) -> CGRect? {
        if let rect = selectionBounds(element) { return flip(rect) }
        guard let position: CGPoint = axValue(element, kAXPositionAttribute, type: .cgPoint),
              let size: CGSize = axValue(element, kAXSizeAttribute, type: .cgSize) else { return nil }
        // Anchor to the top of a large field so the prompt doesn't land far below the text.
        let height = min(size.height, 24)
        return flip(CGRect(origin: position, size: CGSize(width: min(size.width, 1), height: height)))
    }

    private static func selectionBounds(_ element: AXUIElement) -> CGRect? {
        var range: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &range) == .success,
              let range else { return nil }
        var bounds: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element, kAXBoundsForRangeParameterizedAttribute as CFString, range, &bounds) == .success,
            let bounds, CFGetTypeID(bounds) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(bounds as! AXValue, .cgRect, &rect), rect.height > 0, rect.origin != .zero else { return nil }
        return rect
    }

    private static func axValue<T>(_ element: AXUIElement, _ attribute: String, type: AXValueType) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let pointer = UnsafeMutablePointer<T>.allocate(capacity: 1)
        defer { pointer.deallocate() }
        guard AXValueGetValue(value as! AXValue, type, pointer) else { return nil }
        return pointer.pointee
    }

    /// Accessibility uses top-left-origin coordinates relative to the primary display.
    private static func flip(_ rect: CGRect) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }
}

/// Borderless panel that takes keyboard focus without activating Nemo, so the target app stays frontmost.
private final class CursorAIPanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: CursorAIController.width, height: 56),
                   styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
                   backing: .buffered, defer: true)
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isFloatingPanel = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// The prompt's state: a short conversation whose first message carries the selection.
@MainActor @Observable
final class CursorAISession {
    var input = ""
    private(set) var selection: String?
    private(set) var appName: String?
    /// Bumped on every show so the field takes focus again.
    private(set) var generation = 0
    let conversation = AIConversation(system: CursorPrompt.systemPrompt, allowsTools: false)
    @ObservationIgnored var close: () -> Void = {}
    @ObservationIgnored var insert: (String) -> Void = { _ in }

    func start(selection: String?, appName: String?) {
        conversation.reset()
        conversation.model = nil
        input = ""
        self.selection = selection
        self.appName = appName
        generation += 1
    }

    var answer: String? {
        conversation.lastAnswer.map(CursorPrompt.insertableText).flatMap { $0.isEmpty ? nil : $0 }
    }

    var canInsert: Bool { !conversation.isStreaming && answer != nil }

    /// ↵: asks (or refines) when something is typed, otherwise inserts the finished answer.
    func submit() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            if canInsert, let answer { insert(answer) }
            return
        }
        let message = conversation.messages.isEmpty ? CursorPrompt.message(instruction: text, selection: selection) : text
        input = ""
        conversation.ask(message)
    }

    func copyAnswer() {
        guard let answer else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(answer, forType: .string)
        close()
        HUD.show("Copied answer", symbol: "doc.on.doc.fill")
    }

    /// Esc stops a streaming answer first, then closes.
    func cancel() {
        if conversation.isStreaming {
            conversation.stop()
        } else {
            close()
        }
    }

    func stop() {
        conversation.stop()
    }
}

struct CursorAIView: View {
    @Bindable var session: CursorAISession
    let heightChanged: (CGFloat) -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .foregroundStyle(LauncherTheme.accent)
                    .font(.system(size: 15, weight: .medium))
                TextField(placeholder, text: $session.input)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .focused($focused)
                    .onSubmit(session.submit)
                if session.conversation.isStreaming {
                    ProgressView().controlSize(.small)
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 48)

            if let error = session.conversation.error {
                Divider().opacity(0.5)
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(14)
            } else if let answer = session.answer {
                Divider().opacity(0.5)
                ScrollView {
                    Text(answer)
                        .font(.system(size: 13))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                }
                .frame(maxHeight: 260)
                .fixedSize(horizontal: false, vertical: true)
                Divider().opacity(0.5)
                footer
            } else if let selection = session.selection {
                Divider().opacity(0.5)
                Text("Selection: \(selection)")
                    .lineLimit(2)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
            }
        }
        .frame(width: CursorAIController.width)
        .background(LauncherTheme.Gloss())
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heightChanged($0) }
        .onExitCommand(perform: session.cancel)
        .onAppear { focused = true }
        .onChange(of: session.generation) { focused = true }
    }

    private var placeholder: String {
        if session.answer != nil, !session.conversation.isStreaming { return "Refine, or press ↵ to insert" }
        return session.selection == nil ? "Ask AI to write…" : "Ask AI to edit the selection…"
    }

    private var footer: some View {
        HStack(spacing: 14) {
            Text(session.conversation.modelName)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Copy", action: session.copyAnswer)
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(!session.canInsert)
            Button(session.selection == nil ? "Insert ↵" : "Replace ↵") {
                if let answer = session.answer { session.insert(answer) }
            }
            .disabled(!session.canInsert)
        }
        .buttonStyle(.borderless)
        .font(.caption)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}
