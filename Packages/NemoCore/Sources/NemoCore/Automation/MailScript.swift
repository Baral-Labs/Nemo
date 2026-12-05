import Foundation

/// The mailboxes Nemo reads from. Mail exposes these as combined mailboxes across every account.
public enum MailMailbox: String, Sendable, CaseIterable {
    case inbox
    case sent
    case drafts
    case junk
    case trash

    /// How the mailbox is named inside a `tell application "Mail"` block.
    var scriptName: String {
        switch self {
        case .inbox: "inbox"
        case .sent: "sent mailbox"
        case .drafts: "drafts mailbox"
        case .junk: "junk mailbox"
        case .trash: "trash mailbox"
        }
    }
}

/// A printable handle for one message, like `inbox:79954`. Models copy these verbatim from a search to a read.
public struct MailMessageRef: Sendable, Equatable, CustomStringConvertible {
    public let mailbox: MailMailbox
    public let id: Int

    public init(mailbox: MailMailbox, id: Int) {
        self.mailbox = mailbox
        self.id = id
    }

    public var description: String { "\(mailbox.rawValue):\(id)" }

    /// Accepts `inbox:123`, or a bare number which means the inbox.
    public init?(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: ":", maxSplits: 1).map(String.init)
        if parts.count == 2 {
            guard let mailbox = MailMailbox(rawValue: parts[0].lowercased()), let id = Int(parts[1]), id > 0 else { return nil }
            self.init(mailbox: mailbox, id: id)
        } else if parts.count == 1, let id = Int(parts[0]), id > 0 {
            self.init(mailbox: .inbox, id: id)
        } else {
            return nil
        }
    }
}

public struct MailSummary: Sendable, Equatable {
    public let ref: MailMessageRef
    public let subject: String
    public let sender: String
    public let received: String
    public let isRead: Bool
    public let account: String
}

public struct MailContent: Sendable, Equatable {
    public let ref: MailMessageRef
    public let subject: String
    public let sender: String
    public let received: String
    public let recipients: String
    public let text: String
}

/// AppleScript for Apple Mail. Searches match subjects and senders only: filtering on message bodies makes
/// Mail grind for minutes on a large mailbox.
public enum MailScript {
    static let bundleIdentifier = "com.apple.mail"

    /// Longest message body read back, in characters.
    public static let maxBodyLength = 20_000

    /// One record per message, newest first: id, subject, sender, received date, read flag, account.
    public static func searchScript(query: String?, mailbox: MailMailbox, unreadOnly: Bool, limit: Int) -> String {
        let cap = min(max(limit, 1), 50)
        var conditions: [String] = []
        if unreadOnly { conditions.append("(read status is false)") }
        if let query, !query.isEmpty {
            let text = AppleScriptString.literal(query)
            conditions.append("(subject contains \(text) or sender contains \(text))")
        }
        // `messages 1 thru n` fails when the mailbox holds fewer than n messages, so the range is clamped first.
        let selection: String
        if conditions.isEmpty {
            selection = """
                set found to {}
                set available to count of messages of \(mailbox.scriptName)
                if available > \(cap) then set available to \(cap)
                if available > 0 then set found to messages 1 thru available of \(mailbox.scriptName)
            """
        } else {
            selection = "    set found to every message of \(mailbox.scriptName) whose \(conditions.joined(separator: " and "))"
        }
        return """
        \(AppleScriptRecords.prelude)
        tell application id "\(bundleIdentifier)"
        \(selection)
            set total to count of found
            if total > \(cap) then set total to \(cap)
            repeat with i from 1 to total
                set m to item i of found
                set d to ""
                try
                    set d to (date received of m) as «class isot» as string
                end try
                set accountName to ""
                try
                    set accountName to name of account of mailbox of m
                end try
                set end of out to ((id of m) as text) & fs & (subject of m) & fs & (sender of m) & fs & d & fs & ((read status of m) as text) & fs & accountName
            end repeat
        end tell
        \(AppleScriptRecords.epilogue)
        """
    }

    /// How many accounts are switched on in Mail. With none, every mailbox reads as empty.
    public static let enabledAccountCountScript = """
    tell application id "\(bundleIdentifier)" to return (count of (every account whose enabled is true)) as text
    """

    public static let noEnabledAccountsMessage =
        "Mail has no accounts turned on, so there are no messages to read. Turn an account on in Mail › Settings › Accounts."

