import SwiftUI
import NemoCore

/// Full contact card shown beside the Contacts list. Clicking a value opens it (mail, call, Maps, browser);
/// the copy button copies it. Tab or → focuses the values so ↑↓ pick one and ↵ copies it.
struct ContactDetailView: View {
    let contact: ContactCandidate
    let context: ScopeActionContext
    @Environment(\.detailFocusIndex) private var focusIndex

    var body: some View {
        let fields = contact.detailFields
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    Divider()
                    ForEach(Array(fields.enumerated()), id: \.element.id) { index, field in
                        DetailRow(label: field.label, value: field.value, symbol: field.symbol, link: field.link,
                                  context: context, isFocused: index == focusIndex)
                            .id(field.id)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.never)
            .onChange(of: focusIndex) { _, index in
                guard let index, fields.indices.contains(index) else { return }
                proxy.scrollTo(fields[index].id)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(nsImage: ContactAvatars.shared.image(id: contact.id, size: 56))
                .frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: 3) {
                Text(contact.displayName)
                    .font(.system(size: 17, weight: .semibold))
                    .textSelection(.enabled)
                if !contact.nickname.isEmpty, contact.nickname != contact.displayName {
                    Text("“\(contact.nickname)”")
                        .foregroundStyle(.secondary)
                }
                if let role = contact.role {
                    Text(role)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .font(.system(size: 12))
        }
    }
}

extension ContactCandidate {
    /// The card's values in display order, shared by `ContactDetailView` and keyboard focus.
    var detailFields: [DetailField] {
        func fields(_ values: [LabeledValue], id: String, kind: String, symbol: String, openTitle: String,
                    link: (LabeledValue) -> String?) -> [DetailField] {
            values.enumerated().map { index, value in
                DetailField(id: "\(id):\(index)", kind: kind, label: value.label ?? kind.lowercased(), value: value.value,
                            symbol: symbol, link: link(value), openTitle: openTitle)
            }
        }
        var result = fields(phones, id: "phone", kind: "Phone Number", symbol: "phone", openTitle: "Call") { ContactLinks.call($0.value) }
        result += fields(emails, id: "email", kind: "Email", symbol: "envelope", openTitle: "Send Email") { ContactLinks.email($0.value) }
        result += fields(addresses, id: "address", kind: "Address", symbol: "mappin.and.ellipse", openTitle: "Open in Maps") { ContactLinks.map($0.value) }
        result += fields(urls, id: "url", kind: "Website", symbol: "link", openTitle: "Open Website") { ContactLinks.web($0.value) }
        result += fields(socialProfiles, id: "profile", kind: "Profile", symbol: "at", openTitle: "Open Profile") { $0.link.map(ContactLinks.web) }
        if let birthday = formattedBirthday {
            result.append(DetailField(id: "birthday", kind: "Birthday", label: "birthday", value: birthday, symbol: "gift"))
        }
        return result
    }

    private var formattedBirthday: String? {
        guard let birthday, let month = birthday.month, let day = birthday.day else { return nil }
        var components = DateComponents(month: month, day: day)
        let hasYear = birthday.year != nil && birthday.year != NSDateComponentUndefined
        components.year = hasYear ? birthday.year : 2000
        guard let date = Calendar(identifier: .gregorian).date(from: components) else { return nil }
        return hasYear
            ? date.formatted(date: .long, time: .omitted)
            : date.formatted(.dateTime.month(.wide).day())
    }
}
