import AppKit
import Contacts
import CoreLocation
@preconcurrency import EventKit
import IOKit
import NemoAgent
import NemoCore
import OSLog

/// Reads what this Mac knows about the user, only when they ask, and turns it into facts to review.
@MainActor
enum PersonalizationService {
    private static let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "Personalization")

    struct SourceError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func facts(from source: PersonalSource) async throws -> [PersonalFact] {
        switch source {
        case .account: PersonalFacts.account(fullName: NSFullUserName())
        case .contactCard: try await contactCardFacts()
        case .calendar: try await calendarFacts()
        case .location: try await locationFacts()
        case .apps: appFacts()
        case .developer: developerFacts()
        }
    }

    // MARK: Contacts

    private static func contactCardFacts() async throws -> [PersonalFact] {
        let store = CNContactStore()
        var status = CNContactStore.authorizationStatus(for: .contacts)
        if status == .notDetermined {
            status = (try? await store.requestAccess(for: .contacts)) == true ? .authorized : .denied
        }
        guard status == .authorized else {
            throw SourceError("Nemo can't read Contacts. Allow it in System Settings › Privacy & Security › Contacts.")
        }
        let keys: [CNKeyDescriptor] = [
            CNContactGivenNameKey, CNContactFamilyNameKey, CNContactNicknameKey, CNContactOrganizationNameKey,
            CNContactJobTitleKey, CNContactPhoneNumbersKey, CNContactEmailAddressesKey, CNContactPostalAddressesKey,
            CNContactBirthdayKey, CNContactRelationsKey, CNContactSocialProfilesKey,
        ].map { $0 as CNKeyDescriptor }
        let contact: CNContact
        do {
            contact = try store.unifiedMeContactWithKeys(toFetch: keys)
        } catch {
            throw SourceError("There's no My Card in Contacts. Choose one with Card › Make This My Card.")
        }
        return PersonalFacts.contactCard(meCard(from: contact))
    }

    private static func meCard(from contact: CNContact) -> MeCard {
        var card = MeCard()
        card.givenName = contact.givenName
        card.familyName = contact.familyName
        card.nickname = contact.nickname
        card.organization = contact.organizationName
        card.jobTitle = contact.jobTitle
        card.phones = contact.phoneNumbers.map { .init(label: $0.label, value: $0.value.stringValue) }
        card.emails = contact.emailAddresses.map { .init(label: $0.label, value: $0.value as String) }
        card.addresses = contact.postalAddresses.map { address in
            let text = CNPostalAddressFormatter.string(from: address.value, style: .mailingAddress)
                .split(whereSeparator: \.isNewline).joined(separator: ", ")
            return .init(label: address.label, value: text)
        }
        card.birthday = contact.birthday
        card.relations = contact.contactRelations.map { .init(label: $0.label, value: $0.value.name) }
        card.socialProfiles = contact.socialProfiles.map { .init(label: $0.value.service, value: $0.value.username) }
        return card
    }

    // MARK: Calendar

    private static func calendarFacts() async throws -> [PersonalFact] {
        let agenda = AgendaStore.shared
        guard await agenda.ensureAccess(to: .event) else {
            throw SourceError("Nemo can't read Calendars. Allow it in System Settings › Privacy & Security › Calendars.")
        }
        let store = agenda.store
        let end = Calendar.current.startOfDay(for: Date())
        let start = end.addingTimeInterval(-28 * 86_400)
        let events = store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil))
            .filter { !$0.isAllDay && $0.availability != .free }
            .map { PersonalFacts.EventTime(start: $0.startDate, end: $0.endDate) }
        let accounts = store.calendars(for: .event).compactMap { $0.source?.title }
        return PersonalFacts.calendar(events: events, accounts: accounts)
    }

    // MARK: Location

    private static func locationFacts() async throws -> [PersonalFact] {
        let location = try await OneShotLocation().request()
        let placemark = try await CLGeocoder().reverseGeocodeLocation(location).first
        let facts = PersonalFacts.location(city: placemark?.locality, region: placemark?.administrativeArea,
                                           country: placemark?.country)
        guard !facts.isEmpty else { throw SourceError("Couldn't work out which city you're in.") }
        return facts
    }

    // MARK: Apps

    private static func appFacts() -> [PersonalFact] {
        let fileManager = FileManager.default
        let folders = [
            URL(fileURLWithPath: "/Applications"), URL(fileURLWithPath: "/Applications/Utilities"),
            URL(fileURLWithPath: "/System/Applications"),
            fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Applications"),
        ]
        var installed: [String] = []
        for folder in folders {
            let names = (try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? []
            installed += names.filter { $0.hasSuffix(".app") }.map { String($0.dropLast(4)) }
        }
        func appName(opening url: String) -> String? {
            guard let url = URL(string: url), let app = NSWorkspace.shared.urlForApplication(toOpen: url) else { return nil }
            return app.deletingPathExtension().lastPathComponent
        }
        return PersonalFacts.apps(installed: installed, browser: appName(opening: "https://example.com"),
                                  mail: appName(opening: "mailto:someone@example.com"))
    }

    // MARK: Developer

    private static func developerFacts() -> [PersonalFact] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        func read(_ path: String) -> String? { try? String(contentsOf: home.appendingPathComponent(path), encoding: .utf8) }
        let ghDirectory = ProcessInfo.processInfo.environment["GH_CONFIG_DIR"].map { URL(fileURLWithPath: $0) }
        let hosts = ghDirectory.flatMap { try? String(contentsOf: $0.appendingPathComponent("hosts.yml"), encoding: .utf8) }
            ?? read(".config/gh/hosts.yml")
        return PersonalFacts.developer(gitConfig: read(".gitconfig") ?? read(".config/git/config"), ghHosts: hosts)
    }

    // MARK: Live context

    /// This Mac's region settings and model, when the user chose to share them.
    static var context: PersonalContext? {
        guard AISettings.shared.configuration.shareMacContext else { return nil }
        return PersonalContext(device: device, systemVersion: systemVersion)
    }

    private static let systemVersion: String = {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS \(version.majorVersion).\(version.minorVersion)"
    }()

    /// "MacBook Pro (Apple M3 Max)", from the hardware's product name and chip.
    private static let device: String? = {
        let chip = sysctlString("machdep.cpu.brand_string")
        let name = productName() ?? sysctlString("hw.model")
        switch (name, chip) {
        case let (name?, chip?): return "\(name) (\(chip))"
        case let (name?, nil): return name
        case let (nil, chip?): return "Mac (\(chip))"
        case (nil, nil): return nil
        }
    }()

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        let value = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }

    /// The marketing name Apple silicon Macs report, e.g. "MacBook Pro (14-inch, M3, 2023)".
    private static func productName() -> String? {
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, "IOService:/AppleARMPE/product")
        guard entry != 0 else { return nil }
        defer { IOObjectRelease(entry) }
        guard let data = IORegistryEntryCreateCFProperty(entry, "product-name" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Data else { return nil }
        let name = String(decoding: data.prefix { $0 != 0 }, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }
}

