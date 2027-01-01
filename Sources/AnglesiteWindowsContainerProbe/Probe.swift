#if os(Windows)
import AnglesiteCore
import AnglesiteWindowsContainer
import Foundation
import FoundationNetworking
import WinSDK

// `anglesite-windows-container-probe` opens a large site on Windows two times through
// `LocalContainerSiteRuntime`, as the app does, and checks and measures what an owner does in between.
// `swift test` can't do this: only some of GitHub's Windows machines can run a virtual machine.
//
//   anglesite-windows-container-probe make-site <template> <site> <posts> <photos> <bytes per photo>
//   anglesite-windows-container-probe open <site> <storage folder>
//
// See scripts/windows-container-probe/README.md.

struct ProbeError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

@main
enum AnglesiteWindowsContainerProbe {
    static func main() async {
        setvbuf(stdout, nil, _IONBF, 0)
        let arguments = Array(CommandLine.arguments.dropFirst())
        do {
            switch arguments.first {
            case "make-site" where arguments.count == 6:
                try await TestSite.make(
                    template: URL(filePath: arguments[1]), at: URL(filePath: arguments[2]),
                    posts: Int(arguments[3])!, photos: Int(arguments[4])!, photoBytes: Int(arguments[5])!)
            case "open" where arguments.count == 3:
                try await Probe(site: URL(filePath: arguments[1]), storage: URL(filePath: arguments[2])).run()
            case "loop" where arguments.count == 3:
                try await Probe(site: URL(filePath: arguments[1]), storage: URL(filePath: arguments[2])).loop()
            default:
                throw ProbeError("the arguments are in scripts/windows-container-probe/README.md")
            }
        } catch {
            print("FAILED: \(error)")
            exit(1)
        }
    }
}

/// The steps of an owner, and their times.
final class Probe {
    private let site: URL
    private let storage: URL
    private let siteID = "probe-site"
    private let control: WslContainerControl
    private let clock = ContinuousClock()

    init(site: URL, storage: URL) {
        (self.site, self.storage) = (site, storage)
        control = WslContainerControl(options: .init(storage: storage))
    }

    func run() async throws {
        let missing = try await WslContainerControl.missingParts()
        report("Missing parts of Windows", missing.isEmpty ? "none" : missing.map(\.rawValue).joined(separator: ", "))
        let freeBefore = freeMemoryMB()

        let log = Task { await Probe.printLog() }
        defer { log.cancel() }
        let begin = clock.now
        var (runtime, home) = try await open()
        let download = await downloadTime()
        report("Get the container image", value: download)
        report("FIRST OPEN, without the image", value: begin.duration(to: clock.now) - download, limit: 300)
        try await checkPages(home)
        try await edits(home)
        try await teammate(runtime, home)
        try await commands()
        try await safetyCheck()
        try await memory(freeBefore)
        await runtime.stop()
        report("Disk file on Windows", "\(try storageMB()) MB")
        report("Memory that Windows has back", "\(Int64(freeMemoryMB()) - Int64(freeBefore)) MB from the begin")

        // While the site is closed, a teammate changes it again.
        let mark = try await commit(post: 31)
        let second = clock.now
        (runtime, home) = try await open()
        report("SECOND OPEN", second, limit: 30)
        try await waitFor(mark, at: TestSite.postPath(31), home)
        report("A change that came while the site was closed", "on its page")
        try await checkPages(home)
        try await edits(home)
        await runtime.stop()
    }

    /// Looks for the close that never ended: an owner's work and a close, again and again.
    func loop() async throws {
        let log = Task { await Probe.printLog() }
        defer { log.cancel() }
        let end = clock.now + .seconds(50 * 60)
        var round = 0
        while clock.now < end {
            round += 1
            let begin = clock.now
            let (runtime, home) = try await open()
            let opened = clock.now
            for number in [10, 20] {
                let path = TestSite.postPath(number)
                _ = await fetch(path, home)
                try await waitFor(try change(post: number, in: site), at: path, home)
            }
            if round % 3 == 0 { try await commands() }
            try await memory(0)
            if round % 2 == 0 { _ = try change(post: 30, in: site) }
            if round % 4 == 0 { try await Task.sleep(for: .milliseconds(Int.random(in: 250...900))) }
            let stop = clock.now
            print("  stops \(round)")
            await runtime.stop()
            report("ROUND \(round)", "open \(Self.seconds(begin.duration(to: opened))), close \(Self.seconds(stop.duration(to: clock.now)))")
        }
    }

    private func open() async throws -> (LocalContainerSiteRuntime, URL) {
        let runtime = LocalContainerSiteRuntime(ref: "HEAD", control: control, mcpClient: MCPClient(supervisor: .shared))
        await runtime.start(siteID: siteID, siteDirectory: site)
        switch await runtime.state {
        case .ready(_, let url, _): return (runtime, url)
        case let state: throw ProbeError("the site did not open: \(state)")
        }
    }

