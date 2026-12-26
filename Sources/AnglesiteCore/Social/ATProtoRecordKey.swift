import Foundation

/// Makes the keys of the records that Anglesite writes into the owner's Bluesky account (#2819).
///
/// Each key is a [TID](https://atproto.com/specs/tid): a time and a clock number in 13 characters.
/// The lexicons of all these records ask for one, and a server that knows the lexicon refuses any
/// other key. Other tools take the clock and a random number. These keys are always the same for the
/// same record, so a second publish replaces the record and doesn't add one.
///
/// `Resources/Template/scripts/standard-site.ts` makes the same keys, for the links in the site's
/// pages. The two must change together: they share the values in `ATProtoRecordKeyTests`.
enum ATProtoRecordKey {
    /// The key of a record that has a date. This is `stableRkey` of
    /// [`@dwk/standard-site`](https://github.com/davidwkeith/workers/pull/766), so an article keeps
    /// its record when its site changes between that package and Anglesite. It must never change.
    ///
    /// - Parameters:
    ///   - date: The record's own date. A new date gives a new key.
    ///   - seed: Tells records of the same moment apart.
    static func make(date: Date, seed: String) -> String {
        var hash: UInt32 = 0x811c_9dc5 // 32-bit FNV-1a
        for byte in seed.utf8 {
            hash ^= UInt32(byte)
            hash &*= 0x0100_0193
        }
        let milliseconds = min(max(0, (date.timeIntervalSince1970 * 1000).rounded()), latestMilliseconds)
        let microseconds = UInt64(milliseconds) * 1000 + UInt64((hash >> 10) % 1000)
        var value = microseconds << 10 | UInt64(hash & 0x3ff)
        var key: [UInt8] = []
        for _ in 0..<13 {
            key.append(characters[Int(value & 31)])
            value >>= 5
        }
        return String(decoding: key.reversed(), as: UTF8.self)
    }

    /// The key of a record that has no date of its own: always the same for the same `seed`.
    ///
    /// Its date comes from the seed too, between 1970 and 2004. With one fixed date, 1,000 records
    /// would have a 40% chance of two equal keys, and one record would replace the other.
    static func make(seed: String) -> String {
        let milliseconds = POSSEStableKey.hash(seed) & 0xff_ffff_ffff
        return make(date: Date(timeIntervalSince1970: TimeInterval(milliseconds) / 1000), seed: seed)
    }

    /// Whether `key` has the format of these keys.
    static func isValid(_ key: String) -> Bool {
        key.wholeMatch(of: #/[234567a-j][234567a-z]{12}/#) != nil
    }

    private static let characters = Array("234567abcdefghijklmnopqrstuvwxyz".utf8)
    /// A TID has 53 bits for the microseconds, which end in the year 2255.
    private static let latestMilliseconds: Double = 9_007_199_254_739
}

/// The parts of a record's address, `at://<account>/<collection>/<key>`.
struct ATProtoRecordAddress: Equatable, Sendable {
    /// The account's DID.
    let account: String
    let collection: String
    let key: String

    /// - Returns: `nil` when `uri` isn't the address of a record.
    init?(_ uri: String) {
        let parts = uri.split(separator: "/")
        guard parts.count == 4, parts[0] == "at:" else { return nil }
        account = String(parts[1])
        collection = String(parts[2])
        key = String(parts[3])
    }
}