    public static func parseSummaries(_ output: String, mailbox: MailMailbox) -> [MailSummary] {
        AppleScriptRecords.parse(output).compactMap { fields in
            guard fields.count >= 6, let id = Int(fields[0]), id > 0 else { return nil }
            return MailSummary(
                ref: MailMessageRef(mailbox: mailbox, id: id),
                subject: fields[1],
                sender: fields[2],
                received: fields[3],
                isRead: fields[4] == "true",
                account: fields[5]
            )
        }
    }

    /// Id, subject, sender, received date, recipients, then the body.
    public static func readScript(_ ref: MailMessageRef) -> String {
        """
        set fs to character id 31
        tell application id "\(bundleIdentifier)"
            set m to first message of \(ref.mailbox.scriptName) whose id is \(ref.id)
            set d to ""
            try
                set d to (date received of m) as «class isot» as string
            end try
            set toList to ""
            try
                set AppleScript's text item delimiters to ", "
                set toList to (address of every to recipient of m) as text
                set AppleScript's text item delimiters to ""
            end try
            set bodyText to content of m
            if (length of bodyText) > \(maxBodyLength) then set bodyText to text 1 thru \(maxBodyLength) of bodyText
            return ((id of m) as text) & fs & (subject of m) & fs & (sender of m) & fs & d & fs & toList & fs & bodyText
        end tell
        """
    }

    public static func parseMessage(_ output: String, mailbox: MailMailbox) -> MailContent? {
        let fields = output.trimmingCharacters(in: .newlines).components(separatedBy: AppleScriptRecords.fieldSeparator)
        guard fields.count >= 6, let id = Int(fields[0]), id > 0 else { return nil }
        return MailContent(
            ref: MailMessageRef(mailbox: mailbox, id: id),
            subject: fields[1],
            sender: fields[2],
            received: fields[3],
            recipients: fields[4],
            text: fields[5...].joined(separator: AppleScriptRecords.fieldSeparator)
        )
    }

    /// Opens a new message window for the user to review. Nothing is sent.
    public static func draftScript(to: [String], cc: [String], subject: String, body: String) -> String {
        """
        tell application id "\(bundleIdentifier)"
            set m to make new outgoing message with properties {subject:\(AppleScriptString.literal(subject)), content:\(AppleScriptString.literal(body)), visible:true}
            tell m
        \(recipientLines(to: to, cc: cc))
            end tell
            activate
            return subject of m
        end tell
        """
    }

    /// Opens a reply to `ref` with `body` above the quoted original. Nothing is sent.
    public static func replyDraftScript(_ ref: MailMessageRef, body: String, replyAll: Bool) -> String {
        let all = replyAll ? " and reply to all" : ""
        return """
        tell application id "\(bundleIdentifier)"
            set m to first message of \(ref.mailbox.scriptName) whose id is \(ref.id)
            set r to reply m with opening window\(all)
            set content of r to \(AppleScriptString.literal(body)) & linefeed & linefeed & (content of r)
            activate
            return subject of r
        end tell
        """
    }

    /// Sends right away. Callers must have the user's approval.
    public static func sendScript(to: [String], cc: [String], subject: String, body: String) -> String {
        """
        tell application id "\(bundleIdentifier)"
            set m to make new outgoing message with properties {subject:\(AppleScriptString.literal(subject)), content:\(AppleScriptString.literal(body)), visible:false}
            tell m
        \(recipientLines(to: to, cc: cc))
            end tell
            send m
            return subject of m
        end tell
        """
    }

    /// Splits "a@b.com, c@d.com" into addresses, or returns nil if any entry isn't a plain address.
    public static func parseAddresses(_ text: String) -> [String]? {
        let parts = text
            .components(separatedBy: CharacterSet(charactersIn: ",;"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard parts.allSatisfy(isPlainAddress) else { return nil }
        return parts
    }

    static func isPlainAddress(_ address: String) -> Bool {
        let forbidden = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"<>(),;\\"))
        guard address.count <= 254, address.rangeOfCharacter(from: forbidden) == nil else { return false }
        let halves = address.split(separator: "@", omittingEmptySubsequences: false)
        return halves.count == 2 && !halves[0].isEmpty && halves[1].contains(".") && !halves[1].hasPrefix(".") && !halves[1].hasSuffix(".")
    }

    private static func recipientLines(to: [String], cc: [String]) -> String {
        let lines = to.map { "make new to recipient at end of to recipients with properties {address:\(AppleScriptString.literal($0))}" }
            + cc.map { "make new cc recipient at end of cc recipients with properties {address:\(AppleScriptString.literal($0))}" }
        return lines.map { "        " + $0 }.joined(separator: "\n")
    }
}
