// Sources/AnglesiteCore/Site/SiteConfigFile.swift
import Foundation

/// Line-level editing of `.site-config` — the template-owned `KEY=value` file in `Source/`
/// (distinct from the app-owned `Config/` stores). The transforms are pure functions over the file's
/// contents, so the same ones serve app flows and tests. ``update(in:_:)`` runs them on the file, and
/// is the only way the app changes one that exists. Note the
/// app records a site's domain under the `DOMAIN` key (not `SITE_DOMAIN`) — resolve hosts via
/// `WebsiteAnalyticsAsset.bestHost` rather than reading either key directly.
public enum SiteConfigFile {
    /// The `.site-config` key holding the comma-separated third-party script-origin allowlist
    /// the template folds into its Content-Security-Policy.
    public static let cspKey = "SCRIPT_ALLOW"

    /// The `.site-config` key holding the hosts that an Embed block may show in a frame (#2944). They go
    /// to the policy's `frame-src` only, so unlike ``cspKey`` they can't run code on the page.
    public static let frameKey = "FRAME_ALLOW"

    /// One lock per `.site-config` path. The publish, the Settings tabs and the update of an older site
    /// all change this file, and each holds its own keys in it.
    private static let fileLocks = SharedInstanceCache<NSLock>()

    /// Changes a site's `.site-config` in one step: reads it, applies `edit` and writes the result,
    /// with no other write in between.
    ///
    /// Always change the contents that `edit` receives, never contents read earlier: a copy misses
    /// what other parts of the app wrote since. A missing file reads as empty. A file that exists and
    /// can't be read throws, rather than being replaced by one that holds only the new lines.
    ///
    /// - Parameters:
    ///   - siteDirectory: The site's `Source/` directory.
    ///   - edit: Changes the contents. It runs while the file's lock is held, so it must not call
    ///     back into `update(in:_:)` for the same site.
    /// - Returns: Whether the file changed. An edit that leaves the contents as they are writes
    ///   nothing, so it never dirties the site's git working tree.
    /// - Throws: A read or write error, or whatever `edit` throws. The file is then unchanged.
    @discardableResult
    public static func update(in siteDirectory: URL, _ edit: (inout String) throws -> Void) throws -> Bool {
        let url = siteDirectory.appendingPathComponent(WebsiteAnalyticsAsset.configRelativePath)
        let lock = fileLocks.instance(forKey: url.standardizedFileURL.path) { NSLock() }
        lock.lock()
        defer { lock.unlock() }

        let existing = try WebsiteAnalyticsAsset.loadConfig(siteDirectory: siteDirectory)
        var contents = existing
        try edit(&contents)
        guard contents != existing else { return false }
        try contents.write(to: url, atomically: true, encoding: .utf8)
        return true
    }

    /// Replaces or appends `KEY=value` lines while preserving unrelated lines and their order,
    /// so a hand-edited file survives round-trips (git is the source of truth — the file must
    /// stay editable outside the app). Normalizes CRLF to LF and guarantees exactly one
    /// trailing newline on non-empty output.
    public static func upsert(_ entries: [(key: String, value: String)], into contents: String) -> String {
        // Normalize CRLF to LF so stray \r don't appear in split lines or output.
        let contents = contents.replacingOccurrences(of: "\r\n", with: "\n")
        var lines = contents.isEmpty ? [] : contents.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" { lines.removeLast() }  // normalize trailing newline
        for (key, value) in entries {
            let line = "\(key)=\(value)"
            if let i = lines.firstIndex(where: { $0.hasPrefix("\(key)=") }) {
                lines[i] = line
            } else {
                lines.append(line)
            }
        }
        return lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
    }

    /// Merges `domains` into the existing ``cspKey`` list, deduplicating while preserving the
    /// existing order — so re-running an integration setup never grows the CSP allowlist with
    /// repeated entries.
    public static func addCSPDomains(_ domains: [String], into contents: String) -> String {
        let existing = cspDomains(in: contents)
        var merged = existing
        for d in domains where !merged.contains(d) { merged.append(d) }
        return upsert([(cspKey, merged.joined(separator: ","))], into: contents)
    }

    /// Drops `domains` from the `SCRIPT_ALLOW` list, leaving other entries in place.
    /// No-op when the key is absent — it isn't created just to hold an empty value.
    public static func removeCSPDomains(_ domains: [String], from contents: String) -> String {
        guard contents.split(separator: "\n").contains(where: { $0.hasPrefix("\(cspKey)=") }) else {
            return contents
        }
        let remaining = cspDomains(in: contents).filter { !domains.contains($0) }
        return upsert([(cspKey, remaining.joined(separator: ","))], into: contents)
    }

    private static func cspDomains(in contents: String) -> [String] {
        let existingLine = contents.split(separator: "\n").first { $0.hasPrefix("\(cspKey)=") }
        return existingLine.map { String($0.dropFirst(cspKey.count + 1)) }
            .map { $0.split(separator: ",").map(String.init) } ?? []
    }

    /// The hosts that an Embed block may show in a frame. What isn't a host name is left out, as the
    /// site's own build does.
    public static func frameHosts(in contents: String) -> [String] {
        (value(forKey: frameKey, in: contents) ?? "").split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter(EmbedAddress.isHost)
    }

    /// Lets an Embed block show `host` in a frame. Changes nothing when it already may, or when `host`
    /// isn't a host name.
    public static func allowFrameHost(_ host: String, in contents: String) -> String {
        let hosts = frameHosts(in: contents), host = host.lowercased()
        guard EmbedAddress.isHost(host), !hosts.contains(host) else { return contents }
        return upsert([(frameKey, (hosts + [host]).joined(separator: ","))], into: contents)
    }

    /// Takes the permission of ``allowFrameHost(_:in:)`` back. The key goes with its last host.
    public static func disallowFrameHost(_ host: String, in contents: String) -> String {
        let hosts = frameHosts(in: contents), left = hosts.filter { $0 != host.lowercased() }
        guard left != hosts else { return contents }
        return left.isEmpty ? remove([frameKey], from: contents) : upsert([(frameKey, left.joined(separator: ","))], into: contents)
    }

    /// Removes any `KEY=value` lines for `keys`, preserving unrelated lines and their order — the
    /// deletion counterpart to ``upsert(_:into:)``, which can only overwrite or append, never
    /// delete. A no-op for keys not present.
    public static func remove(_ keys: [String], from contents: String) -> String {
        let contents = contents.replacingOccurrences(of: "\r\n", with: "\n")
        var lines = contents.isEmpty ? [] : contents.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" { lines.removeLast() }
        lines.removeAll { line in keys.contains { line.hasPrefix("\($0)=") } }
        return lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
    }

    /// Reads a single `KEY=value` line's value from `.site-config`-formatted
    /// contents, or `nil` if the key isn't present. Lines starting with `#`
    /// (comments) never match, even if they look like `# KEY=value`.
    public static func value(forKey key: String, in contents: String) -> String? {
        for line in contents.split(separator: "\n") {
            guard line.hasPrefix("\(key)=") else { continue }
            return String(line.dropFirst(key.count + 1))
        }
        return nil
    }
}
