import Foundation
import Testing
@testable import AnglesiteCore

/// The shared, lock-guarded ISO 8601 formatters (#1825).
@Suite("ISO8601Timestamp")
struct ISO8601TimestampTests {
    /// 2026-06-26T12:00:00Z
    private static let noon = Date(timeIntervalSince1970: 1_782_475_200)

    @Test("Reads whole and fractional seconds, in UTC or with an offset", arguments: [
        ("2026-06-26T12:00:00Z", 0.0),
        ("2026-06-26T05:00:00-07:00", 0.0),
        ("2026-06-26T12:00:00.000Z", 0.0),
        ("2026-06-26T12:00:00.250Z", 0.25),
        ("2026-06-26T05:00:00.250-07:00", 0.25),
    ])
    func parses(text: String, fraction: Double) throws {
        let date = try #require(ISO8601Timestamp.date(from: text))
        #expect(abs(date.timeIntervalSince(Self.noon) - fraction) < 0.001)
    }

    @Test("Rejects text that is not a full timestamp", arguments: ["", "2026-06-26", "2026-06-26 12:00:00", "June 26"])
    func rejects(text: String) {
        #expect(ISO8601Timestamp.date(from: text) == nil)
    }

    @Test("Writes each form exactly")
    func writes() {
        #expect(ISO8601Timestamp.string(from: Self.noon) == "2026-06-26T12:00:00Z")
        #expect(ISO8601Timestamp.string(from: Self.noon, includingFractionalSeconds: true) == "2026-06-26T12:00:00.000Z")
    }

    /// The parse order is only free to be one order everywhere because the forms don't overlap.
    @Test("Each formatter rejects the other's form")
    func formsDoNotOverlap() {
        let whole = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        #expect(whole.date(from: "2026-06-26T12:00:00.250Z") == nil)
        #expect(fractional.date(from: "2026-06-26T12:00:00Z") == nil)
    }

    @Test("Concurrent callers all get their own answer")
    func concurrentUse() async {
        let mismatches = await withTaskGroup(of: Int.self) { group in
            for task in 0..<16 {
                group.addTask {
                    (0..<200).count { step in
                        let date = Self.noon.addingTimeInterval(Double(task * 1_000 + step))
                        let fractional = step.isMultiple(of: 2)
                        let text = ISO8601Timestamp.string(from: date, includingFractionalSeconds: fractional)
                        return ISO8601Timestamp.date(from: text) != date
                    }
                }
            }
            return await group.reduce(0, +)
        }
        #expect(mismatches == 0)
    }
}
