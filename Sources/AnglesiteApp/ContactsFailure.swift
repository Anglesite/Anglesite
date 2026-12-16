import Foundation
import AnglesiteCore

/// Owner-facing failure copy for the Contacts pane (Website ▸ Contacts…, #966; #2292): what
/// happened, what is safe, and the next step. The thrown error goes only in `detail` (Show
/// Details), because a `ContactStore` write error can hold the `Config/` path and a Contacts
/// framework error holds framework codes.
enum ContactsFailure {
    /// The contact's name as the owner typed it, or its web address when the name is empty.
    static func label(displayName: String, me: URL) -> String {
        let name = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? (me.host ?? me.absoluteString) : name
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
