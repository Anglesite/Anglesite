import Foundation
import Testing
@testable import AnglesiteCore

/// Groups and timers, https://console.spec.whatwg.org/#grouping and #timing.
struct LogStepTests {
    private struct Stop: Error {}

    @Test("A step is a group with a timer after it") func step() async throws {
        let center = LogCenter()
        let answer = await center.step("publish", source: "deploy:a") {
            await center.append(source: "deploy:a", level: .info, text: "one")
            await center.step("build", source: "deploy:a:build") {
                await center.append(source: "deploy:a:build", stream: .stdout, text: "two")
            }
            return 42
        }
        await center.append(source: "deploy:a", level: .info, text: "after")
        #expect(answer == 42)

        let lines = await center.snapshot()
        #expect(lines.map(\.level) == [.group, .info, .group, .log, .timeEnd, .timeEnd, .info])
        #expect(lines.map(\.groups) == [[], [0], [0], [0, 2], [0], [], []])
        #expect(lines[4].text.wholeMatch(of: /build: \d+ ms/) != nil)
        #expect(lines[5].text.hasPrefix("publish: "))
    }

    @Test("Another source's lines aren't in the group, also when its name starts the same") func otherSources() async {
        let center = LogCenter()
        await center.step("publish", source: "deploy:a") {
            await center.append(source: "deploy:ab", level: .info, text: "another site")
            await center.append(source: "mcp", level: .info, text: "another program")
        }
        #expect(await center.snapshot().filter { $0.source != "deploy:a" }.allSatisfy { $0.groups.isEmpty })
    }

    @Test("A step can have sources with other names") func includedSources() async {
        let center = LogCenter()
        await center.step("publish", source: "deploy:a", including: ["worker-provision:a"]) {
            await center.append(source: "worker-provision:a", level: .info, text: "database")
        }
        await center.append(source: "worker-provision:a", level: .info, text: "after")
        #expect(await center.snapshot().map(\.groups) == [[], [0], [], []])
    }

    @Test("A step that throws ends its group") func throwing() async {
        let center = LogCenter()
        await #expect(throws: Stop.self) {
            try await center.step("backup", source: "backup:a") { throw Stop() }
        }
        await center.append(source: "backup:a", level: .info, text: "after")
        let lines = await center.snapshot()
        #expect(lines.map(\.level) == [.group, .timeEnd, .info])
        #expect(lines.last?.groups == [])
    }

    @Test("A duration is short to read", arguments: [
        (Duration.milliseconds(4), "4 ms"), (.milliseconds(999), "999 ms"), (.milliseconds(12_440), "12.4 s"),
    ])
    func duration(duration: Duration, text: String) {
        #expect(LogCenter.text(for: duration) == text)
    }

    // MARK: Rows

    private static func line(
        _ id: UInt64, _ level: ConsoleLevel, _ text: String, in groups: [UInt64] = [], source: String = "s"
    ) -> LogCenter.LogLine {
        .init(
            id: id, timestamp: Date(timeIntervalSince1970: 0), source: source, stream: .stdout, level: level,
            groups: groups, text: text)
    }

    private static let log = [
        line(0, .group, "publish"),
        line(1, .info, "start", in: [0]),
        line(2, .group, "build", in: [0]),
        line(3, .error, "no page", in: [0, 2]),
        line(4, .timeEnd, "build: 1 ms", in: [0]),
        line(5, .timeEnd, "publish: 2 ms"),
    ]

    @Test("Each group is one level further in") func depth() {
        let rows = Self.log.rows()
        #expect(rows.map(\.id) == [0, 1, 2, 3, 4, 5])
        #expect(rows.map(\.depth) == [0, 1, 1, 2, 1, 0])
        #expect(rows.filter(\.isGroup).map(\.id) == [0, 2])
    }

    @Test("A closed group hides its lines and the groups in it") func closed() {
        #expect(Self.log.rows(closed: [2]).map(\.id) == [0, 1, 2, 4, 5])
        #expect(Self.log.rows(closed: [0]).map(\.id) == [0, 5])
    }

    @Test("A closed group whose name isn't in the log any more shows its lines") func closedWithoutName() {
        #expect(Self.log.dropFirst().rows(closed: [0]).map(\.id) == [1, 2, 3, 4, 5])
    }

    @Test("A filter keeps the names of the groups around a line that it keeps") func filter() {
        #expect(Self.log.rows { $0.level.severity == .error }.map(\.id) == [0, 2, 3])
        #expect(Self.log.rows { $0.text == "start" }.map(\.id) == [0, 1])
    }

    @Test("Lines without the name of their group aren't further in") func cleared() {
        #expect(Self.log.dropFirst().rows().map(\.depth) == [0, 0, 1, 0, 0])
        #expect(Self.log.suffix(3).rows().map(\.depth) == [0, 0, 0])
    }

    @Test("Lines that say the same one after the other are one row with a count") func repeats() {
        let rows = [
            Self.line(0, .warn, "slow"), Self.line(1, .warn, "slow"), Self.line(2, .warn, "slow"),
            Self.line(3, .error, "slow"), Self.line(4, .warn, "slow", source: "t"),
            Self.line(5, .warn, "slow"),
            Self.line(6, .group, "build"), Self.line(7, .group, "build"),
        ].rows()
        #expect(rows.map(\.id) == [0, 3, 4, 5, 6, 7])
        #expect(rows.map(\.count) == [3, 1, 1, 1, 1, 1])
    }

    @Test("The exported text has each group two spaces further in") func export() {
        let text = Self.log.exportText(timestampFormat: "ss")
        #expect(text.split(separator: "\n").map { $0.dropFirst(4) } == [
            "[s/group]  publish", "[s/info]    start", "[s/group]    build", "[s/error]      no page",
            "[s/timeEnd]    build: 1 ms", "[s/timeEnd]  publish: 2 ms",
        ])
    }
}