    private func checkPages(_ home: URL) async throws {
        for (name, path) in [
            ("The list of posts", "/blog/"), ("A post", TestSite.postPath(7)), ("The same post again", TestSite.postPath(7)),
            ("A photo", "/images/photos/photo-7.jpg"),
        ] {
            let begin = clock.now
            guard let page = await fetch(path, home), page.status == 200 else { throw ProbeError("\(path) did not open") }
            report("\(name) (\(page.bytes.count / 1024) KB)", begin)
        }
    }

    /// Changes posts on Windows, and waits for the new text on the page. The app's file watcher sees the
    /// change, and the app copies the file into the container.
    private func edits(_ home: URL) async throws {
        var times: [Duration] = []
        for number in stride(from: 100, to: 1900, by: 200) {
            let path = TestSite.postPath(number)
            guard await fetch(path, home)?.status == 200 else { throw ProbeError("\(path) did not open") }
            let begin = clock.now
            try await waitFor(try change(post: number, in: site), at: path, home)
            times.append(begin.duration(to: clock.now))
            print("  edit of post \(number): on the page after \(Self.seconds(times.last!))")
        }
        times.sort()
        report("AN EDIT ON THE PAGE, middle of \(times.count)", value: times[times.count / 2], limit: 2)
        report("AN EDIT ON THE PAGE, slowest of \(times.count)", value: times.last!)
    }

    /// Gets a teammate's commit on the PC, as a git pull does, while the site is open.
    private func teammate(_ runtime: LocalContainerSiteRuntime, _ home: URL) async throws {
        guard await fetch(TestSite.postPath(30), home)?.status == 200 else { throw ProbeError("post 30 did not open") }
        let mark = try await commit(post: 30)
        let begin = clock.now
        try await runtime.syncFromHost()
        try await waitFor(mark, at: TestSite.postPath(30), home)
        report("A teammate's change on the page", begin)
    }

    /// Makes a commit in a second repository, and pulls it into the site.
    private func commit(post number: Int) async throws -> String {
        let other = site.deletingLastPathComponent().appending(path: "teammate-\(number)", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: other)
        try await TestSite.git(["clone", "-q", "--shared", "--no-checkout", site.path, other.path], in: site)
        try await TestSite.git(["reset", "-q"], in: other)
        try await TestSite.git(["checkout", "-q", "--", TestSite.postFile(number)], in: other)
        let mark = try change(post: number, in: other)
        try await TestSite.git(["commit", "-q", "-m", "A teammate's change", "--", TestSite.postFile(number)], in: other)
        try await TestSite.git(["pull", "-q", "--ff-only", other.path, "main"], in: site)
        return mark
    }

    private func change(post number: Int, in folder: URL) throws -> String {
        // Letters only: the safety check takes ten digits for a phone number.
        let mark = "edit" + String((0..<12).map { _ in "abcdefghijklmnopqrstuvwxyz".randomElement()! })
        let file = folder.appending(path: TestSite.postFile(number))
        try Data((String(contentsOf: file, encoding: .utf8) + "\n\(mark)\n").utf8).write(to: file)
        return mark
    }

    /// The other commands that the app runs in the container.
    private func commands() async throws {
        let environment = try await control.exec(
            siteID: siteID, argv: ["sh", "-c", "echo \"$PROBE $HOME $PWD\"; command -v node; echo bad >&2; exit 3"],
            environment: ["PROBE": "a b"], workingDirectory: "/workspace/site", onOutput: { _, _ in })
        print("  \(environment)")
        guard environment.exitCode == 3, environment.stdout.hasPrefix("a b /root /workspace/site\n/"), environment.stderr == "bad\n" else {
            throw ProbeError("a command got the wrong environment: \(environment)")
        }

        let begin = clock.now
        let control = control, siteID = siteID
        let long = Task {
            try await control.exec(
                siteID: siteID, argv: ["sleep", "100"], environment: [:], workingDirectory: "/", onOutput: { _, _ in })
        }
        try await Task.sleep(for: .seconds(1))
        long.cancel()
        let code = try await long.value.exitCode
        guard code != 0, begin.duration(to: clock.now) < .seconds(10) else { throw ProbeError("a cancelled command went on") }

        let (lines, continuation) = AsyncStream<String>.makeStream()
        let handle = try await control.execInteractive(
            siteID: siteID, argv: ["sh", "-c", "while read line; do echo \"got $line\"; done"], environment: [:],
            workingDirectory: "/", onOutput: { line, _ in continuation.yield(line) })
        var iterator = lines.makeAsyncIterator()
        for word in ["one", "two"] {
            try await handle.write(Data("\(word)\n".utf8))
            guard await iterator.next() == "got \(word)" else { throw ProbeError("no answer to \(word)") }
        }
        await handle.terminate()
        report("Commands in the container", "environment, cancel and input work")
    }

