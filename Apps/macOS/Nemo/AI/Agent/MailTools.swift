import Foundation
import NemoAI
import NemoAgent
import NemoCore

private let mailApp = "Mail"
private let mailboxNames = MailMailbox.allCases.map(\.rawValue)

private func mailRef(_ text: String) throws -> MailMessageRef {
    guard let ref = MailMessageRef(text) else { throw ToolError("“\(text)” isn't a mail reference. Use a ref from mail_read, like inbox:12345.") }
    return ref
}

private func addresses(_ arguments: JSONValue, _ key: String, required: Bool) throws -> [String] {
    guard let text = arguments.optionalString(key), !text.trimmingCharacters(in: .whitespaces).isEmpty else {
        if required { throw ToolError("“\(key)” needs at least one email address.") }
        return []
    }
    guard let parsed = MailScript.parseAddresses(text) else {
        throw ToolError("“\(key)” must be plain email addresses separated by commas, like ana@example.com, bo@example.com.")
    }
    return parsed
}

struct MailReadTool: AgentTool {
    let name = "mail_read"
    let title = "Mail"
    let description = "Searches the user's Apple Mail by subject and sender (not message bodies), newest first, or lists recent messages when no query is given; pass ref instead to read one message in full. Search returns each message's ref, subject, sender and date. Long messages are truncated."
    let risk = ToolRisk.read
    let untrustedOutput = true
    var parameters: JSONValue {
        toolSchema([
            "query": stringProperty("Text to look for in the subject or sender. Omit to list recent messages."),
            "ref": stringProperty("A message ref from an earlier search, like inbox:12345. Pass it to read that message instead of searching."),
            "mailbox": stringProperty("Which mailbox to search. Default inbox.", values: mailboxNames),
            "unread_only": boolProperty("Only unread messages. Default false."),
            "limit": numberProperty("Maximum messages to return when searching, 1–50. Default 20."),
        ])
    }

    func run(_ arguments: JSONValue) async throws -> String {
        if let text = arguments.optionalString("ref") { return try await read(text) }
        return try await search(arguments)
    }

    private func search(_ arguments: JSONValue) async throws -> String {
        let mailbox: MailMailbox
        if let name = arguments.optionalString("mailbox") {
            guard let parsed = MailMailbox(rawValue: name.lowercased()) else {
                throw ToolError("Unknown mailbox “\(name)”. Use inbox, sent, drafts, junk or trash.")
            }
            mailbox = parsed
        } else {
            mailbox = .inbox
        }
        let script = MailScript.searchScript(
            query: arguments.optionalString("query"),
            mailbox: mailbox,
            unreadOnly: arguments["unread_only"]?.bool ?? false,
            limit: arguments.clampedInt("limit", default: 20, in: 1...50)
        )
        let messages = MailScript.parseSummaries(try await runScript(script, app: mailApp, timeout: 30), mailbox: mailbox)
        if messages.isEmpty {
            let enabled = try await runScript(MailScript.enabledAccountCountScript, app: mailApp, timeout: 10)
            if Int(enabled.trimmingCharacters(in: .whitespacesAndNewlines)) == 0 { throw ToolError(MailScript.noEnabledAccountsMessage) }
            return "No messages found."
        }
        return messages.map { message in
            var line = "- \(message.isRead ? "" : "(unread) ")\(message.subject.isEmpty ? "(no subject)" : message.subject) — from \(message.sender) [ref: \(message.ref)]"
            if !message.received.isEmpty { line += " — \(message.received)" }
            return line
        }.joined(separator: "\n")
    }

    private func read(_ text: String) async throws -> String {
        let ref = try mailRef(text)
        let output = try await runScript(MailScript.readScript(ref), app: mailApp, timeout: 20)
        guard let message = MailScript.parseMessage(output, mailbox: ref.mailbox) else { throw ToolError("Couldn't read that message.") }
        var header = "Subject: \(message.subject)\nFrom: \(message.sender)"
        if !message.recipients.isEmpty { header += "\nTo: \(message.recipients)" }
        if !message.received.isEmpty { header += "\nDate: \(message.received)" }
        return header + "\n\n" + capped(message.text, to: MailScript.maxBodyLength)
    }
}

