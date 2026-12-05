import AppKit
import SwiftUI
@preconcurrency import Contacts
import OSLog
import NemoCore

/// Contacts scope: the address book is loaded once into memory, searched with `ContactSearch`,
/// and reloaded when the store changes.
@MainActor
final class ContactScopeProvider: ScopeProvider {
    let scope = SearchScope.contacts

    private let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "Contacts")
    private var contacts: [String: ContactCandidate] = [:]
    private var loadTask: Task<([ContactCandidate], [String: Data]), Never>?
    /// The address book changed since `contacts` was loaded; the next search fetches it again.
    private var isStale = false
    private var changeObserver: (any NSObjectProtocol)?

    static let privacySettingsURL = "x-apple.systempreferences:com.apple.preference.security?Privacy_Contacts"

    init() {
        changeObserver = NotificationCenter.default.addObserver(forName: .CNContactStoreDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.invalidate() }
        }
    }

    func search(_ query: String) async -> [ResultSection] {
        guard await ensureAccess() else {
            return [ResultSection("Contacts", items: [Self.accessItem])]
        }
        let all = await loadAll()
        guard !Task.isCancelled else { return [] }
        let ranked = ContactSearch.rank(all, query: query.trimmingCharacters(in: .whitespaces))
        return [ResultSection("Contacts", items: ranked.map(\.searchItem))]
    }

    func actions(for item: SearchItem, context: ScopeActionContext) -> [LauncherAction] {
        guard let id = contactID(of: item), let contact = contacts[id] else { return [] }
        var actions: [LauncherAction] = []
        for (index, email) in contact.emails.enumerated() {
            actions.append(LauncherAction(id: index == 0 ? "email" : "email:\(index)", title: "Email \(describe(email))", symbol: "envelope", shortcut: index == 0 ? "⌘E" : nil) {
                context.open(ContactLinks.email(email.value))
            })
        }
        for (index, phone) in contact.phones.enumerated() {
            actions.append(LauncherAction(id: index == 0 ? "call" : "call:\(index)", title: "Call \(describe(phone))", symbol: "phone", shortcut: index == 0 ? "⌘L" : nil) {
                context.open(ContactLinks.call(phone.value))
            })
            actions.append(LauncherAction(id: index == 0 ? "message" : "message:\(index)", title: "Message \(describe(phone))", symbol: "message", shortcut: index == 0 ? "⌘M" : nil) {
                context.open(ContactLinks.message(phone.value))
            })
        }
        if let handle = contact.phones.first?.value ?? contact.emails.first?.value {
            actions.append(LauncherAction(id: "facetime", title: "FaceTime", symbol: "video", shortcut: "⌘F") {
                context.open(ContactLinks.faceTime(handle))
            })
            actions.append(LauncherAction(id: "facetimeAudio", title: "FaceTime Audio", symbol: "phone.arrow.up.right") {
                context.open(ContactLinks.faceTime(handle, audio: true))
            })
        }
        if let email = contact.emails.first {
            actions.append(LauncherAction(id: "copyEmail", title: "Copy Email", symbol: "doc.on.doc", shortcut: "⇧⌘E") {
                context.copy(email.value)
            })
        }
        if let phone = contact.phones.first {
            actions.append(LauncherAction(id: "copyPhone", title: "Copy Phone Number", symbol: "doc.on.doc", shortcut: "⇧⌘P") {
                context.copy(phone.value)
            })
        }
        return actions
    }

    func detail(for item: SearchItem, context: ScopeActionContext) -> AnyView? {
        guard let id = contactID(of: item), let contact = contacts[id] else { return nil }
        return AnyView(ContactDetailView(contact: contact, context: context))
    }

    func detailFields(for item: SearchItem) -> [DetailField] {
        guard let id = contactID(of: item), let contact = contacts[id] else { return [] }
        return contact.detailFields
    }

    private func describe(_ value: LabeledValue) -> String {
        value.label.map { "\(value.value) (\($0))" } ?? value.value
    }

    private func contactID(of item: SearchItem) -> String? {
        item.stableKey.hasPrefix("contact:") ? String(item.stableKey.dropFirst("contact:".count)) : nil
    }

    // MARK: Access

    private static var accessItem: SearchItem {
        SearchItem(
            stableKey: "contacts.access",
            title: "Allow Nemo to Access Contacts",
            subtitle: "Open Privacy & Security settings",
            subtype: .systemCommand,
            target: .url(privacySettingsURL),
            symbolName: "person.crop.circle.badge.exclamationmark"
        )
    }

    private func ensureAccess() async -> Bool {
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .authorized:
            return true
        case .notDetermined:
            do {
                return try await CNContactStore().requestAccess(for: .contacts)
            } catch {
                logger.error("Contacts access request failed: \(error.localizedDescription, privacy: .public)")
                return false
            }
        default:
            return false
        }
    }

    // MARK: Loading

    /// Keeps the loaded cards (the detail pane reads them) until the next search replaces them.
    private func invalidate() {
        loadTask = nil
        isStale = true
    }

    private func loadAll() async -> [ContactCandidate] {
        if !contacts.isEmpty, !isStale { return Array(contacts.values) }
        let task = loadTask ?? Task {
            let started = ContinuousClock.now
            let loaded = await Task.detached(priority: .userInitiated) { Self.fetch() }.value
            logger.info("Loaded \(loaded.0.count) contacts in \(ContinuousClock.now - started)")
            return loaded
        }
        loadTask = task
        let (candidates, thumbnails) = await task.value
        // A store change during the fetch (common right after access is granted) supersedes it; its results
        // still fill an empty cache so the detail pane works until the next search refetches.
        let isCurrent = loadTask == task
        if isCurrent || contacts.isEmpty {
            if isCurrent { isStale = false }
            contacts = Dictionary(candidates.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            ContactAvatars.shared.store(candidates, thumbnails: thumbnails)
            return candidates
        }
        // Return what the cache holds so every result can be found by id for the detail pane and actions.
        return Array(contacts.values)
    }

    private nonisolated static func fetch() -> ([ContactCandidate], [String: Data]) {
        let keys: [CNKeyDescriptor] = [
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
            CNContactGivenNameKey as CNKeyDescriptor,
            CNContactFamilyNameKey as CNKeyDescriptor,
            CNContactNicknameKey as CNKeyDescriptor,
            CNContactOrganizationNameKey as CNKeyDescriptor,
            CNContactEmailAddressesKey as CNKeyDescriptor,
            CNContactPhoneNumbersKey as CNKeyDescriptor,
            CNContactThumbnailImageDataKey as CNKeyDescriptor,
            CNContactJobTitleKey as CNKeyDescriptor,
            CNContactDepartmentNameKey as CNKeyDescriptor,
            CNContactPostalAddressesKey as CNKeyDescriptor,
            CNContactUrlAddressesKey as CNKeyDescriptor,
            CNContactSocialProfilesKey as CNKeyDescriptor,
            CNContactBirthdayKey as CNKeyDescriptor,
        ]
        let addressFormatter = CNPostalAddressFormatter()
        let request = CNContactFetchRequest(keysToFetch: keys)
        request.unifyResults = true
        var candidates: [ContactCandidate] = []
        var thumbnails: [String: Data] = [:]
        func label(_ raw: String?) -> String? { raw.map { CNLabeledValue<NSString>.localizedString(forLabel: $0) } }
        do {
            try CNContactStore().enumerateContacts(with: request) { contact, _ in
                candidates.append(ContactCandidate(
                    id: contact.identifier,
                    givenName: contact.givenName,
                    familyName: contact.familyName,
                    nickname: contact.nickname,
                    organization: contact.organizationName,
                    emails: contact.emailAddresses.map { LabeledValue($0.value as String, label: label($0.label)) },
                    phones: contact.phoneNumbers.map { LabeledValue($0.value.stringValue, label: label($0.label)) },
                    jobTitle: contact.jobTitle,
                    department: contact.departmentName,
                    addresses: contact.postalAddresses.map {
                        LabeledValue(addressFormatter.string(from: $0.value), label: label($0.label))
                    },
                    urls: contact.urlAddresses.map { LabeledValue($0.value as String, label: label($0.label)) },
                    socialProfiles: contact.socialProfiles.map {
                        let profile = $0.value
                        return LabeledValue(profile.username.isEmpty ? profile.urlString : profile.username,
                                            label: profile.service, link: profile.urlString)
                    },
                    birthday: contact.birthday,
                    displayName: CNContactFormatter.string(from: contact, style: .fullName)
                ))
                if let data = contact.thumbnailImageData { thumbnails[contact.identifier] = data }
            }
        } catch {
            Logger(subsystem: AppIdentity.bundleIdentifier, category: "Contacts")
                .error("Contacts fetch failed: \(error.localizedDescription, privacy: .public)")
        }
        return (candidates, thumbnails)
    }
}

/// Circular contact avatars: the contact's photo, or initials on a tinted circle.
@MainActor
final class ContactAvatars {
    static let shared = ContactAvatars()

    private var thumbnails: [String: Data] = [:]
    private var initials: [String: String] = [:]

    func store(_ contacts: [ContactCandidate], thumbnails: [String: Data]) {
        self.thumbnails = thumbnails
        initials = Dictionary(contacts.map { ($0.id, $0.initials) }, uniquingKeysWith: { first, _ in first })
    }

    func image(id: String, size: CGFloat = 22) -> NSImage {
        let photo = thumbnails[id].flatMap(NSImage.init(data:))
        let initials = initials[id] ?? ""
        return NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            NSBezierPath(ovalIn: rect).addClip()
            if let photo {
                photo.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
                return true
            }
            NSColor.systemGray.withAlphaComponent(0.55).setFill()
            rect.fill()
            let text = (initials.isEmpty ? "?" : initials) as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: size * 0.4, weight: .semibold),
                .foregroundColor: NSColor.white,
            ]
            let textSize = text.size(withAttributes: attributes)
            text.draw(at: NSPoint(x: rect.midX - textSize.width / 2, y: rect.midY - textSize.height / 2), withAttributes: attributes)
            return true
        }
    }
}
