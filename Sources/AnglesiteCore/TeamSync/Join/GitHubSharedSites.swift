import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The sites on GitHub that a person can edit, for "Join a Site". One request gives the person, the
/// repositories and each repository's site settings, so a long list doesn't need a request for each.
///
/// A repository is in the list when the person can write to it and it has the files of a site.
public struct GitHubSharedSites: Sendable {
    /// The person who signed in.
    public struct Person: Sendable, Hashable {
        /// Their name on GitHub.
        public let login: String
        /// The name that their changes have in the site's history.
        public let author: SharedCopyAuthor
    }

    /// A site that the person can join.
    public struct Site: Sendable, Hashable, Identifiable {
        /// The repository, with its owner, such as `owner/site`.
        public let id: String
        /// The name of the site, or of the repository when the site has none.
        public let name: String
        /// The person or the organization that has the repository.
        public let owner: String
        /// Where to get the shared copy from.
        public let address: String
        /// About how many bytes the first download has. `nil` when GitHub doesn't say.
        public let size: Int64?
    }

    /// Who signed in, and what they can join.
    public struct Answer: Sendable, Equatable {
        public let person: Person
        /// The sites, with the last changed one first.
        public let sites: [Site]
    }

    /// Why there is no list.
    public enum Problem: Error, Sendable, Equatable {
        /// There is no connection to GitHub.
        case network
        /// GitHub doesn't accept the sign-in any more.
        case signIn
        /// GitHub gave another answer. The text is for the log and a Details disclosure.
        case unavailable(String)
    }

    /// The most repositories that are read. Nobody finds a site in a longer list.
    private static let pageSize = 100, pageLimit = 5

    private let transport: GitHubAPITokenVerifier.Transport
    private let endpoint: URL

    /// - Parameters:
    ///   - transport: Sends a request. `nil` uses the network.
    ///   - endpoint: The address of GitHub's GraphQL service.
    public init(transport: GitHubAPITokenVerifier.Transport? = nil, endpoint: URL = URL(string: "https://api.github.com/graphql")!) {
        self.transport = transport ?? GitHubAPITokenVerifier.defaultTransport
        self.endpoint = endpoint
    }

    /// Gets the list.
    ///
    /// - Parameter token: The person's GitHub sign-in.
    /// - Returns: The person and the sites that they can edit.
    /// - Throws: ``Problem``, or `CancellationError`.
    public func load(token: String) async throws -> Answer {
        var person: Person?, sites: [Site] = [], cursor: String?
        for _ in 0..<Self.pageLimit {
            let viewer = try await page(after: cursor, token: token)
            person = person ?? viewer.person
            sites += (viewer.repositories.nodes ?? []).compactMap { $0?.site }
            guard viewer.repositories.pageInfo.hasNextPage, let next = viewer.repositories.pageInfo.endCursor else { break }
            cursor = next
        }
        guard let person else { throw Problem.unavailable("GitHub named no person") }
        return Answer(person: person, sites: sites)
    }

    private func page(after cursor: String?, token: String) async throws -> Viewer {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Query(query: Self.query, variables: ["first": .int(Self.pageSize), "after": .text(cursor)]))
        let data: Data, response: HTTPURLResponse
        do {
            (data, response) = try await transport(request)
        } catch {
            try Task.checkCancellation()
            throw Problem.network
        }
        if response.statusCode == 401 { throw Problem.signIn }
        let reply = try? JSONDecoder().decode(Reply.self, from: data)
        // GitHub can leave out one organization that wants its own sign-in, and still give the others.
        if (200..<300).contains(response.statusCode), let viewer = reply?.data?.viewer { return viewer }
        let detail = reply?.errors?.compactMap(\.message).joined(separator: "; ") ?? reply?.message
        throw Problem.unavailable("GitHub answered HTTP \(response.statusCode)" + (detail.map { ": \($0)" } ?? ""))
    }

    private static let query = """
        query($first: Int!, $after: String) {
          viewer {
            login
            name
            databaseId
            repositories(
              first: $first, after: $after, isArchived: false,
              affiliations: [OWNER, COLLABORATOR, ORGANIZATION_MEMBER],
              ownerAffiliations: [OWNER, COLLABORATOR, ORGANIZATION_MEMBER],
              orderBy: {field: PUSHED_AT, direction: DESC}
            ) {
              pageInfo { hasNextPage endCursor }
              nodes {
                nameWithOwner
                name
                owner { login }
                url
                diskUsage
                isDisabled
                viewerPermission
                defaultBranchRef { name }
                config: object(expression: "HEAD:.site-config") { ... on Blob { text } }
              }
            }
          }
        }
        """

    // MARK: GitHub's answer

    private struct Query: Encodable {
        enum Value: Encodable {
            case int(Int), text(String?)

            func encode(to encoder: any Encoder) throws {
                var container = encoder.singleValueContainer()
                switch self {
                case .int(let number): try container.encode(number)
                case .text(let text): try container.encode(text)
                }
            }
        }

        let query: String
        let variables: [String: Value]
    }

    private struct Reply: Decodable {
        struct Answer: Decodable { let viewer: Viewer? }
        struct Failure: Decodable { let message: String? }

        let data: Answer?
        let errors: [Failure]?
        let message: String?
    }

    private struct Viewer: Decodable {
        struct Repositories: Decodable {
            struct PageInfo: Decodable {
                let hasNextPage: Bool
                let endCursor: String?
            }

            let pageInfo: PageInfo
            let nodes: [Repository?]?
        }

        let login: String
        let name: String?
        let databaseId: Int?
        let repositories: Repositories

        var person: Person {
            let shown = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            // GitHub's own address for a person who keeps theirs private. Everyone with the shared
            // copy can read the history, so the real one never goes in.
            let account = databaseId.map { "\($0)+\(login)" } ?? login
            return Person(
                login: login, author: SharedCopyAuthor(name: shown.isEmpty ? login : shown, email: "\(account)@users.noreply.github.com"))
        }
    }

    private struct Repository: Decodable {
        struct Owner: Decodable { let login: String }
        struct Branch: Decodable { let name: String }
        struct File: Decodable { let text: String? }

        let nameWithOwner: String
        let name: String
        let owner: Owner
        let url: URL
        let diskUsage: Int64?
        let isDisabled: Bool?
        let viewerPermission: String?
        let defaultBranchRef: Branch?
        let config: File?

        var site: Site? {
            guard isDisabled != true, ["ADMIN", "MAINTAIN", "WRITE"].contains(viewerPermission ?? ""),
                  defaultBranchRef?.name == SharedCopy.branch, let config
            else { return nil }
            let title = (SiteConfigFile.value(forKey: "SITE_NAME", in: config.text ?? "") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return Site(
                id: nameWithOwner, name: title.isEmpty ? name : title, owner: owner.login, address: url.absoluteString + ".git",
                size: diskUsage.map { $0 * 1024 })
        }
    }
}
