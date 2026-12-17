import Testing
import Foundation
@testable import AnglesiteCore

/// The preview's dev-server command (#2081 slice 5): its shape, and its two shell steps run for
/// real against a guest-like clone with fake installed packages.
@Suite("Preview dev server")
struct PreviewDevServerTests {
    private static let config = "import { defineConfig } from \"cf/config\";\nexport default defineConfig({ name: \"it's-a-site\" });\n"

    /// Whether `node` is on PATH; the toolchain test reads the adapter version with it.
    private static let hasNode: Bool = {
        (try? run(["sh", "-c", "command -v node"], in: FileManager.default.temporaryDirectory))?.exitCode == 0
    }()

    private static func write(_ text: String, _ root: URL, _ path: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private static func run(_ argv: [String], in dir: URL) throws -> ContainerExecResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = argv
        process.currentDirectoryURL = dir
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        try process.run()
        let stdout = out.fileHandleForReading.readDataToEndOfFile()
        let stderr = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return ContainerExecResult(exitCode: process.terminationStatus,
                                   stdout: String(decoding: stdout, as: UTF8.self),
                                   stderr: String(decoding: stderr, as: UTF8.self))
    }

    /// A clone with `cf` installed when `cf` is true, and `@astrojs/cloudflare` at `adapter`.
    private static func clone(adapter: String, cf: Bool) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("preview-dev-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try write("{\"version\":\"\(adapter)\"}", dir, "node_modules/@astrojs/cloudflare/package.json")
        if cf { try write("{\"version\":\"1.1.0\"}", dir, "node_modules/cf/package.json") }
        return dir
    }

    private static func stage(_ config: String?, in dir: URL) throws -> ContainerExecResult {
        try run(["sh", "-c", PreviewDevServer.configStagingScript, "sh",
                 PreviewDevServer.configArgument(config)], in: dir)
    }

    @Test("the command hydrates, stages, then serves, with the config as an argument")
    func argvShape() {
        let argv = PreviewDevServer.launchArgv(
            siteDirectory: "/workspace/site", port: 4321, host: "127.0.0.1", cloudflareConfig: Self.config)
        #expect(argv.count == 5)
        #expect(Array(argv.prefix(2)) == ["sh", "-lc"])
        #expect(argv[3] == "sh")
        #expect(argv[4] == Data(Self.config.utf8).base64EncodedString())
        let script = argv[2]
        #expect(script.hasPrefix("/usr/local/bin/anglesite-hydrate /workspace/site && cd /workspace/site && "))
        #expect(script.hasSuffix("npx astro dev --port 4321 --host 127.0.0.1"))
        #expect(script.contains(PreviewDevServer.configStagingScript))
        #expect(!script.contains("cf/config"))
    }

    @Test("a site with no config passes an empty argument")
    func noConfigArgument() {
        let argv = PreviewDevServer.launchArgv(
            siteDirectory: "/workspace/site", port: 4321, host: "127.0.0.1", cloudflareConfig: nil)
        #expect(argv.last == "")
    }

    @Test("adapter 15 with cf: the file is written byte for byte, and the preview serves the Worker",
          .enabled(if: PreviewDevServerTests.hasNode))
    func stagesOnCfSite() throws {
        let dir = try Self.clone(adapter: "15.0.2", cf: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(try Self.stage(Self.config, in: dir).exitCode == 0)

        let staged = try String(contentsOf: dir.appendingPathComponent(CloudflareConfigFile.filename), encoding: .utf8)
        #expect(staged == Self.config)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(PreviewDevServer.partialFilename).path))
        #expect(try Self.run(["sh", "-c", PreviewDevServer.servesWorkerTest], in: dir).exitCode == 0)
    }

    /// Whether these tests run on Linux, where `base64` is GNU's, as in the guest. Other decoders
    /// may accept a cut-off group instead of failing.
    private static let isLinux: Bool = {
        #if os(Linux)
        true
        #else
        false
        #endif
    }()

    @Test("an argument that doesn't decode fails and leaves no file behind",
          .enabled(if: PreviewDevServerTests.hasNode && PreviewDevServerTests.isLinux))
    func failedDecodeLeavesNoFile() throws {
        let dir = try Self.clone(adapter: "15.0.2", cf: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        // Valid base64 cut off in the middle of a group: the decoder writes part of it, then fails.
        let cut = String(PreviewDevServer.configArgument(Self.config).dropLast(3))

        let result = try Self.run(["sh", "-c", PreviewDevServer.configStagingScript, "sh", cut], in: dir)

        #expect(result.exitCode != 0)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(CloudflareConfigFile.filename).path))
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(PreviewDevServer.partialFilename).path))
        #expect(try Self.run(["sh", "-c", PreviewDevServer.servesWorkerTest], in: dir).exitCode != 0)
    }

    @Test("adapter 14: nothing is written, and the separate session stays", .enabled(if: PreviewDevServerTests.hasNode))
    func skipsOnOlderAdapter() throws {
        let dir = try Self.clone(adapter: "14.3.1", cf: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(try Self.stage(Self.config, in: dir).exitCode == 0)

        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(CloudflareConfigFile.filename).path))
        #expect(try Self.run(["sh", "-c", PreviewDevServer.servesWorkerTest], in: dir).exitCode != 0)
    }

    @Test("no cf installed: nothing is written", .enabled(if: PreviewDevServerTests.hasNode))
    func skipsWithoutCf() throws {
        let dir = try Self.clone(adapter: "15.0.2", cf: false)
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(try Self.stage(Self.config, in: dir).exitCode == 0)

        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(CloudflareConfigFile.filename).path))
    }

    @Test("an empty argument writes nothing, and the preview doesn't serve the Worker", .enabled(if: PreviewDevServerTests.hasNode))
    func skipsWithoutConfig() throws {
        let dir = try Self.clone(adapter: "15.0.2", cf: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(try Self.stage(nil, in: dir).exitCode == 0)

        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(CloudflareConfigFile.filename).path))
        #expect(try Self.run(["sh", "-c", PreviewDevServer.servesWorkerTest], in: dir).exitCode != 0)
    }
}
