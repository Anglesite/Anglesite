import Foundation
import Testing
@testable import AnglesiteCore

/// Which addresses are on the internet, and which are in the owner's own network.
@Suite("Addresses on the internet")
struct NetworkAddressTests {
    @Test("An address in the owner's network isn't public", arguments: [
        "localhost", "a.localhost", "127.0.0.1", "127.0.0.1.", "10.1.2.3", "100.64.0.1", "169.254.169.254", "172.31.0.1", "192.168.0.1", "0.0.0.0",
        "224.0.0.1", "255.255.255.255", "[::1]", "[::]", "[::ffff:10.0.0.1]", "[fe80::1]", "[fd00::1]", "[ff02::1]", "[64:ff9b::192.168.0.1]",
        "[2002:7f00:1::]", "0x7f000001", "2130706433",
    ])
    func privateHosts(host: String) throws {
        #expect(!NetworkAddress.isPublic(host: try #require(WebAddress("https://\(host)/")?.host)))
    }

    @Test("Names and other addresses are", arguments: [
        "old.example", "10.example", "93.184.216.34", "100.128.0.1", "172.32.0.1", "[2606:2800:220:1::1]", "[::ffff:93.184.216.34]",
        "[64:ff9b::93.184.216.34]",
    ])
    func publicHosts(host: String) throws {
        #expect(NetworkAddress.isPublic(host: try #require(WebAddress("https://\(host)/")?.host)))
    }

    @Test("A name counts only when each of its addresses is public")
    func names() async {
        let names: [String: [[UInt8]]] = [
            "open.example": [[93, 184, 216, 34]], "home.example": [[192, 168, 1, 1]], "both.example": [[93, 184, 216, 34], [127, 0, 0, 1]], "none.example": [],
        ]
        let resolve: NetworkAddress.Resolve = { host in
            guard let addresses = names[host] else { throw URLError(.cannotFindHost) }
            return addresses
        }
        #expect(await NetworkAddress.isPublic(URL(string: "https://open.example/a")!, resolve: resolve))
        for host in ["home", "both", "none", "unknown"] {
            #expect(await !NetworkAddress.isPublic(URL(string: "https://\(host).example/")!, resolve: resolve), "\(host)")
        }
        // An IP address has no name to look up.
        #expect(await NetworkAddress.isPublic(URL(string: "https://93.184.216.34/")!, resolve: resolve))
        #expect(await !NetworkAddress.isPublic(URL(string: "ftp://open.example/")!, resolve: resolve))
    }

    @Test("The system knows the address of this computer")
    func system() async throws {
        let addresses = try await NetworkAddress.systemResolve("localhost")
        #expect(!addresses.isEmpty && addresses.allSatisfy { !NetworkAddress.isPublic($0) })
    }
}
