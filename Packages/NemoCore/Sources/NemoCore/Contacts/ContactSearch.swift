import Foundation

/// A phone number or email address with its localized label ("mobile", "work", …).
public struct LabeledValue: Sendable, Hashable {
    public var label: String?
    public var value: String
    /// Where activating the value goes, when it isn't derived from the value itself (e.g. a social profile URL).
    public var link: String?

    public init(_ value: String, label: String? = nil, link: String? = nil) {
        self.value = value
        self.label = label?.isEmpty == true ? nil : label
        self.link = link?.isEmpty == true ? nil : link
    }
}

/// A contact loaded from the platform address book.
public struct ContactCandidate: Sendable, Hashable {
    public var id: String
    public var givenName: String
    public var familyName: String
    public var nickname: String
    public var organization: String
    public var emails: [LabeledValue]
    public var phones: [LabeledValue]
    public var jobTitle: String
    public var department: String
    /// Formatted postal addresses (may span several lines).
    public var addresses: [LabeledValue]
    public var urls: [LabeledValue]
    public var socialProfiles: [LabeledValue]
    public var birthday: DateComponents?
    /// Name formatted by the platform for the user's name order; derived from the other fields when absent.
    public var displayName: String

    public init(
        id: String,
        givenName: String = "",
        familyName: String = "",
        nickname: String = "",
        organization: String = "",
        emails: [LabeledValue] = [],
        phones: [LabeledValue] = [],
        jobTitle: String = "",
        department: String = "",
        addresses: [LabeledValue] = [],
        urls: [LabeledValue] = [],
        socialProfiles: [LabeledValue] = [],
        birthday: DateComponents? = nil,
        displayName: String? = nil
    ) {
        self.id = id
        self.givenName = givenName
        self.familyName = familyName
        self.nickname = nickname
        self.organization = organization
        self.emails = emails
        self.phones = phones
        self.jobTitle = jobTitle
        self.department = department
        self.addresses = addresses
        self.urls = urls
        self.socialProfiles = socialProfiles
        self.birthday = birthday
        let fallback = [givenName, familyName].filter { !$0.isEmpty }.joined(separator: " ")
        let options = [displayName ?? "", fallback, organization, emails.first?.value ?? "", phones.first?.value ?? ""]
        self.displayName = options.first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? "No Name"
    }

    /// Up to two initials for an avatar placeholder.
    public var initials: String {
        let parts = [givenName, familyName].filter { !$0.isEmpty }
        let source = parts.isEmpty ? displayName.split(separator: " ").map(String.init) : parts
        return source.prefix(2).compactMap { $0.first.map { String($0).uppercased() } }.joined()
    }

