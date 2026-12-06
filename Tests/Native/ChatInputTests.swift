import AppKit
import NemoCore

@main
struct NativeInputTests {
    @MainActor
    static func main() async throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let originalArguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(originalArguments, forName: UserDefaults.argumentDomain) }
        var arguments = originalArguments
        for browser in BrowserDefinition.all { arguments[Preferences.Key.browserEnabled(browser.id)] = false }
        defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        precondition(Preferences.enabledBrowsers.isEmpty)
        arguments[Preferences.Key.browserEnabled("safari")] = true
        defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        precondition(Preferences.enabledBrowsers.map(\.id) == ["safari"])
        arguments[Preferences.Key.browserEnabled("safari")] = false
        defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        let tabs = BrowserTabsService.shared
        tabs.accessChanged()
        await tabs.refresh(maxAge: 0)
        precondition(tabs.tabs.isEmpty && tabs.deniedBrowsers.isEmpty)
        let disabledTab = await tabs.activeTab(preferring: "com.apple.Safari")
        precondition(disabledTab == nil)

        let editor = ChatInput.Editor()
        var sends = 0
        editor.canSend = true
        editor.send = { sends += 1 }
        func key(_ code: UInt16 = 36, flags: NSEvent.ModifierFlags = [], repeating: Bool = false) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 1,
                             windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                             isARepeat: repeating, keyCode: code)!
        }
        editor.string = "hello"
        editor.keyDown(with: key())
        precondition(sends == 1 && editor.string == "hello")
        editor.keyDown(with: key(76))
        precondition(sends == 2)
        editor.keyDown(with: key(repeating: true))
        precondition(sends == 2)
        editor.canSend = false
        editor.keyDown(with: key())
        precondition(sends == 2 && editor.string == "hello")
        editor.canSend = true
        editor.setSelectedRange(NSRange(location: 2, length: 0))
        editor.keyDown(with: key(flags: .shift))
        precondition(editor.string == "he\nllo" && sends == 2, "Shift-Return must insert at the caret")
        editor.setSelectedRange(NSRange(location: 3, length: 0))
        editor.keyDown(with: key(flags: .option))
        precondition(editor.string == "he\n\nllo" && sends == 2, "Option-Return must insert at the caret")
        var queued = 0
        editor.queue = { queued += 1 }
        editor.keyDown(with: key(flags: .option))
        precondition(queued == 1 && editor.string == "he\n\nllo" && sends == 2)
        editor.keyDown(with: key(flags: .option, repeating: true))
        precondition(queued == 1, "A repeated Option-Return must not queue another message")
        editor.canSend = false
        editor.keyDown(with: key(flags: .option))
        precondition(queued == 1)
        editor.canSend = true
        editor.setMarkedText("한", selectedRange: NSRange(location: 1, length: 0),
                             replacementRange: NSRange(location: 0, length: 0))
        precondition(editor.hasMarkedText())
        editor.keyDown(with: key())
        precondition(sends == 2, "IME confirmation must not send")
        editor.keyDown(with: key(flags: .option))
        precondition(queued == 1, "IME confirmation must not queue")
        editor.unmarkText()
        var cancellations = 0
        editor.cancelEdit = { cancellations += 1 }
        editor.keyDown(with: key(53))
        precondition(cancellations == 1)
        var autocompleteKeys: [UInt16] = []
        editor.handleKey = { code in autocompleteKeys.append(code); return [125, 126, 36, 53].contains(code) }
        editor.keyDown(with: key(125))
        editor.keyDown(with: key(126))
        editor.keyDown(with: key(36))
        editor.keyDown(with: key(53))
        precondition(autocompleteKeys == [125, 126, 36, 53] && sends == 2 && cancellations == 1)

        for mailbox in MailMailbox.allCases {
            for query in [nil, "invoice \"2026\""] as [String?] {
                let source = MailScript.searchScript(query: query, mailbox: mailbox, unreadOnly: query != nil, limit: 20)
                var error: NSDictionary?
                precondition(NSAppleScript(source: source)!.compileAndReturnError(&error), "\(String(describing: error))")
            }
            var error: NSDictionary?
            precondition(NSAppleScript(source: MailScript.readScript(.init(mailbox: mailbox, id: 1)))!
                .compileAndReturnError(&error), "\(String(describing: error))")
        }
        print("Native Return, keypad Enter, repeat, streaming, caret newline, IME and browser opt-in checks passed; 15 Mail scripts compiled without execution.")
    }
}
