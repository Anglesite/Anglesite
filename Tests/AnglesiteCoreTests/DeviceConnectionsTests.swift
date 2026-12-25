import Testing
@testable import AnglesiteCore

@Suite("DeviceConnections")
struct DeviceConnectionsTests {
    @Test("only a build that says YES can connect")
    func availability() {
        #expect(DeviceConnections.areAvailable(info: ["AnglesiteCloudKitEnabled": "YES"]))
        #expect(!DeviceConnections.areAvailable(info: ["AnglesiteCloudKitEnabled": "NO"]))
        #expect(!DeviceConnections.areAvailable(info: ["AnglesiteCloudKitEnabled": ""]))
        #expect(!DeviceConnections.areAvailable(info: [:]))
    }
}
