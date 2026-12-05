import Foundation
import Testing
@testable import NemoCore

@Suite struct AppleScriptSupportTests {
    @Test func literalEscapesQuotesAndBackslashes() {
        #expect(AppleScriptString.literal("plain") == "\"plain\"")
        #expect(AppleScriptString.literal("say \"hi\"") == "\"say \\\"hi\\\"\"")
        #expect(AppleScriptString.literal("a\\b") == "\"a\\\\b\"")
        // A quote can't close the literal and start a command.
        #expect(AppleScriptString.literal("\" & (do shell script \"x\") & \"") == "\"\\\" & (do shell script \\\"x\\\") & \\\"\"")
    }

    @Test func literalJoinsLinesAndStripsNulls() {
        #expect(AppleScriptString.literal("a\nb") == "(\"a\" & linefeed & \"b\")")
        #expect(AppleScriptString.literal("a\r\nb\rc") == "(\"a\" & linefeed & \"b\" & linefeed & \"c\")")
        #expect(AppleScriptString.literal("a\0b") == "\"ab\"")
        #expect(AppleScriptString.literal("") == "\"\"")
        #expect(AppleScriptString.literal("a\n") == "(\"a\" & linefeed & \"\")")
    }

    @Test func failureMessages() {
        #expect(AppleScriptFailure.message(for: "execution error: Not authorized to send Apple events to Mail. (-1743)", app: "Mail")
            .contains("Automation"))
        #expect(AppleScriptFailure.message(for: "Mail got an error: AppleEvent timed out. (-1712)", app: "Mail")
            == "Mail didn't respond in time.")
        let js = AppleScriptFailure.message(
            for: "You must enable 'Allow JavaScript from Apple Events' in the Developer section of Safari Settings to use 'do JavaScript'. (8)",
            app: "Safari")
        #expect(js.contains("Allow JavaScript from Apple Events"))
        #expect(AppleScriptFailure.message(for: "  \n", app: "Notes") == "Notes couldn't complete the request.")
        #expect(AppleScriptFailure.message(for: "execution error: No Notes folder named Work. (-2700)", app: "Notes")
            == "No Notes folder named Work. (-2700)")
        #expect(AppleScriptFailure.message(for: String(repeating: "x", count: 1_000), app: "Notes").count == 300)
    }

    @Test func recordsParse() {
        let f = AppleScriptRecords.fieldSeparator, r = AppleScriptRecords.recordSeparator
        #expect(AppleScriptRecords.parse("") == [])
        #expect(AppleScriptRecords.parse("\n") == [])
        #expect(AppleScriptRecords.parse("a\(f)b\(r)c\(f)d\n") == [["a", "b"], ["c", "d"]])
        #expect(AppleScriptRecords.parse("only") == [["only"]])
    }
}

@Suite struct NotesScriptTests {
    private let note = "x-coredata://D7F08FB9-0000-0000-0000-000000000000/ICNote/p9255"

    @Test func idValidation() {
        #expect(NotesScript.isValidID(note))
        #expect(!NotesScript.isValidID("p9255"))
        #expect(!NotesScript.isValidID("x-coredata://a\nb"))
        #expect(!NotesScript.isValidID("x-coredata://" + String(repeating: "a", count: 400)))
    }

    @Test func searchScriptShape() {
        let script = NotesScript.searchScript(query: "invoice \"2026\"", folder: nil, limit: 5)
        #expect(script.contains("tell application id \"com.apple.Notes\""))
        #expect(script.contains("every note whose plaintext contains \"invoice \\\"2026\\\"\""))
        #expect(script.contains("folderName is not \"Recently Deleted\""))
        #expect(script.contains("seen does not contain nid"))
        #expect(script.contains("kept >= 5"))
        #expect(!script.contains("first folder whose name"))
    }

    @Test func searchScriptScopedToFolder() {
        let script = NotesScript.searchScript(query: nil, folder: "Work", limit: 0)
        #expect(script.contains("first folder whose name is \"Work\""))
        #expect(script.contains("every note of f"))
        #expect(!script.contains("plaintext contains"))
        #expect(!script.contains("folderName is not"))
        #expect(script.contains("kept >= 1"))
    }

