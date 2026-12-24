import Foundation
import AnglesiteCore

/// State behind the Site Owner Password box in Site Settings ▸ Workers (#2707): the password that
/// approves an app that asks to sign in to the site. `OwnerSignIn` has the rules.
@MainActor
@Observable
final class OwnerPasswordModel {
    /// `nil` when this Mac has none. The site can still have one.
    private(set) var password: OwnerSignIn.Password?
    private(set) var failure: OwnerFacingCopy.Failure?
    /// The password couldn't be read, so `password` being `nil` doesn't mean that there is none.
    private(set) var couldNotRead = false

    @ObservationIgnored private let siteID: String?
    @ObservationIgnored private let store: any SecretStore

    init(siteID: String?, store: any SecretStore) {
        self.siteID = siteID
        self.store = store
    }

    /// Reads the password. Called when the box can appear, and after each publish, because a publish
    /// can make one or send a new one.
    func load() {
        guard let siteID else { return }
        do {
            password = try OwnerSignIn.password(siteID: siteID, secretStore: store)
            failure = nil
            couldNotRead = false
        } catch {
            password = nil
            couldNotRead = true
            failure = OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't read your site's password."),
                safe: String(localized: "Your published site is unchanged."),
                next: String(localized: "Try again."),
                error: error)
        }
    }

    /// Makes a new password, which the next publish sends to the site.
    func makeNew() {
        guard let siteID else { return }
        do {
            password = try OwnerSignIn.makeNewPassword(siteID: siteID, secretStore: store)
            failure = nil
            couldNotRead = false
        } catch {
            failure = OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't save a new password for your site."),
                safe: String(localized: "Your published site is unchanged."),
                next: String(localized: "Try again."),
                error: error)
        }
    }
}
