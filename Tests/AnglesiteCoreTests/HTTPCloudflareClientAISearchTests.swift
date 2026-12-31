import Testing
import Foundation
@testable import AnglesiteCore

struct HTTPCloudflareClientAISearchTests {
    @Test("createAISearchInstance resolves the account then POSTs id/type/source to the instances endpoint")
    func createsInstance() async throws {
        let spy = TransportSpy()
        let accountsJSON = #"{"success":true,"errors":[],"result":[{"id":"acct1"}]}"#
        let createJSON = #"{"success":true,"errors":[],"result":{"id":"example-com"}}"#
        let client = HTTPCloudflareClient(transport: spyTransport([
            "/accounts?per_page=1": (200, accountsJSON),
            "/ai-search/namespaces/default/instances": (200, createJSON),
        ], spy: spy))

        let instance = try await client.createAISearchInstance(
            domain: "example.com", instanceID: "example-com", apiToken: "test-token")

        #expect(instance.id == "example-com")
        #expect(instance.name == "example-com")
        let postReq = try #require(spy.requests.first { $0.httpMethod == "POST" })
        #expect(postReq.url?.path.hasSuffix("/accounts/acct1/ai-search/namespaces/default/instances") == true)
        let body = try #require(postReq.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        #expect(body["id"] as? String == "example-com")
        #expect(body["type"] as? String == "web-crawler")
        #expect(body["source"] as? String == "example.com")
    }

