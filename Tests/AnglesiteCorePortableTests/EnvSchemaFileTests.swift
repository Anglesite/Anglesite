// Portable target: Foundation only, over text and committed template files; the Linux CI leg runs it.
import Foundation
import Testing
@testable import AnglesiteCore

@Suite("EnvSchemaFile (#2374)")
struct EnvSchemaFileTests {
    /// The same table as `ENV_SCHEMA_CASES` in `pre-deploy-check.test.ts`: the app and the scan
    /// must agree.
    private static let cases: [(content: String, line: Int?)] = [
        ("", nil),
        ("# Names only.\n# @defaultRequired=false @defaultSensitive=true\n# ---\n\nAPI_KEY=\nexport THIRD =\n", nil),
        ("# @required @type=enum(a, b)\r\nMODE=\r\n", nil),
        ("API_KEY=abc", 1),
        ("A=\nAPI_KEY= abc\n", 2),
        ("API_KEY=\"\"", 1),
        ("API_KEY= # abc", 1),
        ("API_KEY=op(op://vault/item)", 1),
        ("API_KEY: abc", 1),
        ("A=\nabc123", 2),
        ("A=\nabc+123/xyz", 2),
        ("# API_KEY=abc", 1),
        ("## export API_KEY = abc", 1),
        ("# API_KEY=", nil),
        ("# was API_KEY=abc", 1),
        ("# API_KEY: abc", 1),
        ("# the old one (API_KEY : abc)", 1),
        ("# NOTE: names only. See https://example.com/a?b=c", nil),
        ("# @example=abc\nAPI_KEY=", 1),
        ("# @sensitive @placeholder=abc\nAPI_KEY=", 1),
        ("# note\rAPI_KEY=abc", 2),
        ("# note\u{2028}API_KEY=abc", 2),
    ]

    @Test("the first line that holds a value is found; names and comments pass")
    func firstValueLine() {
        for (content, line) in Self.cases {
            #expect(EnvSchemaFile.firstValueLine(in: content) == line, "\(content.debugDescription)")
        }
    }

    @Test("the template's schema holds no values and names EmDash's key")
    func templateSchema() throws {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/Template/.env.schema")
        let schema = try String(contentsOf: file, encoding: .utf8)
        #expect(EnvSchemaFile.firstValueLine(in: schema) == nil)
        #expect(schema.contains("\n\(EmDashWorkerConfig.encryptionKeySecretName)=\n"))
    }

    @Test("only a names-only schema at the site's root may be committed")
    func committable() throws {
        let site = FileManager.default.temporaryDirectory.appendingPathComponent("env-schema-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: site.appendingPathComponent("config"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: site) }
        func write(_ text: String, to path: String) throws {
            try text.write(to: site.appendingPathComponent(path), atomically: true, encoding: .utf8)
        }
        try write("API_KEY=\n", to: ".env.schema")
        try write("API_KEY=\n", to: "config/.env.schema")
        try write("API_KEY=\n", to: ".env")
        #expect(EnvSchemaFile.isCommittable(".env.schema", sourceDirectory: site))
        #expect(!EnvSchemaFile.isCommittable("config/.env.schema", sourceDirectory: site))
        #expect(!EnvSchemaFile.isCommittable(".env", sourceDirectory: site))
        #if !canImport(Darwin)
        let status = "?? .env\n?? .env.schema\n?? config/.env.schema\n?? index.md\n"
        #expect(RepoBootstrap.dotenvFiles(inPorcelain: status, sourceDirectory: site) == [".env", "config/.env.schema"])
        #endif

        try write("API_KEY=abc\n", to: ".env.schema")
        #expect(!EnvSchemaFile.isCommittable(".env.schema", sourceDirectory: site))
        try FileManager.default.removeItem(at: site.appendingPathComponent(".env.schema"))
        #expect(EnvSchemaFile.isCommittable(".env.schema", sourceDirectory: site), "deleting it commits nothing")
    }

    @Test("a .gitignore that names the schema keeps it out; a wider rule isn't the owner's choice about it")
    func ignoredByName() {
        for rule in [".env.schema", "/.env.schema", "**/.env.schema", "  .env.schema  "] {
            #expect(EnvSchemaFile.isIgnoredByName(in: "node_modules/\n\(rule)\n"), "\(rule)")
        }
        for rule in ["", ".env*", "!/.env.schema", "# .env.schema", "config/.env.schema"] {
            #expect(!EnvSchemaFile.isIgnoredByName(in: rule), "\(rule)")
        }
    }
}
