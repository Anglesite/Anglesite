import Foundation

/// Moves the messages from the site's form from Cloudflare to the owner's Mac (#587): lists what the
/// Worker staged in `INBOX_KV` (`InboxKVClient`), writes each message to `Config/messages/`
/// (`FormMessageStore`), then deletes only the written ones from Cloudflare. It never writes to
/// `Source/`, so no message enters the site's git history.
///
/// Runs when a site opens (`PreviewModel.open(site:)`) and when the owner looks at the messages
/// (`FormMessagesModel`).
public enum InboxSubmissionSync {
    /// What one run did.
    public enum Outcome: Equatable, Sendable {
        /// The site has no storage for messages on Cloudflare yet (#764). Nothing was asked.
        case notConfigured
        /// There is no Cloudflare sign-in on this Mac. Nothing was asked.
        case signedOut
        /// Cloudflare didn't answer, or not with a list of messages.
        case unreachable
        /// Cloudflare was asked, and this number of messages is now on the Mac.
        case received(Int)
    }

    /// Writes every staged message to the site's `Config/`, and deletes each written one from
    /// Cloudflare. A message that can't be written stays there for the next run.
    ///
    /// - Parameters:
    ///   - client: Reads and deletes the staged messages.
    ///   - configDirectory: The package's `Config/` directory.
    ///   - deletedIDs: Messages that the owner deleted a moment ago. Cloudflare can still list a
    ///     message for a minute after it is gone; these don't come back.
    public static func pull(
        client: InboxKVClient, configDirectory: URL, deletedIDs: Set<String> = []
    ) async -> Outcome {
        guard let submissions = try? await client.listStagedSubmissions() else { return .unreachable }
        let store = FormMessageStore(configDirectory: configDirectory)
        var received = 0
        for submission in submissions {
            if !deletedIDs.contains(submission.id) {
                do {
                    try store.save(submission)
                    received += 1
                } catch {
                    await log("Failed to write message \(submission.id): \(error). It stays on Cloudflare until the next pull.")
                    continue
                }
            }
            do {
                try await client.deleteSubmission(id: submission.id)
            } catch {
                await log("Failed to delete message \(submission.id) from INBOX_KV: \(error). The next pull tries again.")
            }
        }
        return .received(received)
    }

    /// Reads the site's `SiteSettings` and the Cloudflare API token, then runs
    /// ``pull(client:configDirectory:deletedIDs:)``. Asks nothing on the network unless both
    /// `provisionedWorkerResources.inboxAccountID` and `.inboxKVNamespaceID` are set and a token is
    /// available.
    ///
    /// - Parameters:
    ///   - configDirectory: The package's `Config/` directory (`AnglesitePackage.configURL`).
    ///   - deletedIDs: Messages that the owner deleted a moment ago.
    ///   - secretStore: Where the Cloudflare sign-in is.
    ///   - transport: Sends the requests; tests answer them here.
    public static func pullIfConfigured(
        configDirectory: URL,
        deletedIDs: Set<String> = [],
        secretStore: any SecretStore = PlatformSecretStore.make(),
        transport: @escaping CloudflareTransport = HTTPCloudflareClient.defaultTransport
    ) async -> Outcome {
        guard let settings = try? SiteConfigStore.read(from: configDirectory),
              let resources = settings.provisionedWorkerResources,
              let accountID = resources.inboxAccountID, !accountID.isEmpty,
              let namespaceID = resources.inboxKVNamespaceID, !namespaceID.isEmpty
        else { return .notConfigured }
        guard let token = try? await CloudflareAPICredentials.resolve(secretStore: secretStore), !token.isEmpty
        else { return .signedOut }

        let client = InboxKVClient(
            accountID: accountID, namespaceID: namespaceID, apiToken: token, transport: transport)
        return await pull(client: client, configDirectory: configDirectory, deletedIDs: deletedIDs)
    }

    private static func log(_ text: String) async {
        await LogCenter.shared.append(source: "InboxSubmissionSync", stream: .stderr, text: text)
    }
}
