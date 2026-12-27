#if canImport(CloudKit)
import CloudKit
import Foundation
import os

/// Leaves and finds ``RemoteSessionRequest`` records in the owner's private CloudKit database (#1432).
///
/// The same two mechanisms as ``CloudKitPairingService``: a silent push wakes the Mac's helper, and a
/// slow poll finds what a lost push left behind. A Mac takes a request by deleting its record, and
/// that is also how the device sees that its Mac answered.
public actor CloudKitSessionRequests: RemoteSessionRequestPosting {
    private static let logger = Logger(subsystem: "io.dwk.anglesite", category: "CloudKitSessionRequests")

    /// Fixed, so that a helper that starts again registers the same subscription.
    public static let subscriptionID = "anglesite-session-request"

    private let database: CKDatabase
    private let pollInterval: Duration
    private let stream: AsyncStream<RemoteSessionRequest>
    private let continuation: AsyncStream<RemoteSessionRequest>.Continuation
    private var pollTask: Task<Void, Never>?
    /// Requests that were handed out, so that a poll before the deletion doesn't repeat them.
    private var emitted: Set<String> = []

    /// - Parameters:
    ///   - container: The container that the pairing uses. Only make one in a process that carries the
    ///     CloudKit entitlement: without it, making a `CKContainer` ends the process.
    ///   - pollInterval: How often the Mac looks without a push.
    public init(container: CKContainer, pollInterval: Duration = .seconds(15)) {
        self.database = container.privateCloudDatabase
        self.pollInterval = pollInterval
        (stream, continuation) = AsyncStream<RemoteSessionRequest>.makeStream()
    }

    // MARK: The device's end

    /// See ``RemoteSessionRequestPosting``.
    public func post(_ request: RemoteSessionRequest) async throws {
        let (results, _) = try await database.modifyRecords(
            saving: [request.makeCloudKitRecord()], deleting: [], savePolicy: .allKeys, atomically: true)
        for (_, result) in results { _ = try result.get() }
    }

    /// See ``RemoteSessionRequestPosting``.
    public func isWaiting(sessionID: String) async throws -> Bool {
        do {
            _ = try await database.record(for: RemoteSessionRequest.recordID(sessionID: sessionID))
            return true
        } catch let error as CKError where error.code == .unknownItem {
            return false
        }
    }

    /// See ``RemoteSessionRequestPosting``.
    public func withdraw(sessionID: String) async {
        do {
            _ = try await database.deleteRecord(withID: RemoteSessionRequest.recordID(sessionID: sessionID))
        } catch {
            Self.logger.info("session request not removed: \(error, privacy: .public)")
        }
    }

    // MARK: The Mac's end

    /// The requests that lie in the database now, and each new one. Call it once.
    public nonisolated func requests() -> AsyncStream<RemoteSessionRequest> {
        Task { await self.startObserving() }
        return stream
    }

    /// Looks now, if the push that came in is about a session request.
    ///
    /// - Returns: Whether it was.
    @discardableResult
    public nonisolated func handleRemoteNotification(_ userInfo: [AnyHashable: Any]) -> Bool {
        guard CKNotification(fromRemoteNotificationDictionary: userInfo)?.subscriptionID == Self.subscriptionID
        else { return false }
        Task { await self.refresh() }
        return true
    }

    private func startObserving() {
        guard pollTask == nil else { return }
        // The helper observes for as long as it runs, so the strong capture is what keeps this alive.
        pollTask = Task {
            await self.registerSubscription()
            while !Task.isCancelled {
                await self.refresh()
                try? await Task.sleep(for: self.pollInterval)
            }
        }
    }

    /// Without the subscription, the poll still finds each request, only later.
    private func registerSubscription() async {
        let subscription = CKQuerySubscription(
            recordType: RemoteSessionRequest.cloudKitRecordType, predicate: NSPredicate(value: true),
            subscriptionID: Self.subscriptionID, options: [.firesOnRecordCreation])
        let info = CKSubscription.NotificationInfo()
        info.shouldSendContentAvailable = true
        subscription.notificationInfo = info
        do {
            _ = try await database.save(subscription)
        } catch {
            Self.logger.warning("session request subscription failed, polling only: \(error, privacy: .public)")
        }
    }

    private func refresh() async {
        // By date rather than "every record", which CloudKit refuses until someone adds an index on
        // the record name by hand.
        let query = CKQuery(
            recordType: RemoteSessionRequest.cloudKitRecordType,
            predicate: NSPredicate(format: "createdAt > %@", Date(timeIntervalSince1970: 0) as NSDate))
        do {
            let (results, _) = try await database.records(matching: query, resultsLimit: 50)
            for (_, result) in results {
                guard let record = try? result.get(), let request = RemoteSessionRequest(record: record),
                      emitted.insert(request.sessionID).inserted
                else { continue }
                continuation.yield(request)
            }
        } catch {
            Self.logger.warning("session request query failed: \(error, privacy: .public)")
        }
    }
}

extension RemoteSessionRequest {
    static let cloudKitRecordType = "SessionRequestRecord"

    static func recordID(sessionID: String) -> CKRecord.ID {
        CKRecord.ID(recordName: "session-request-\(sessionID)")
    }

    func makeCloudKitRecord() -> CKRecord {
        let record = CKRecord(recordType: Self.cloudKitRecordType, recordID: Self.recordID(sessionID: sessionID))
        record["sessionID"] = sessionID as CKRecordValue
        record["deviceID"] = deviceID as CKRecordValue
        record["macPublicKey"] = macPublicKey as CKRecordValue
        record["siteID"] = siteID as CKRecordValue
        record["createdAt"] = createdAt as CKRecordValue
        record["signature"] = signature as CKRecordValue
        return record
    }

    /// `nil` for a record that isn't a request. What a shared database holds is untrusted.
    init?(record: CKRecord) {
        guard record.recordType == Self.cloudKitRecordType,
              let sessionID = record["sessionID"] as? String,
              let deviceID = record["deviceID"] as? String,
              let macPublicKey = record["macPublicKey"] as? Data,
              let siteID = record["siteID"] as? String,
              let createdAt = record["createdAt"] as? Date,
              let signature = record["signature"] as? Data
        else { return nil }
        self.init(
            sessionID: sessionID, deviceID: deviceID, macPublicKey: macPublicKey, siteID: siteID,
            createdAt: createdAt, signature: signature)
    }
}
#endif
