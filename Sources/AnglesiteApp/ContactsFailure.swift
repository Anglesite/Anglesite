import Foundation
import AnglesiteCore

/// Owner-facing failure copy for the Contacts pane (Website ▸ Contacts…, #966; #2292): what
/// happened, what is safe, and the next step. The thrown error goes only in `detail` (Show
/// Details), because a `ContactStore` write error can hold the `Config/` path and a Contacts
/// framework error holds framework codes.
enum ContactsFailure {
    /// The contact's name as the owner typed it, or its web address or account when the name is
    /// empty.
    static func label(_ contact: Contact) -> String {
        let name = contact.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.isEmpty else { return name }
        return contact.me.map { $0.host ?? $0.absoluteString } ?? contact.account?.displayName ?? ""
    }

    /// `add` is also the path of a suggestion's Add button; that suggestion closes either way, so
    /// the retry is Add Contact….
    static func add(_ name: String, _ error: any Error) -> OwnerFacingCopy.Failure {
        OwnerFacingCopy.failure(
            String(localized: "Anglesite couldn't add “\(name)” to your contacts."),
            safe: String(localized: "Your other contacts are unchanged."),
            next: String(localized: "Click Add Contact… to try again."),
            error: error)
    }

    static func update(_ name: String, _ error: any Error) -> OwnerFacingCopy.Failure {
        OwnerFacingCopy.failure(
            String(localized: "Anglesite couldn't save your changes to “\(name)”."),
            safe: String(localized: "The contact is unchanged."),
            next: String(localized: "Choose Edit… on the contact to try again."),
            error: error)
    }

    static func remove(_ name: String, _ error: any Error) -> OwnerFacingCopy.Failure {
        OwnerFacingCopy.failure(
            String(localized: "Anglesite couldn't delete “\(name)”."),
            safe: String(localized: "It is still in your contacts."),
            next: String(localized: "Choose Delete on the contact to try again."),
            error: error)
    }

    /// The Bluesky account for a contact couldn't be looked up (#1237), so the sheet stays open.
    static func account(_ identifier: String, _ error: any Error) -> OwnerFacingCopy.Failure {
        let safe = String(localized: "The contact isn't saved yet.")
        if case .identityResolutionFailed = error as? ATProtoOAuthError {
            return OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't find the Bluesky account “\(identifier)”."), safe: safe,
                next: String(localized: "Check the handle, then try again."), error: error)
        }
        return OwnerFacingCopy.failure(
            String(localized: "Anglesite couldn't look up the Bluesky account “\(identifier)”."), safe: safe,
            next: String(localized: "Check your internet connection, then try again."), error: error)
    }

    /// A Find in Contacts… scan failed for a reason other than denied access (that case has its
    /// own banner with an Open System Settings button).
    static func scan(_ error: any Error) -> OwnerFacingCopy.Failure {
        OwnerFacingCopy.failure(
            String(localized: "Anglesite couldn't search your Contacts."),
            safe: String(localized: "Your contacts list is unchanged."),
            next: String(localized: "Click Find in Contacts… to try again."),
            error: error)
    }
}