    @Test func summariesAndNoteParse() {
        let f = AppleScriptRecords.fieldSeparator, r = AppleScriptRecords.recordSeparator
        let output = "\(note)\(f)Groceries\(f)Notes\(f)2026-10-06T17:04:04\(r)bad\(f)x\(f)y\(f)z\(r)\(note)\(f)short"
        let summaries = NotesScript.parseSummaries(output)
        #expect(summaries == [NoteSummary(id: note, title: "Groceries", folder: "Notes", modified: "2026-10-06T17:04:04")])

        let read = "\(note)\(f)Groceries\(f)Notes\(f)2026-10-06T17:04:04\(f)Groceries\nmilk \(f) eggs\n"
        let content = NotesScript.parseNote(read)
        #expect(content?.summary.title == "Groceries")
        #expect(content?.text == "Groceries\nmilk \(f) eggs")
        #expect(NotesScript.parseNote("nothing") == nil)
    }

    @Test func readCreateAppend() {
        #expect(NotesScript.readScript(id: note).contains("note id \"\(note)\""))
        let create = NotesScript.createScript(title: "Plan <1>", body: "line one\n\nline & two", folder: nil)
        #expect(create.contains("make new note with properties"))
        #expect(!create.contains(" at f"))
        #expect(create.contains("<h1>Plan &lt;1&gt;</h1>"))
        #expect(create.contains("<div><br></div>"))
        #expect(create.contains("line &amp; two"))
        let inFolder = NotesScript.createScript(title: "T", body: "b", folder: "Work")
        #expect(inFolder.contains("make new note at f"))
        #expect(inFolder.contains("No Notes folder named"))
        let append = NotesScript.appendScript(id: note, text: "more")
        #expect(append.contains("set body of n to (body of n) & "))
        #expect(append.contains("<div>more</div>"))
        #expect(!append.contains("<h1>"))
    }

    @Test func htmlEscapesMarkup() {
        #expect(NotesScript.html(title: "A", body: "<script>") == "<div><h1>A</h1></div><div>&lt;script&gt;</div>")
        #expect(NotesScript.html(title: nil, body: "x") == "<div>x</div>")
    }
}

@Suite struct MailScriptTests {
    @Test func messageRefParsing() {
        #expect(MailMessageRef("inbox:79954") == MailMessageRef(mailbox: .inbox, id: 79954))
        #expect(MailMessageRef(" Sent:12 ") == MailMessageRef(mailbox: .sent, id: 12))
        #expect(MailMessageRef("42") == MailMessageRef(mailbox: .inbox, id: 42))
        #expect(MailMessageRef("inbox:0") == nil)
        #expect(MailMessageRef("inbox:-3") == nil)
        #expect(MailMessageRef("outbox:3") == nil)
        #expect(MailMessageRef("inbox:abc") == nil)
        #expect(MailMessageRef("") == nil)
        #expect(MailMessageRef(mailbox: .drafts, id: 7).description == "drafts:7")
        #expect(MailMessageRef("trash:9")?.description == "trash:9")
    }

    @Test func searchScriptNeverFiltersOnBody() {
        let script = MailScript.searchScript(query: "invoice", mailbox: .inbox, unreadOnly: true, limit: 10)
        #expect(script.contains("tell application id \"com.apple.mail\""))
        #expect(script.contains("every message of inbox whose (read status is false) and (subject contains \"invoice\" or sender contains \"invoice\")"))
        #expect(!script.contains("content contains"))
        #expect(script.contains("if total > 10 then set total to 10"))
    }

    @Test func searchScriptWithoutFiltersTakesTheNewest() {
        let script = MailScript.searchScript(query: nil, mailbox: .sent, unreadOnly: false, limit: 7)
        #expect(script.contains("set available to count of messages of sent mailbox"))
        #expect(script.contains("if available > 7 then set available to 7"))
        #expect(script.contains("if available > 0 then set found to messages 1 thru available of sent mailbox"))
        #expect(!script.contains("whose"))
        #expect(MailScript.searchScript(query: "", mailbox: .inbox, unreadOnly: false, limit: 0).contains("if available > 1 then set available to 1"))
        #expect(MailScript.searchScript(query: nil, mailbox: .inbox, unreadOnly: false, limit: 100).contains("if available > 50 then set available to 50"))
    }