    /// "Job Title, Department · Organization" for a card header.
    public var role: String? {
        let position = [jobTitle, department].filter { !$0.isEmpty }.joined(separator: ", ")
        let parts = [position, organization == displayName ? "" : organization].filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Organization (when it isn't already the title) and the primary email or phone.
    public var subtitle: String? {
        let parts = [organization, emails.first?.value ?? phones.first?.value ?? ""]
            .filter { !$0.isEmpty && $0 != displayName }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    public var searchItem: SearchItem {
        SearchItem(
            stableKey: "contact:\(id)",
            title: displayName,
            subtitle: subtitle,
            subtype: .contact,
            target: .url(ContactLinks.contactsApp(id: id))
        )
    }
}

/// Platform-independent contact search: matching and ranking over an in-memory address book.
public enum ContactSearch {
    /// Orders contacts matching every term: exact name, then name prefix, then word prefixes, then name contains,
    /// then matches only in organization, email or phone. Ties sort alphabetically. An empty query lists everyone.
    public static func rank(_ contacts: [ContactCandidate], query: String, limit: Int = 50) -> [ContactCandidate] {
        let terms = query.split(whereSeparator: \.isWhitespace).map { fold(String($0)) }
        guard !terms.isEmpty else {
            return Array(contacts.sorted(by: alphabetical).prefix(limit))
        }
        let phrase = terms.joined(separator: " ")

        let scored: [(ContactCandidate, Int)] = contacts.compactMap { contact in
            let names = [contact.displayName, contact.nickname, contact.givenName, contact.familyName]
                .filter { !$0.isEmpty }
                .map(fold)
            let nameText = names.joined(separator: " ")
            let otherText = ([contact.organization] + contact.emails.map(\.value)).map(fold).joined(separator: " ")
            let phoneDigits = contact.phones.map { digits($0.value) }

            func matches(_ term: String) -> Bool {
                if nameText.contains(term) || otherText.contains(term) { return true }
                return isPhoneTerm(term) && phoneDigits.contains { $0.contains(digits(term)) }
            }
            guard terms.allSatisfy(matches) else { return nil }

            let tier: Int
            if names.contains(phrase) {
                tier = 0
            } else if names.contains(where: { $0.hasPrefix(phrase) }) {
                tier = 1
            } else if terms.allSatisfy({ FileSearch.isWordPrefix($0, in: nameText) }) {
                tier = 2
            } else if terms.allSatisfy(nameText.contains) {
                tier = 3
            } else {
                tier = 4
            }
            return (contact, tier)
        }
        return scored.sorted { lhs, rhs in
            lhs.1 != rhs.1 ? lhs.1 < rhs.1 : alphabetical(lhs.0, rhs.0)
        }
        .prefix(limit)
        .map(\.0)
    }

    /// At least three digits and nothing but phone punctuation.
    static func isPhoneTerm(_ term: String) -> Bool {
        digits(term).count >= 3 && term.allSatisfy { $0.isNumber || "+-().".contains($0) }
    }

    static func fold(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    static func digits(_ value: String) -> String {
        String(value.filter { $0.isASCII && $0.isNumber })
    }

    /// Alphabetical by display name, with names that don't start with a letter (numbers, symbols) last.
    private static func alphabetical(_ lhs: ContactCandidate, _ rhs: ContactCandidate) -> Bool {
        let l = fold(lhs.displayName), r = fold(rhs.displayName)
        let lLetter = l.first?.isLetter ?? false, rLetter = r.first?.isLetter ?? false
        if lLetter != rLetter { return lLetter }
        return l != r ? l < r : lhs.id < rhs.id
    }
}

/// URLs that hand a contact off to system apps.
public enum ContactLinks {
    /// Digits with an optional leading `+`, as accepted by `tel:` and friends.
    public static func dialable(_ phone: String) -> String {
        let trimmed = phone.trimmingCharacters(in: .whitespaces)
        return (trimmed.hasPrefix("+") ? "+" : "") + ContactSearch.digits(trimmed)
    }

    public static func contactsApp(id: String) -> String { "addressbook://\(id)" }
    public static func call(_ phone: String) -> String { "tel:\(dialable(phone))" }
    public static func message(_ phone: String) -> String { "sms:\(dialable(phone))" }

    public static func email(_ address: String) -> String {
        let trimmed = address.trimmingCharacters(in: .whitespaces)
        return "mailto:\(trimmed.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? trimmed)"
    }

    /// Opens a postal address in Maps.
    public static func map(_ address: String) -> String {
        let query = address.replacingOccurrences(of: "\n", with: ", ")
        var components = URLComponents()
        components.scheme = "maps"
        components.host = ""
        components.queryItems = [URLQueryItem(name: "q", value: query)]
        return components.string ?? "maps://"
    }

    /// A web URL, adding `https://` when the scheme is missing.
    public static func web(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        return trimmed.contains("://") ? trimmed : "https://\(trimmed)"
    }

    /// FaceTime video (or audio) to a phone number or email address.
    public static func faceTime(_ handle: String, audio: Bool = false) -> String {
        let value = handle.contains("@") ? handle.trimmingCharacters(in: .whitespaces) : dialable(handle)
        return "\(audio ? "facetime-audio" : "facetime"):\(value)"
    }
}