struct MailDraftTool: AgentTool {
    let name = "mail_draft"
    let title = "Draft Email"
    let description = "Opens a draft email in Mail for the user to review and send. Without ref it drafts a new message from to, subject and body; with ref it drafts a reply to that message, with your text above the quoted original. Never sends anything. Prefer this over send_mail."
    let risk = ToolRisk.write
    var parameters: JSONValue {
        toolSchema([
            "body": stringProperty("The message text."),
            "to": stringProperty("Recipient email addresses, separated by commas. For a new message; may be empty."),
            "cc": stringProperty("Cc email addresses, separated by commas. For a new message."),
            "subject": stringProperty("The subject line. Required for a new message."),
            "ref": stringProperty("A message ref from mail_read, like inbox:12345. Pass it to reply to that message."),
            "reply_all": boolProperty("When replying, reply to everyone on the message. Default false."),
        ], required: ["body"])
    }

    func summary(for arguments: JSONValue) -> String {
        let body = excerpt(arguments.optionalString("body") ?? "")
        if let ref = arguments.optionalString("ref") {
            let all = arguments["reply_all"]?.bool == true ? " to all" : ""
            return "Draft a reply\(all) to \(ref) in Mail (not sent)\n\n" + body
        }
        var lines = ["Draft email in Mail (not sent)"]
        if let to = arguments.optionalString("to") { lines.append("To: \(to)") }
        lines.append("Subject: \(arguments.optionalString("subject") ?? "?")")
        lines.append("\n" + body)
        return lines.joined(separator: "\n")
    }

    func run(_ arguments: JSONValue) async throws -> String {
        let body = try arguments.requiredString("body")
        if let text = arguments.optionalString("ref") { return try await reply(to: text, body: body, arguments) }
        let to = try addresses(arguments, "to", required: false)
        let cc = try addresses(arguments, "cc", required: false)
        let subject = try arguments.requiredString("subject")
        _ = try await runScript(MailScript.draftScript(to: to, cc: cc, subject: subject, body: body), app: mailApp, timeout: 20)
        return "Opened a draft titled “\(subject)” in Mail. It has not been sent; the user can review and send it."
    }

    private func reply(to text: String, body: String, _ arguments: JSONValue) async throws -> String {
        let script = MailScript.replyDraftScript(try mailRef(text), body: body, replyAll: arguments["reply_all"]?.bool ?? false)
        let subject = try await runScript(script, app: mailApp, timeout: 20).trimmingCharacters(in: .whitespacesAndNewlines)
        return "Opened a reply draft “\(subject)” in Mail. It has not been sent; the user can review and send it."
    }
}

struct SendMailTool: AgentTool {
    let name = "send_mail"
    let title = "Send Email"
    let description = "Sends an email immediately from Mail. This can't be undone, and the user is always asked first. Use mail_draft unless the user explicitly asked you to send."
    let risk = ToolRisk.destructive
    var parameters: JSONValue {
        toolSchema([
            "to": stringProperty("Recipient email addresses, separated by commas."),
            "cc": stringProperty("Cc email addresses, separated by commas."),
            "subject": stringProperty("The subject line."),
            "body": stringProperty("The message text."),
        ], required: ["to", "subject", "body"])
    }

    func summary(for arguments: JSONValue) -> String {
        var lines = ["Send an email now", "To: \(arguments.optionalString("to") ?? "?")"]
        if let cc = arguments.optionalString("cc"), !cc.isEmpty { lines.append("Cc: \(cc)") }
        lines.append("Subject: \(arguments.optionalString("subject") ?? "?")")
        lines.append("\n" + excerpt(arguments.optionalString("body") ?? "", limit: 1_000))
        return lines.joined(separator: "\n")
    }

    func run(_ arguments: JSONValue) async throws -> String {
        let to = try addresses(arguments, "to", required: true)
        let cc = try addresses(arguments, "cc", required: false)
        let subject = try arguments.requiredString("subject")
        let body = try arguments.requiredString("body")
        _ = try await runScript(MailScript.sendScript(to: to, cc: cc, subject: subject, body: body), app: mailApp, timeout: 30)
        return "Sent “\(subject)” to \(to.joined(separator: ", "))."
    }
}
