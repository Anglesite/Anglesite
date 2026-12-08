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
    /// breaks every sign-in (a narrower Worker) or silently over-declares (a wider one).
    @Test("the callback Worker's client-metadata document declares exactly the requested scope")
    func workerMetadataMatches() throws {
        let workerURL = Self.repoRoot.appendingPathComponent("Workers/anglesite-oauth-callback/src/worker.ts")
        let source = try String(contentsOf: workerURL, encoding: .utf8)
        #expect(source.contains("\"\(ATProtoOAuthScope.requested)\""))
        #expect(!source.contains("transition:generic\""))
    }

    /// Scans `Sources/` for the collection literals the atproto clients are called with. A new
    /// write to a collection with no grant would fail at runtime with a permission error only after
    /// the owner signed in; this catches it at test time instead. The reverse check keeps the
    /// scope from carrying a grant for a feature that was removed.
    @Test("every collection the code names has a repo grant, and every grant is used")
    func grantsTraceToCallSites() throws {
        let sources = Self.repoRoot.appendingPathComponent("Sources")
        let pattern = try NSRegularExpression(
            pattern: #"(?:collection: |let collection = )"([a-z][a-zA-Z0-9-]*(?:\.[a-zA-Z0-9-]+){2,})""#)
        var used: Set<String> = []
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)
        while let file = files?.nextObject() as? URL {
            guard file.pathExtension == "swift", file.lastPathComponent != "ATProtoOAuthClient.swift" else { continue }
            let text = try String(contentsOf: file, encoding: .utf8)
            for line in text.split(separator: "\n") where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
                let line = String(line)
                for match in pattern.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
                    if let range = Range(match.range(at: 1), in: line) { used.insert(String(line[range])) }
                }
            }
        }
        let granted = Set(ATProtoOAuthScope.repoGrants.map(\.collection))
        #expect(!used.isEmpty, "the scan found no collection literals; the pattern is out of date")
        #expect(used.subtracting(granted).isEmpty, "written but not granted: \(used.subtracting(granted).sorted())")
        #expect(granted.subtracting(used).isEmpty, "granted but never written: \(granted.subtracting(used).sorted())")
    }
}
