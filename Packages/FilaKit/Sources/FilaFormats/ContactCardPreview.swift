import Contacts
import Foundation

enum ContactCardPreview {
    static func render(_ source: String) throws -> (html: String, truncated: Bool) {
        let contacts = try CNContactVCardSerialization.contacts(with: Data(source.utf8))
        guard !contacts.isEmpty else {
            throw FormatFailure.damaged(.unreadableContents)
        }
        let formatter = CNContactFormatter()
        let limit = 200
        let body = contacts.prefix(limit).map { contact in
            let name = formatter.string(from: contact) ?? ""
            let title = name.isEmpty ? contact.organizationName : name
            var details = [contact.jobTitle]
            if contact.organizationName != title { details.append(contact.organizationName) }
            details += contact.phoneNumbers.map { $0.value.stringValue }
            details += contact.emailAddresses.map { $0.value as String }
            details += contact.postalAddresses.map { CNPostalAddressFormatter.string(from: $0.value, style: .mailingAddress) }
            return PreviewHTML.record(title: title, details: details)
        }.joined()
        return (PreviewHTML.document(body: body), contacts.count > limit)
    }
}
