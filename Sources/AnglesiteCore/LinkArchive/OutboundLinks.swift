import Foundation

/// The links from a built site to pages on other sites, from the template's
/// `scripts/outbound-links.ts` (#2807).
///
/// The script leaves out what must not go to another organization, such as links on hidden pages,
/// addresses with a key in them and shared files. The app adds only the owner's own list of sites to
/// leave out.
public struct OutboundLinks: Sendable, Equatable {
    /// One page on another site.
    public struct Link: Codable, Sendable, Equatable {
        /// The address, without a fragment.
        public let url: String
        /// The day of the earliest post that has the link, `YYYY-MM-DD`; `nil` when no post does.
        public let published: String?

        /// Memberwise.
        public init(url: String, published: String?) {
            self.url = url
            self.published = published
        }
    }

    /// The links, those of the newest posts first.
    public let links: [Link]

    /// Memberwise.
    public init(links: [Link]) {
        self.links = links
    }

    /// The command that prints the links as one line of JSON.
    static let argv = ["npx", "tsx", "scripts/outbound-links.ts", "--json"]

    /// Reads the links of the site that was just built in a container directory.
    ///
    /// The list goes to the caller and not to the log: it is one line that grows with the site. The
    /// script's stderr and a failure go to the log.
    ///
    /// - Parameters:
    ///   - control: The container to run in.
    ///   - siteID: The site whose container it is.
    ///   - workingDirectory: The guest directory whose `dist/` was just built.
    ///   - logCenter: Where the script's stderr goes.
    ///   - source: The log source to file it under.
    /// - Returns: `nil` when the links couldn't be read. The last list then stays in use.
    static func read(
        control: any LocalContainerControl, siteID: String, workingDirectory: String,
        logCenter: LogCenter, source: String
    ) async -> OutboundLinks? {
        let (lines, continuation) = AsyncStream<String>.makeStream(bufferingPolicy: .unbounded)
        let drain = Task.detached(priority: .utility) {
            for await line in lines { await logCenter.append(source: source, stream: .stderr, text: line) }
        }
        let outcome: Result<ContainerExecResult, any Error>
        do {
            outcome = .success(try await control.exec(
                siteID: siteID, argv: argv, environment: [:], workingDirectory: workingDirectory,
                onOutput: { line, stream in if stream == .stderr { continuation.yield(line) } }))
        } catch {
            outcome = .failure(error)
        }
        continuation.finish()
        _ = await drain.value

        let problem: String
        switch outcome {
        case .failure(let error):
            problem = "couldn't run scripts/outbound-links.ts: \(error)"
        case .success(let result) where result.exitCode != 0:
            problem = "scripts/outbound-links.ts exited with code \(result.exitCode)"
        case .success(let result):
            if let links = parse(result.stdout) { return links }
            problem = "scripts/outbound-links.ts printed something other than a list of links"
        }
        await logCenter.append(source: source, stream: .stderr, text: "links to other sites not updated: \(problem)")
        return nil
    }

    /// The list in the script's output, or `nil` if there isn't one that this app understands.
    static func parse(_ stdout: String) -> OutboundLinks? {
        struct Output: Decodable {
            let version: Int
            let links: [Link]
        }
        // The list is one line, and `npx` can print notices of its own around it.
        guard let line = stdout.split(whereSeparator: \.isNewline).last(where: { $0.hasPrefix("{") }),
              let output = try? JSONDecoder().decode(Output.self, from: Data(line.utf8)),
              output.version == 1
        else { return nil }
        return OutboundLinks(links: output.links)
    }
}