    @Test("createAISearchInstance maps a 400 with Cloudflare code 7028 to .missingSitemap")
    func createInstanceMissingSitemap() async throws {
        let accountsJSON = #"{"success":true,"errors":[],"result":[{"id":"acct1"}]}"#
        let errorJSON = #"{"success":false,"errors":[{"code":7028,"message":"missing_sitemap: no sitemap found for source"}],"result":null}"#
        let client = HTTPCloudflareClient(transport: fakeTransport([
            "/accounts?per_page=1": (200, accountsJSON),
            "/ai-search/namespaces/default/instances": (400, errorJSON),
        ]))
        await #expect(throws: AISearchProvisionError.missingSitemap) {
            try await client.createAISearchInstance(domain: "example.com", instanceID: "example-com", apiToken: "t")
        }
    }

    @Test("createAISearchInstance maps a 400 with Cloudflare code 7022 to .instanceAlreadyExists")
    func createInstanceAlreadyExists() async throws {
        let accountsJSON = #"{"success":true,"errors":[],"result":[{"id":"acct1"}]}"#
        let errorJSON = #"{"success":false,"errors":[{"code":7022,"message":"An instance with this name already exists in the namespace."}],"result":null}"#
        let client = HTTPCloudflareClient(transport: fakeTransport([
            "/accounts?per_page=1": (200, accountsJSON),
            "/ai-search/namespaces/default/instances": (400, errorJSON),
        ]))
        await #expect(throws: AISearchProvisionError.instanceAlreadyExists) {
            try await client.createAISearchInstance(domain: "example.com", instanceID: "example-com", apiToken: "t")
        }
    }

    @Test("createAISearchInstance surfaces other 400 error bodies as .api with Cloudflare's message")
    func createInstanceOther400WithMessage() async throws {
        let accountsJSON = #"{"success":true,"errors":[],"result":[{"id":"acct1"}]}"#
        let errorJSON = #"{"success":false,"errors":[{"code":7003,"message":"instance already exists"}],"result":null}"#
        let client = HTTPCloudflareClient(transport: fakeTransport([
            "/accounts?per_page=1": (200, accountsJSON),
            "/ai-search/namespaces/default/instances": (400, errorJSON),
        ]))
        await #expect(throws: CloudflareError.api(message: "instance already exists")) {
            try await client.createAISearchInstance(domain: "example.com", instanceID: "example-com", apiToken: "t")
        }
    }

    @Test("createAISearchInstance falls back to .http(400) when the error body doesn't decode")
    func createInstance400Undecodable() async throws {
        let accountsJSON = #"{"success":true,"errors":[],"result":[{"id":"acct1"}]}"#
        let client = HTTPCloudflareClient(transport: fakeTransport([
            "/accounts?per_page=1": (200, accountsJSON),
            "/ai-search/namespaces/default/instances": (400, "<html>Bad Request</html>"),
        ]))
        await #expect(throws: CloudflareError.http(status: 400)) {
            try await client.createAISearchInstance(domain: "example.com", instanceID: "example-com", apiToken: "t")
        }
    }

    @Test("createAISearchInstance surfaces .unauthorized on a 403")
    func createInstanceUnauthorized() async throws {
        let accountsJSON = #"{"success":true,"errors":[],"result":[{"id":"acct1"}]}"#
        let client = HTTPCloudflareClient(transport: fakeTransport([
            "/accounts?per_page=1": (200, accountsJSON),
            "/ai-search/namespaces/default/instances": (403, #"{"success":false,"errors":[{"message":"missing scope"}]}"#),
        ]))
        await #expect(throws: CloudflareError.unauthorized) {
            try await client.createAISearchInstance(domain: "example.com", instanceID: "example-com", apiToken: "t")
        }
    }

    @Test("aiSearchInstanceSource GETs the instance and returns its configured source")
    func fetchesInstanceSource() async throws {
        let spy = TransportSpy()
        let accountsJSON = #"{"success":true,"errors":[],"result":[{"id":"acct1"}]}"#
        let getJSON = #"{"success":true,"errors":[],"result":{"source":"example.com"}}"#
        let client = HTTPCloudflareClient(transport: spyTransport([
            "/accounts?per_page=1": (200, accountsJSON),
            "/ai-search/namespaces/default/instances/example-com": (200, getJSON),
        ], spy: spy))

        let source = try await client.aiSearchInstanceSource(instanceID: "example-com", apiToken: "test-token")

        #expect(source == "example.com")
        let getReq = try #require(spy.requests.first { $0.httpMethod == "GET" && $0.url?.path.contains("ai-search") == true })
        #expect(getReq.url?.path.hasSuffix("/accounts/acct1/ai-search/namespaces/default/instances/example-com") == true)
    }

    @Test("setSearchForAgents PATCHes the zone setting with on/off")
    func setsSearchForAgentsSetting() async throws {
        let spy = TransportSpy()
        let okJSON = #"{"success":true,"errors":[],"result":{"id":"search_for_agents","value":"on"}}"#
        let client = HTTPCloudflareClient(transport: spyTransport([
            "/zones/z1/settings/search_for_agents": (200, okJSON),
        ], spy: spy))

        try await client.setSearchForAgents(zoneID: "z1", enabled: true, apiToken: "test-token")
        try await client.setSearchForAgents(zoneID: "z1", enabled: false, apiToken: "test-token")

        let patchReqs = spy.requests.filter { $0.httpMethod == "PATCH" }
        #expect(patchReqs.count == 2)
        #expect(patchReqs[0].url?.path.hasSuffix("/zones/z1/settings/search_for_agents") == true)
        let firstBody = try #require(patchReqs[0].httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        let secondBody = try #require(patchReqs[1].httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        #expect(firstBody["value"] as? String == "on")
        #expect(secondBody["value"] as? String == "off")
    }

    @Test("setSearchForAgents surfaces .unauthorized on a 403")
    func setSearchForAgentsUnauthorized() async throws {
        let client = HTTPCloudflareClient(transport: fakeTransport([
            "/zones/z1/settings/search_for_agents": (403, #"{"success":false,"errors":[{"message":"missing scope"}]}"#),
        ]))
        await #expect(throws: CloudflareError.unauthorized) {
            try await client.setSearchForAgents(zoneID: "z1", enabled: true, apiToken: "t")
        }
    }

    @Test("linkSearchForAgents PUTs search_for_agents to the default namespace instance")
    func linksSearchForAgents() async throws {
        let spy = TransportSpy()
        let accountsJSON = #"{"success":true,"errors":[],"result":[{"id":"acct1"}]}"#
        let okJSON = #"{"success":true,"errors":[],"result":{"id":"example-com"}}"#
        let client = HTTPCloudflareClient(transport: spyTransport([
            "/accounts?per_page=1": (200, accountsJSON),
            "/ai-search/namespaces/default/instances/example-com": (200, okJSON),
        ], spy: spy))

        try await client.linkSearchForAgents(
            instanceID: "example-com", zoneID: "z1", zoneName: "example.com",
            hostname: "example.com", apiToken: "test-token")

        let putReq = try #require(spy.requests.first { $0.httpMethod == "PUT" })
        #expect(putReq.url?.path.hasSuffix("/accounts/acct1/ai-search/namespaces/default/instances/example-com") == true)
        let body = try #require(putReq.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        let link = try #require(body["search_for_agents"] as? [String: String])
        #expect(link["zone_id"] == "z1")
        #expect(link["zone_name"] == "example.com")
        #expect(link["hostname"] == "example.com")
    }

    @Test("linkSearchForAgents surfaces .unauthorized on a 403")
    func linkSearchForAgentsUnauthorized() async throws {
        let accountsJSON = #"{"success":true,"errors":[],"result":[{"id":"acct1"}]}"#
        let client = HTTPCloudflareClient(transport: fakeTransport([
            "/accounts?per_page=1": (200, accountsJSON),
            "/ai-search/namespaces/default/instances/example-com": (403, #"{"success":false,"errors":[{"message":"missing scope"}]}"#),
        ]))
        await #expect(throws: CloudflareError.unauthorized) {
            try await client.linkSearchForAgents(
                instanceID: "example-com", zoneID: "z1", zoneName: "example.com",
                hostname: "example.com", apiToken: "t")
        }
    }
}