/// Asks Core Location for one coarse fix.
@MainActor
private final class OneShotLocation: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var continuation: CheckedContinuation<CLLocation, Error>?
    private var timeout: Task<Void, Never>?

    func request() async throws -> CLLocation {
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            timeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(20))
                self?.finish(.failure(PersonalizationService.SourceError("Location timed out. Try again.")))
            }
            switch manager.authorizationStatus {
            case .notDetermined: manager.requestWhenInUseAuthorization()
            case .authorized, .authorizedAlways: manager.requestLocation()
            default: finish(.failure(Self.denied))
            }
        }
    }

    private static let denied = PersonalizationService.SourceError(
        "Nemo can't use your location. Allow it in System Settings › Privacy & Security › Location Services.")

    private func finish(_ result: Result<CLLocation, Error>) {
        timeout?.cancel()
        guard let continuation else { return }
        self.continuation = nil
        manager.delegate = nil
        continuation.resume(with: result)
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        MainActor.assumeIsolated {
            switch status {
            case .authorized, .authorizedAlways: self.manager.requestLocation()
            case .notDetermined: break
            default: finish(.failure(Self.denied))
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let location = locations.last
        MainActor.assumeIsolated {
            if let location { finish(.success(location)) }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let message = error.localizedDescription
        MainActor.assumeIsolated {
            finish(.failure(PersonalizationService.SourceError("Couldn't get your location: \(message)")))
        }
    }
}
