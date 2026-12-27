import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(WinSDK)
import WinSDK
#endif

/// Whose servers an IP address belongs to, for ``SiteHostAudit`` (#1994).
enum HostAddress {
    /// Cloudflare's addresses, from [cloudflare.com/ips](https://www.cloudflare.com/ips/) (list of
    /// September 28, 2023, read December 24, 2026). A site behind Cloudflare answers with one of
    /// these, whichever account it is on, so such an answer never shows whose site it is.
    ///
    /// The list can grow, and a large company can bring its own addresses. So an address outside
    /// it isn't proof by itself: ``SiteHostAudit`` also looks at the domain's nameservers.
    static let cloudflare = ranges([
        "103.21.244.0/22", "103.22.200.0/22", "103.31.4.0/22", "104.16.0.0/13", "104.24.0.0/14",
        "108.162.192.0/18", "131.0.72.0/22", "141.101.64.0/18", "162.158.0.0/15", "172.64.0.0/13",
        "173.245.48.0/20", "188.114.96.0/20", "190.93.240.0/20", "197.234.240.0/22", "198.41.128.0/17",
        "2400:cb00::/32", "2606:4700::/32", "2803:f800::/32", "2405:b500::/32", "2405:8100::/32",
        "2a06:98c0::/29", "2c0f:f248::/32",
    ])

    /// The addresses GitHub gives for a domain on GitHub Pages
    /// ([its instructions](https://docs.github.com/en/pages/configuring-a-custom-domain-for-your-github-pages-site/managing-a-custom-domain-for-your-github-pages-site)).
    static let gitHubPages = ranges([
        "185.199.108.153/32", "185.199.109.153/32", "185.199.110.153/32", "185.199.111.153/32",
        "2606:50c0:8000::153/128", "2606:50c0:8001::153/128", "2606:50c0:8002::153/128", "2606:50c0:8003::153/128",
    ])

    /// Addresses that lead to no server. Cloudflare
    /// [advises them](https://developers.cloudflare.com/dns/manage-dns-records/how-to/create-dns-records/#originless-setups)
    /// for a record whose visitors a Worker or a redirect rule answers.
    static let placeholder = ranges(["192.0.2.0/24", "100::/64"])

    /// Whether `address` is in one of `ranges`. `false` for text that is no IP address.
    static func isAddress(_ address: String, in ranges: [Range]) -> Bool {
        guard let bytes = bytes(of: address) else { return false }
        return ranges.contains { $0.contains(bytes) }
    }

    /// A host name in lower case with no final dot, as a DNS answer and a Cloudflare record can
    /// each write it differently.
    static func normalizedName(_ name: String) -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return name.hasSuffix(".") ? String(name.dropLast()) : name
    }

    /// The addresses that begin with the same `prefix` bits as `network`.
    struct Range: Sendable, Equatable {
        let network: [UInt8]
        let prefix: Int

        /// Reads `address/prefix`. `nil` when it isn't that.
        init?(_ text: String) {
            let parts = text.split(separator: "/")
            guard parts.count == 2, let network = HostAddress.bytes(of: String(parts[0])),
                  let prefix = Int(parts[1]), (0...(network.count * 8)).contains(prefix) else { return nil }
            self.network = network
            self.prefix = prefix
        }

        func contains(_ address: [UInt8]) -> Bool {
            guard address.count == network.count else { return false }
            let whole = prefix / 8, rest = prefix % 8
            guard address.prefix(whole) == network.prefix(whole) else { return false }
            guard rest > 0 else { return true }
            let mask = ~(UInt8.max >> rest)
            return address[whole] & mask == network[whole] & mask
        }
    }

    private static func ranges(_ texts: [String]) -> [Range] { texts.compactMap(Range.init) }

    /// The 4 or 16 bytes of an IP address.
    static func bytes(of address: String) -> [UInt8]? {
        for (family, length) in [(AF_INET, 4), (AF_INET6, 16)] {
            var bytes = [UInt8](repeating: 0, count: length)
            if inet_pton(family, address, &bytes) == 1 { return bytes }
        }
        return nil
    }
}
