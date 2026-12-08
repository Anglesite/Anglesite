import Testing
import Foundation
@testable import AnglesiteCore

/// Guards the granular atproto OAuth scope (#2347): its exact string, that it never widens back
/// to a transitional scope, that the callback Worker's client-metadata document declares the same
/// string, and that every collection the code writes is covered by a grant (and no grant is stale).
struct ATProtoOAuthScopeTests {
    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    @Test("requested scope is atproto, the written collections, and image blobs")
    func requestedString() {
        #expect(ATProtoOAuthScope.requested.split(separator: " ").map(String.init) == [
            "atproto",
            "repo:app.bsky.feed.post?action=create",
            "repo:site.standard.publication?action=create&action=update",
            "repo:site.standard.document",
            "repo:site.standard.graph.subscription",
            "blob:image/*",
        ])
    }

    @Test("requested scope never includes a transitional or wildcard grant")
    func noBroadGrants() {
        for token in ATProtoOAuthScope.requested.split(separator: " ") {
            #expect(!token.hasPrefix("transition:"), "\(token) is app-password-level access")
            #expect(!token.hasPrefix("repo:*") && !token.hasPrefix("rpc:*") && !token.hasPrefix("include:*"))
            #expect(token != "blob:*/*")
        }
    }

    @Test("a grant with every action omits the action parameter, per the spec's default")
    func allActionsCollapse() {
        let grant = ATProtoOAuthScope.RepoGrant(collection: "x.y.z", actions: [.delete, .create, .update])
        #expect(grant.scopeToken == "repo:x.y.z")
        let partial = ATProtoOAuthScope.RepoGrant(collection: "x.y.z", actions: [.create, .delete])
        #expect(partial.scopeToken == "repo:x.y.z?action=create&action=delete")
    }

    /// An authorization request's scope must be a subset of the client metadata's, so a drift here
    /// breaks every sign-in (a narrower Worker) or silently over-declares (a wider one). Extracts
    /// the declared value and compares it for equality, so wrapping or reformatting the literal
    /// doesn't matter but a superset or subset does.
    @Test("the callback Worker's client-metadata document declares exactly the requested scope")
    func workerMetadataMatches() throws {
        let workerURL = Self.repoRoot.appendingPathComponent("Workers/anglesite-oauth-callback/src/worker.ts")
        let source = try String(contentsOf: workerURL, encoding: .utf8)
        let pattern = try NSRegularExpression(pattern: #"\bscope:\s*["'`]([^"'`]+)["'`]"#)
        let matches = pattern.matches(in: source, range: NSRange(source.startIndex..., in: source))
        #expect(matches.count == 1, "expected one `scope:` in worker.ts, found \(matches.count)")
        let declared = matches.first.flatMap { Range($0.range(at: 1), in: source) }.map { String(source[$0]) }
        #expect(declared == ATProtoOAuthScope.requested)
    }

    /// Scans `Sources/` for the collections the code *writes* — literals passed to `putRecord`,
    /// `put`, or `deleteRecord`, and the `collection` of the POSSE `CreateRecordRequest` body — and
    /// checks each grant allows exactly the actions used: no write without a grant (which would
    /// only fail as a permission error after the owner signed in), and no grant or action no code
    /// uses. Reads (`getRecord`) need no grant and are deliberately not matched.
    @Test("every repo grant allows exactly the actions its collection's write call sites need")
    func grantsTraceToCallSites() throws {
        let nsid = #"([a-z][a-zA-Z0-9-]*(?:\.[a-zA-Z0-9-]+){2,})"#
        let rules: [(NSRegularExpression, Set<ATProtoOAuthScope.Action>)] = [
            // putRecord creates on a new rkey and updates on an existing one.
            (try NSRegularExpression(pattern: #"\b(?:putRecord|put)\(\s*collection:\s*""# + nsid + #"""#), [.create, .update]),
            (try NSRegularExpression(pattern: #"\bdeleteRecord\(\s*collection:\s*""# + nsid + #"""#), [.delete]),
            (try NSRegularExpression(
                pattern: #"struct \w*CreateRecordRequest\b[^}]*?\blet collection = ""# + nsid + #"""#,
                options: .dotMatchesLineSeparators), [.create]),
        ]
        var needed: [String: Set<ATProtoOAuthScope.Action>] = [:]
        let sources = Self.repoRoot.appendingPathComponent("Sources")
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)
        while let file = files?.nextObject() as? URL {
            guard file.pathExtension == "swift", file.lastPathComponent != "ATProtoOAuthClient.swift" else { continue }
            let text = try String(contentsOf: file, encoding: .utf8)
                .split(separator: "\n", omittingEmptySubsequences: false)
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                .joined(separator: "\n")
            for (pattern, actions) in rules {
                for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                    guard let range = Range(match.range(at: 1), in: text) else { continue }
                    needed[String(text[range]), default: []].formUnion(actions)
                }
            }
        }
        #expect(!needed.isEmpty, "the scan found no write call sites; the patterns are out of date")
        let granted = Dictionary(uniqueKeysWithValues: ATProtoOAuthScope.repoGrants.map { ($0.collection, Set($0.actions)) })
        for collection in Set(needed.keys).union(granted.keys).sorted() {
            #expect(granted[collection] == needed[collection],
                    "\(collection): granted \(granted[collection]?.map(\.rawValue).sorted() ?? []), code needs \(needed[collection]?.map(\.rawValue).sorted() ?? [])")
        }
    }
}
