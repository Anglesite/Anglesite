import Foundation
import Testing
@testable import AnglesiteCore

/// The levels of the console standard, https://console.spec.whatwg.org/#loglevel-severity.
struct ConsoleLevelTests {
    @Test("Each level is in the standard's group", arguments: [
        (ConsoleLevel.log, ConsoleLevel.Severity.log), (.debug, .log), (.trace, .log), (.group, .log), (.info, .info),
        (.timeEnd, .info),
        (.warn, .warn), (.error, .error), (.assert, .error),
    ])
    func severity(level: ConsoleLevel, severity: ConsoleLevel.Severity) {
        #expect(level.severity == severity)
    }

    @Test("The app's own lines keep their level, and use Node's pipe for it", arguments: [
        (ConsoleLevel.log, LogCenter.Stream.stdout), (.debug, .stdout), (.info, .stdout),
        (.trace, .stderr), (.warn, .stderr), (.error, .stderr), (.assert, .stderr),
    ])
    func ownLines(level: ConsoleLevel, stream: LogCenter.Stream) async {
        let center = LogCenter()
        await center.append(source: "app", level: level, text: "[ERROR] the text doesn't decide")
        let line = await center.snapshot().first
        #expect(line?.level == level)
        #expect(line?.stream == stream)
    }

    @Test("A program's line has the level that its text states", arguments: [
        ("\u{1B}[2m12:00:00\u{1B}[22m \u{1B}[33m[WARN]\u{1B}[39m [router] no such page", ConsoleLevel.warn),
        ("[astro] 12:00:00 [ERROR] [vite] Internal server error", .error),
        ("\u{1B}[31m\u{2718} \u{1B}[41;31m[\u{1B}[41;97mERROR\u{1B}[41;31m]\u{1B}[0m the upload was refused", .error),
        ("\u{25B2} [WARNING] The entry point is unused", .warn),
        ("[hydrate] npm warn deprecated glob@7.2.3", .warn),
        ("npm error code ENOENT", .error),
        ("npm ERR! code ENOENT", .error),
        ("fatal: repository '/x' does not exist", .error),
        ("error: failed to push some refs to 'origin'", .error),
        ("warning: LF will be replaced by CRLF", .warn),
        ("(node:42) ExperimentalWarning: SQLite is an experimental feature", .warn),
        ("(node:42) [DEP0040] DeprecationWarning: The punycode module is deprecated.", .warn),
        ("TypeError: Cannot read properties of undefined", .error),
        ("TypeError [ERR_INVALID_ARG_TYPE]: The argument must be a string", .error),
        ("src/a.ts(3,1): error TS2304: Cannot find name 'x'.", .error),
        ("src/pages/a.astro:3:1 - error ts(2304): Cannot find name 'x'.", .error),
        ("src/pages/a.astro:3:1 - warning ts(6133): 'x' is declared but never used.", .warn),
        (#"{"error":{"kind":"api","message":"no"}}"#, .error),
        ("remote: error: GH006: Protected branch update failed for refs/heads/main.", .error),
        ("remote: fatal: pack exceeds maximum allowed size", .error),
        ("remote: warning: File big.mov is 60.00 MB", .warn),
        ("ERROR: no space left on device", .error),
        ("WARNING: the cache is old", .warn),
        ("error during build:", .error),
        ("[astro] sh: 1: astro: not found", .error),
        ("\u{2718} the upload was refused", .error),
        ("3:04:05 PM [INFO] [build] output: static", .info),
        ("[DEBUG] resolved 3 routes", .debug),
    ])
    func stated(text: String, level: ConsoleLevel) async {
        let center = LogCenter()
        await center.append(source: "tool", stream: .stdout, text: text)
        await center.append(source: "tool", stream: .stderr, text: text)
        #expect(await center.snapshot().map(\.level) == [level, level])
    }

    @Test("A program's line that states no level is a log, on stderr too", arguments: [
        "Cloning into '/workspace/site'...",
        "  12 modules, 0 errors, 0 warnings",
        "what an Error: looks like, in the middle of a sentence",
        "src/components/ErrorPage.astro",
        #"{"jsonrpc":"2.0","result":{"text":"error: in the page"}}"#,
        #"{"jsonrpc":"2.0","result":{"text":"\u{2718} [ERROR] in the page"}}"#,
        #"{"text":"[WARN] and [INFO] and [DEBUG] in the page"}"#,
        "| Feature | \u{2718} |",
        "",
    ])
    func unstated(text: String) async {
        let center = LogCenter()
        await center.append(source: "tool", stream: .stderr, text: text)
        let line = await center.snapshot().first
        #expect(line?.level == .log)
        #expect(line?.stream == .stderr)
    }

    @Test("A mark carries a level through a pipe, and isn't in the text") func mark() async {
        let center = LogCenter()
        for level in ConsoleLevel.allCases {
            await center.append(source: "boot", stream: .stderr, text: "[boot] " + level.marking("[WARN] step 1"))
        }
        let lines = await center.snapshot()
        #expect(lines.map(\.level) == ConsoleLevel.allCases)
        #expect(lines.allSatisfy { $0.text == "[boot] [WARN] step 1" })
    }

    @Test("A mark with no known level leaves the text to decide") func unknownMark() async {
        let center = LogCenter()
        await center.append(source: "boot", stream: .stderr, text: "\u{1B}]anglesite;loud\u{07}fatal: no space")
        let line = await center.snapshot().first
        #expect(line?.level == .error)
        #expect(line?.text == "fatal: no space")
    }

    @Test("A backup that fails has an error in its log") func failedBackup() async {
        let siteID = UUID().uuidString
        let backup = BackupCommand(
            runner: { _, _ in .init(stdout: "", stderr: "", exitCode: 128) },
            streamer: { _, _, _ in (0, "") })
        let result = await backup.backup(siteID: siteID, siteDirectory: FileManager.default.temporaryDirectory)
        guard case .failed(let reason, _) = result else {
            Issue.record("expected the backup to fail: \(result)")
            return
        }
        let lines = await LogCenter.shared.snapshot().filter { $0.source == "backup:\(siteID)" }
        #expect(lines.filter { $0.level == .error }.map(\.text) == [reason])
    }
}