    /// What the app does before each publish: it builds the site, and looks for what must not be public.
    private func safetyCheck() async throws {
        let publish = ContainerDeployExecutor(control: control, siteID: siteID, configDirectory: storage)
        func step(_ step: DeployStep) async -> DeployStepResult {
            await publish.run(step: step, siteDirectory: site, environment: [:], source: "probe:publish")
        }
        let build = clock.now
        let result = await step(.build)
        guard result.exitCode == 0 else { throw ProbeError("the build failed: \(result)") }
        report("Build the site", build)
        let check = clock.now
        let scan = await step(.preflight)
        switch PreDeployCheck.parse(output: scan.output, exitCode: scan.exitCode) {
        case .passed: report("The safety check lets it pass", check)
        case .blocked(let failures, _): throw ProbeError("the safety check stopped a good site: \(failures)")
        case .error(let reason): throw ProbeError("the safety check did not run: \(reason)")
        }

        // A secret in a page must stop it.
        let secret = "AKIA" + "QYLPMN5HHHFPZAM2"
        _ = try await control.exec(
            siteID: siteID, argv: ["sh", "-c", "echo \"<p>\(secret)</p>\" >> dist/index.html"], environment: [:],
            workingDirectory: "/workspace/site", onOutput: { _, _ in })
        let bad = await step(.preflight)
        guard case .blocked(let failures, _) = PreDeployCheck.parse(output: bad.output, exitCode: bad.exitCode) else {
            throw ProbeError("the safety check let a secret pass: \(bad)")
        }
        report("The safety check stops a secret", "\(failures.map(\.category.rawValue).joined(separator: ", "))")
    }

    private func memory(_ freeBefore: UInt64) async throws {
        let used = try await control.exec(
            siteID: siteID,
            argv: ["awk", "/^MemTotal/{t=$2} /^MemAvailable/{a=$2} END{print int((t-a)/1024)}", "/proc/meminfo"],
            environment: [:], workingDirectory: "/", onOutput: { _, _ in }
        ).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        report("Memory in use in Linux", "\(used) MB")
        report("Memory that Windows gave away", "\(Int64(freeBefore) - Int64(freeMemoryMB())) MB")
    }

    private func storageMB() throws -> Int {
        var total = 0
        for case let file as URL in FileManager.default.enumerator(at: storage, includingPropertiesForKeys: nil)! {
            // The size in the folder's list can be an old one while a disk file grows, so open the file.
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else { continue }
            let size = (attributes[.size] as? Int ?? 0) >> 20
            print("  \(file.lastPathComponent): \(size) MB")
            total += size
        }
        return total
    }

    private func freeMemoryMB() -> UInt64 {
        var status = MEMORYSTATUSEX()
        status.dwLength = DWORD(MemoryLayout<MEMORYSTATUSEX>.size)
        return GlobalMemoryStatusEx(&status) ? status.ullAvailPhys >> 20 : 0
    }

    // MARK: Pages

    private func waitFor(_ mark: String, at path: String, _ home: URL) async throws {
        let begin = clock.now
        while await fetch(path, home).map({ !String(decoding: $0.bytes, as: UTF8.self).contains(mark) }) ?? true {
            guard begin.duration(to: clock.now) < .seconds(60) else { throw ProbeError("\(path) did not change in 60 s") }
            // Not more often: each request is work for Astro, and slows the change itself.
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    private func fetch(_ path: String, _ home: URL) async -> (status: Int, bytes: Data)? {
        var request = URLRequest(url: URL(string: path, relativeTo: home)!)
        request.timeoutInterval = 120
        request.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, response) = try? await URLSession.shared.data(for: request) else { return nil }
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }

    // MARK: Log and results

    /// Shows what the app's log gets, with the time.
    private static func printLog() async {
        let clock = ContinuousClock(), begin = clock.now
        for await line in await LogCenter.shared.subscribe().stream {
            print("  \(seconds(begin.duration(to: clock.now))) \(line.source): \(line.text.prefix(300))")
        }
    }

    private func downloadTime() async -> Duration {
        let lines = await LogCenter.shared.snapshot()
        guard let start = lines.first(where: { $0.text == ImagePreparationLog.started }),
              let end = lines.first(where: { $0.text == ImagePreparationLog.finished }) else { return .zero }
        return .seconds(end.timestamp.timeIntervalSince(start.timestamp))
    }

    private static func seconds(_ duration: Duration) -> String {
        duration.formatted(.units(allowed: [.seconds], width: .narrow, fractionalPart: .show(length: 2)))
    }

    private func report(_ name: String, _ begin: ContinuousClock.Instant, limit: Int? = nil) {
        report(name, value: begin.duration(to: clock.now), limit: limit)
    }

    private func report(_ name: String, value: Duration, limit: Int? = nil) {
        let verdict = limit.map { value < .seconds($0) ? ", less than \($0) s: GOOD" : ", NOT less than \($0) s: BAD" } ?? ""
        report(name, Self.seconds(value) + verdict)
    }

    private func report(_ name: String, _ value: String) { print("RESULT | \(name) | \(value) |") }
}
#endif
