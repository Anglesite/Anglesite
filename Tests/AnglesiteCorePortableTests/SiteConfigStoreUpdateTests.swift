import Foundation
import Testing
@testable import AnglesiteCore

/// `SiteConfigStore.update`, the one way to change a site's `settings.plist`: nothing that another
/// writer, or a newer version of the app, put in the file is lost.
struct SiteConfigStoreUpdateTests {
    private func tempConfigDir() throws -> URL {
        let d = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("siteconfig-update-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("Config", isDirectory: true)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    @Test("updates from many stores at the same time all reach the file")
    func overlappingUpdatesKeepEveryChange() async throws {
        let dir = try tempConfigDir()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let names = (0..<60).map { "https://mod\($0).example/actor" }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for name in names {
                group.addTask {
                    // Its own store each time, as the app's callers do.
                    try await SiteConfigStore(configDirectory: dir).update {
                        $0.moderators = ($0.moderators ?? []) + [name]
                    }
                }
            }
            try await group.waitForAll()
        }
        #expect(Set(try SiteConfigStore.read(from: dir).moderators ?? []) == Set(names))
    }

    /// The raw keys of `settings.plist`, so a test can see fields that `SiteSettings` drops.
    private func rawSettings(in dir: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: dir.appendingPathComponent("settings.plist"))
        return try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    private func writeRaw(_ fields: [String: Any], in dir: URL) throws {
        try PropertyListSerialization.data(fromPropertyList: fields, format: .xml, options: 0)
            .write(to: dir.appendingPathComponent("settings.plist"))
    }

    @Test("an update keeps fields that a newer version of the app wrote")
    func updateKeepsUnknownFields() throws {
        let dir = try tempConfigDir()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        try writeRaw([
            "displayName": "Acme",
            "fromTheFuture": ["a", "b"],
            "provisionedWorkerResources": ["kvNamespaceID": "kv-id", "futureResource": "f-id"],
        ], in: dir)

        try SiteConfigStore.update(in: dir) {
            $0.workerDeployed = true
            $0.provisionedWorkerResources?.d1DatabaseID = "d1-id"
        }

        let raw = try rawSettings(in: dir)
        #expect(raw["fromTheFuture"] as? [String] == ["a", "b"])
        #expect(raw["workerDeployed"] as? Bool == true)
        #expect(raw["displayName"] as? String == "Acme")
        let resources = try #require(raw["provisionedWorkerResources"] as? [String: Any])
        #expect(resources["futureResource"] as? String == "f-id")
        #expect(resources["kvNamespaceID"] as? String == "kv-id")
        #expect(resources["d1DatabaseID"] as? String == "d1-id")
    }

    @Test("clearing a field removes it from the file, also when there are unknown fields")
    func updateClearsKnownFields() throws {
        let dir = try tempConfigDir()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        try writeRaw([
            "displayName": "Acme", "fromTheFuture": 1,
            "provisionedWorkerResources": ["kvNamespaceID": "kv-id", "d1DatabaseID": "d1-id", "futureResource": "f-id"],
        ], in: dir)

        try SiteConfigStore.update(in: dir) {
            $0.displayName = nil
            $0.provisionedWorkerResources?.d1DatabaseID = nil
        }
        var raw = try rawSettings(in: dir)
        #expect(raw["displayName"] == nil)
        #expect(raw["fromTheFuture"] as? Int == 1)
        #expect(Set((raw["provisionedWorkerResources"] as? [String: Any] ?? [:]).keys) == ["kvNamespaceID", "futureResource"])

        try SiteConfigStore.update(in: dir) { $0.provisionedWorkerResources = nil }
        raw = try rawSettings(in: dir)
        #expect(raw["provisionedWorkerResources"] == nil)
    }

    @Test("an update drops the fields that this version replaced")
    func updateDropsRetiredFields() throws {
        let dir = try tempConfigDir()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        try writeRaw([
            "inboxCaptureAccountID": "acct-1", "inboxCaptureKVNamespaceID": "ns-1",
            "webmentionReceivePaidPlanAcknowledged": true,
        ], in: dir)

        let saved = try SiteConfigStore.update(in: dir) { $0.inboxCaptureEnabled = true }

        #expect(saved.provisionedWorkerResources?.inboxAccountID == "acct-1")
        #expect(Set(try rawSettings(in: dir).keys) == ["inboxCaptureEnabled", "provisionedWorkerResources"])
    }

    @Test("one field that this version can't read costs no other field, and stays in the file", arguments: [
        // A field that a newer version stores as another type: at the top level, in a record, in a list.
        (["displayName": 3] as [String: any Sendable], "displayName"),
        (["provisionedWorkerResources": ["kvNamespaceID": ["a", "b"], "d1DatabaseID": "d1-id"] as [String: any Sendable]],
         "provisionedWorkerResources"),
        (["moderators": ["https://mod.example/actor", 7] as [any Sendable]], "moderators"),
    ])
    func unreadableFieldIsKept(fields: [String: any Sendable], key: String) throws {
        let dir = try tempConfigDir()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let raw = fields.merging(["workerDeployed": true, "activeWorkerIDs": ["websub"]]) { $1 }
        try writeRaw(raw, in: dir)
        #expect(try SiteConfigStore.read(from: dir).workerDeployed == true)

        let saved = try SiteConfigStore.update(in: dir) { $0.workerProvisioned = true }

        #expect(saved.workerDeployed == true)
        #expect(saved.activeWorkerIDs == ["websub"])
        let expected = raw.merging(["workerProvisioned": true]) { $1 }
        #expect(NSDictionary(dictionary: try rawSettings(in: dir)).isEqual(NSDictionary(dictionary: expected)))
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["settings.plist"])
        if key == "provisionedWorkerResources" {
            #expect(saved.provisionedWorkerResources?.d1DatabaseID == "d1-id")
        }
    }

    @Test("a value that this version sets replaces one that it can't read")
    func setValueReplacesUnreadableField() throws {
        let dir = try tempConfigDir()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        try writeRaw(["displayName": 3, "fromTheFuture": 1], in: dir)
        try SiteConfigStore.update(in: dir) { $0.displayName = "Acme" }
        #expect(try SiteConfigStore.read(from: dir).displayName == "Acme")
        #expect(try rawSettings(in: dir)["fromTheFuture"] as? Int == 1)
    }

    @Test("an update of a damaged file keeps the old one beside the new one")
    func damagedFileIsKept() async throws {
        let dir = try tempConfigDir()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let damaged = Data("not a plist".utf8)
        try damaged.write(to: dir.appendingPathComponent("settings.plist"))

        try await SiteConfigStore(configDirectory: dir).update { $0.workerDeployed = true }

        #expect(try SiteConfigStore.read(from: dir) == SiteSettings(workerDeployed: true))
        let kept = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("settings.damaged-") }
        #expect(kept.count == 1)
        #expect(try Data(contentsOf: dir.appendingPathComponent(try #require(kept.first))) == damaged)
    }

    @Test("an update whose change throws writes nothing")
    func updateThatThrowsWritesNothing() throws {
        struct Stop: Error {}
        let dir = try tempConfigDir()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        try SiteConfigStore.write(SiteSettings(displayName: "Acme"), to: dir)

        #expect(throws: Stop.self) {
            try SiteConfigStore.update(in: dir) {
                $0.displayName = "Other"
                throw Stop()
            }
        }
        #expect(try SiteConfigStore.read(from: dir).displayName == "Acme")
    }
}
