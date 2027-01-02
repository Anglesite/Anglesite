import Foundation

/// Tells an address on the internet from one in the owner's own network, so that a website can't make
/// Anglesite open something there (#1615). The list is the one of the template's
/// `scripts/embeds/net-guard.ts`.
enum NetworkAddress {
    /// The IP addresses of a name, each as 4 or 16 bytes. A test gives its own, to stay off the network.
    typealias Resolve = @Sendable (_ host: String) async throws -> [[UInt8]]

    /// Whether the host of `url` is on the internet: each address that its name has now.
    ///
    /// The connection looks the name up again. A name that changes between the two isn't found here.
    static func isPublic(_ url: URL, resolve: Resolve) async -> Bool {
        guard let address = WebAddress(url.absoluteString), address.isWeb, let host = address.host, isPublic(host: host) else { return false }
        guard bytes(of: host) == nil else { return true }
        // One address in the owner's network is enough to refuse the name.
        guard let addresses = try? await resolve(host), !addresses.isEmpty else { return false }
        return addresses.allSatisfy(isPublic)
    }

    /// Whether a host, as ``WebAddress`` writes it, can be on the internet: `false` for `localhost` and for
    /// an IP address that isn't. A name can still have such an address: see ``isPublic(_:resolve:)``.
    static func isPublic(host: String) -> Bool {
        if let bytes = bytes(of: host) { return isPublic(bytes) }
        let name = host.hasSuffix(".") ? String(host.dropLast()) : host
        return !name.isEmpty && name != "localhost" && !name.hasSuffix(".localhost") && !host.hasPrefix("[")
    }

    /// Whether an IP address of 4 or 16 bytes is on the internet.
    static func isPublic(_ bytes: [UInt8]) -> Bool {
        switch bytes.count {
        case 4:
            switch (bytes[0], bytes[1], bytes[2]) {
            case (0, _, _), (10, _, _), (127, _, _): false         // this network, private, loopback
            case (100, 64...127, _): false                         // 100.64.0.0/10, a provider's own network
            case (169, 254, _), (172, 16...31, _), (192, 168, _): false // link-local, private
            case (192, 0, 0), (198, 18...19, _): false             // IETF, benchmarks
            case (224..., _, _): false                             // multicast, reserved
            default: true
            }
        case 16:
            switch (bytes[0], bytes[1], bytes[2], bytes[3]) {
            // ::ffff:0:0/96 holds an IPv4 address. The rest of ::/8 is loopback and reserved.
            case (0, 0, _, _): bytes[2..<10].allSatisfy { $0 == 0 } && bytes[10] == 0xFF && bytes[11] == 0xFF && isPublic(Array(bytes[12...]))
            // 64:ff9b::/96 is how a network with IPv6 only reaches an IPv4 address.
            case (0, 0x64, 0xFF, 0x9B): bytes[4..<12].allSatisfy { $0 == 0 } && isPublic(Array(bytes[12...]))
            case (0x20, 0x02, _, _): isPublic(Array(bytes[2..<6])) // 2002::/16 also holds one
            case (0, _, _, _), (0xFC...0xFD, _, _, _), (0xFF, _, _, _): false // reserved, unique local, multicast
            case (0xFE, 0x80..., _, _): false                      // link-local, and the old site-local
            default: true
            }
        default: false
        }
    }

    /// The bytes of an IP address as ``WebAddress`` writes it, or `nil` for a name.
    private static func bytes(of host: String) -> [UInt8]? {
        if host.hasPrefix("["), host.hasSuffix("]") {
            let halves = host.dropFirst().dropLast().components(separatedBy: "::")
                .map { $0.split(separator: ":").compactMap { UInt16($0, radix: 16) } }
            let pieces = halves.count == 1 ? halves[0]
                : halves[0] + Array(repeating: 0, count: max(0, 8 - halves[0].count - halves[1].count)) + halves[1]
            return pieces.count == 8 ? pieces.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] } : nil
        }
        let labels = (host.hasSuffix(".") ? host.dropLast() : host[...]).split(separator: ".", omittingEmptySubsequences: false)
        let octets = labels.compactMap { UInt8($0) }
        return labels.count == 4 && octets.count == 4 ? octets : nil
    }

    /// Asks the system. The call can't be stopped, so it runs on a thread of its own, and a name server that
    /// doesn't answer makes the caller wait no longer than the system does.
    static let systemResolve: Resolve = { host in
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result { try SystemDomainResolutionProbe.addresses(of: host) })
            }
        }
    }
}