    @Test func countsOnlyEnabledAccounts() {
        #expect(MailScript.enabledAccountCountScript.contains("count of (every account whose enabled is true)"))
        #expect(MailScript.noEnabledAccountsMessage.contains("Mail › Settings › Accounts"))
    }

    @Test func parsesSummariesAndMessages() {
        let f = AppleScriptRecords.fieldSeparator, r = AppleScriptRecords.recordSeparator
        let output = "123\(f)Invoice\(f)Ann <ann@x.com>\(f)2026-10-06T09:00:00\(f)false\(f)Personal\(r)oops\(f)a\(f)b\(f)c\(f)d\(f)e\(r)9\(f)short"
        let summaries = MailScript.parseSummaries(output, mailbox: .inbox)
        #expect(summaries.count == 1)
        #expect(summaries[0].ref.description == "inbox:123")
        #expect(summaries[0].isRead == false)
        #expect(summaries[0].account == "Personal")

        let read = "123\(f)Invoice\(f)Ann\(f)2026-10-06T09:00:00\(f)bob@y.com, cy@z.com\(f)Hello\(f)there\n"
        let message = MailScript.parseMessage(read, mailbox: .sent)
        #expect(message?.ref.description == "sent:123")
        #expect(message?.recipients == "bob@y.com, cy@z.com")
        #expect(message?.text == "Hello\(f)there")
        #expect(MailScript.parseMessage("junk", mailbox: .inbox) == nil)
    }

    @Test func readAndReplyScripts() {
        let ref = MailMessageRef(mailbox: .sent, id: 55)
        #expect(MailScript.readScript(ref).contains("first message of sent mailbox whose id is 55"))
        #expect(MailScript.readScript(ref).contains("text 1 thru \(MailScript.maxBodyLength)"))
        #expect(MailScript.readScript(ref).contains("set bodyText to content of m"))
        #expect(!MailScript.readScript(ref).contains("set bodyText to \"\""))
        let reply = MailScript.replyDraftScript(ref, body: "Thanks", replyAll: true)
        #expect(reply.contains("reply m with opening window and reply to all"))
        #expect(!reply.contains("send "))
        #expect(MailScript.replyDraftScript(ref, body: "x", replyAll: false).contains("reply m with opening window\n"))
    }

    @Test func draftNeverSendsButSendDoes() {
        let draft = MailScript.draftScript(to: ["a@b.com"], cc: ["c@d.com"], subject: "Hi \"there\"", body: "Body\nline")
        #expect(draft.contains("make new outgoing message"))
        #expect(draft.contains("visible:true"))
        #expect(draft.contains("make new to recipient at end of to recipients with properties {address:\"a@b.com\"}"))
        #expect(draft.contains("make new cc recipient at end of cc recipients with properties {address:\"c@d.com\"}"))
        #expect(draft.contains("subject:\"Hi \\\"there\\\"\""))
        #expect(!draft.contains("send m"))
        let send = MailScript.sendScript(to: ["a@b.com"], cc: [], subject: "S", body: "B")
        #expect(send.contains("visible:false"))
        #expect(send.contains("send m"))
    }

    @Test func addressValidation() {
        #expect(MailScript.parseAddresses("a@b.com") == ["a@b.com"])
        #expect(MailScript.parseAddresses("a@b.com, c@d.org; e@f.io") == ["a@b.com", "c@d.org", "e@f.io"])
        #expect(MailScript.parseAddresses("") == [])
        #expect(MailScript.parseAddresses("Ann <a@b.com>") == nil)
        #expect(MailScript.parseAddresses("a@b") == nil)
        #expect(MailScript.parseAddresses("a b@c.com") == nil)
        #expect(MailScript.parseAddresses("@b.com") == nil)
        #expect(MailScript.parseAddresses("a@b@c.com") == nil)
        #expect(MailScript.parseAddresses("a@.com") == nil)
        #expect(MailScript.parseAddresses("a\"@b.com") == nil)
    }
}
