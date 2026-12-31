import SwiftUI
import AnglesiteCore

/// Which failure messages a Cloudflare sign-in puts right, and when the sign-in may open with no
/// click.
@MainActor
enum CloudflareSignInNeed {
    /// When the owner last signed in, in any part of the app. `nil` until then.
    static var lastSignedIn: Date?

    /// Whether `message` says that nobody is signed in to Cloudflare, or that the sign-in isn't
    /// good enough. Read from the words, because every feature takes them from the same few
    /// constants.
    static func isNamed(in message: String?) -> Bool {
        guard let message else { return false }
        return [
            CloudflareTokenMessage.notFound,
            CloudflareTokenMessage.messageStorageNotAllowed,
            CloudflareFailureCopy.signInAgainStep
        ].contains { message.contains($0) }
    }

    /// Whether the sign-in may open with no click. Not right after a sign-in: when Cloudflare refuses
    /// that one too, a second sheet can't help. Not with a token in the environment, which Anglesite
    /// uses before any sign-in.
    static func mayOpenByItself(
        now: Date = Date(), hasEnvironmentToken: Bool = CloudflareStoredAccess.hasEnvironmentToken()
    ) -> Bool {
        if hasEnvironmentToken { return false }
        guard let lastSignedIn else { return true }
        return now.timeIntervalSince(lastSignedIn) > 300
    }
}

/// The way on from a message that names the Cloudflare sign-in: the sign-in itself, right there, and
/// then the feature goes on. Goes under the message, and shows nothing for any other one.
///
/// It opens by itself where the owner just asked for something. Where a tab only loads its numbers,
/// it waits for a click.
struct CloudflareSignInPrompt: View {
    /// What the feature shows now, `nil` for no failure.
    let message: String?
    var opensByItself = true
    /// Does what the owner asked for again. Also runs for Try Again, when Cloudflare didn't answer.
    let onSignedIn: () -> Void

    /// The stored sign-in couldn't be renewed for want of an answer, so a new one can't help now.
    @State private var isUnreachable = false
    @State private var signIn = CloudflareSettingsSignInModel(isInSettings: false)

    var body: some View {
        if CloudflareSignInNeed.isNamed(in: message) {
            content
                .task(id: message) {
                    isUnreachable = await CloudflareOAuthRefreshCoordinator.shared.lastRefreshHadNoAnswer
                    if opensByItself, !isUnreachable, CloudflareSignInNeed.mayOpenByItself() { present() }
                }
                // Every way the sheet closes ends the sign-in.
                .sheet(isPresented: $signIn.isPresented, onDismiss: {
                    let hasSignedIn = signIn.hasSignedIn
                    signIn.cancel()
                    if hasSignedIn { onSignedIn() }
                }) {
                    CloudflareOAuthSignInView(
                        reason: String(localized: "Anglesite needs your Cloudflare account for this. Sign in, and Anglesite goes on from here."),
                        tokenVerification: signIn.verification,
                        signInHint: signIn.hint,
                        onSignIn: { signIn.begin() },
                        onCancel: { signIn.cancel() })
                }
        }
    }

    @ViewBuilder
    private var content: some View {
        if isUnreachable {
            VStack(alignment: .leading, spacing: 6) {
                Text("Anglesite couldn't reach Cloudflare to check your sign-in. Check your internet connection, then try again.")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Try Again", action: onSignedIn)
            }
        } else {
            Button("Sign In to Cloudflare…") { present() }
        }
    }

    private func present() {
        signIn.present(replacingSignIn: false)
    }
}
