import AnglesiteCore
import Foundation
import Testing
@testable import AnglesiteP2P
#if canImport(CloudKit)
import CloudKit
#endif

/// The signed request that opens a session on the Mac (#1432).
@Suite("RemoteSessionRequest")
struct RemoteSessionRequestTests {
    private let phone = DevicePairingKeyPair()
    private let mac = DevicePairingKeyPair()

    private func makeRequest() throws -> RemoteSessionRequest {
        try .signed(siteID: "site-1", deviceID: "phone-1", macPublicKey: mac.publicKeyData, with: phone)
    }

    @Test("holds only for the key that signed it")
    func signature() throws {
        let request = try makeRequest()
        #expect(request.isSigned(by: phone.publicKeyData))
        #expect(!request.isSigned(by: mac.publicKeyData))
    }

    @Test("no part can be exchanged after signing")
    func tampering() throws {
        let request = try makeRequest()
        func with(
            session: String? = nil, device: String? = nil, mac: Data? = nil, site: String? = nil, date: Date? = nil
        ) -> RemoteSessionRequest {
            RemoteSessionRequest(
                sessionID: session ?? request.sessionID, deviceID: device ?? request.deviceID,
                macPublicKey: mac ?? request.macPublicKey, siteID: site ?? request.siteID,
                createdAt: date ?? request.createdAt, signature: request.signature)
        }
        #expect(with().isSigned(by: phone.publicKeyData))
        let changed = [
            with(session: "other"), with(device: "other"), with(mac: phone.publicKeyData), with(site: "site-2"),
            with(date: request.createdAt + 60),
        ]
        for other in changed { #expect(!other.isSigned(by: phone.publicKeyData)) }
    }

    @Test("the device's identifier follows from its key")
    func deviceID() {
        let identity = RemoteDeviceIdentity(key: phone, displayName: "iPhone")
        #expect(identity.deviceID == RemoteDeviceIdentity(key: phone, displayName: "iPad").deviceID)
        #expect(identity.deviceID != RemoteDeviceIdentity(key: mac, displayName: "iPhone").deviceID)
        #expect(identity.deviceID.count == 32)
    }

    #if canImport(CloudKit)
    @Test("survives iCloud, signature included")
    func record() throws {
        let request = try makeRequest()
        let decoded = try #require(RemoteSessionRequest(record: request.makeCloudKitRecord()))
        #expect(decoded == request)
        #expect(decoded.isSigned(by: phone.publicKeyData))
    }

    @Test("a record that isn't a request is skipped")
    func foreignRecord() throws {
        let record = try makeRequest().makeCloudKitRecord()
        record["signature"] = nil
        #expect(RemoteSessionRequest(record: record) == nil)
        #expect(RemoteSessionRequest(record: CKRecord(recordType: "SomethingElse")) == nil)
    }
    #endif
}
