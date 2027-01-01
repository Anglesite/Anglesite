import AnglesiteTestSupport
import Foundation
import Synchronization
import Testing
@testable import AnglesiteCore

/// When an open site asks for a teammate's changes, and what the person then sees.
@Suite("SharedSiteSchedule")
struct SharedSiteScheduleTests {
    private typealias Update = SharedSiteUpdater.Update

    /// Gives one answer for each check, and records the pauses between them.
    private final class Steps: Sendable {
        struct State {
            var answers: [Result<Update?, SharedCopyFailure>]
            var checks = 0
            var pauses: [Duration] = []
            var changes: [(status: SharedSiteSchedule.Status, update: Update?)] = []
        }
        let state: Mutex<State>

        init(_ answers: [Result<Update?, SharedCopyFailure>]) { state = Mutex(State(answers: answers)) }

        var schedule: SharedSiteSchedule {
            SharedSiteSchedule(
                check: {
                    try self.state.withLock { state in
                        state.checks += 1
                        return state.answers.isEmpty ? .success(Update()) : state.answers.removeFirst()
                    }.get()
                },
                now: { Date(timeIntervalSince1970: 100) },
                sleep: { pause in
                    let isLast = self.state.withLock { state in
                        state.pauses.append(pause)
                        return state.answers.isEmpty
                    }
                    if isLast { throw CancellationError() }
                },
                onChange: { status, update in self.state.withLock { $0.changes.append((status, update)) } })
        }
    }

    @Test("it checks at once and each minute, and sooner while the person types")
    func pauses() async throws {
        let steps = Steps([.success(Update()), .success(nil), .success(Update(paths: ["a.md"])), .failure(SharedCopyFailure(reason: "offline"))])
        let schedule = steps.schedule
        await schedule.start()
        // The last pause ends the checks, so no time limit is needed on a busy machine.
        await schedule.loop?.value
        await schedule.stop()
        let state = steps.state.withLock { $0 }
        #expect(state.pauses == [.seconds(60), .seconds(5), .seconds(60), .seconds(60)])
        #expect(state.changes.map(\.status.isWaiting) == [false, true, false, false])
        // Only real changes of files make the preview load again.
        #expect(state.changes.map { $0.update?.paths } == [nil, nil, ["a.md"], nil])
        #expect(state.changes.map(\.status.problem) == [nil, nil, nil, "offline"])
        #expect(state.changes[3].status.checkedAt == Date(timeIntervalSince1970: 100), "the last good check stays")
    }

    @Test("the newest publish stays in the status until the next one, and a problem ends with the next good check")
    func status() async throws {
        let version = try #require(SharedCopyVersion(String(repeating: "a", count: 40)))
        let publish = SharedCopyPublish(version: version, author: "Maya", date: Date(timeIntervalSince1970: 50), message: "Change the events")
        let steps = Steps([
            .success(Update(paths: ["src/pages/events.astro"], openPaths: ["b.md"], publishes: [publish], newestPaths: ["src/pages/events.astro"], needsNewerApp: true)),
            .failure(SharedCopyFailure(reason: "offline")), .success(Update()),
        ])
        let schedule = steps.schedule
        for _ in 0..<3 { await schedule.checkNow() }
        let statuses = steps.state.withLock { $0.changes.map(\.status) }
        #expect(statuses.allSatisfy { $0.newest == publish && $0.subject == .page("Events") })
        #expect(statuses[0].openPaths == ["b.md"] && statuses[0].needsNewerApp)
        #expect(statuses[1].openPaths == ["b.md"] && statuses[1].problem == "offline")
        #expect(statuses[2].openPaths.isEmpty && !statuses[2].needsNewerApp && statuses[2].problem == nil)
    }

    @Test("what changed has a short name", arguments: [
        (["src/pages/events.astro", "public/images/a.jpg"], SharedSiteSchedule.Subject.page("Events")),
        (["src/pages/our-rides/index.astro"], .page("Our rides")), (["src/pages/index.astro"], .page("Home")),
        (["src/content/blog/2026/ride-day.md"], .page("Ride day")), (["src/content/a.md", "src/pages/b.md"], .pages(2)),
        (["src/styles/theme.css"], .site), (["src/pages/[...slug].astro"], .site), ([], .site),
    ])
    func subject(paths: [String], expected: SharedSiteSchedule.Subject) {
        #expect(SharedSiteSchedule.Subject(paths: paths) == expected)
    }
}
