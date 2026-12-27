import Foundation
import Testing
import AnglesiteTestSupport
@testable import AnglesiteIntents

/// Siri and Shortcuts choose an action by its words, and the owner reads the same words, so this
/// suite reads them from the source (#2756). The runtime has no way to list an intent's parameters.
extension AppIntentsTests {
    @Suite("OwnerWords")
    struct OwnerWordsTests {
        /// Each source file with its comment lines removed.
        private static func sources() throws -> [(name: String, text: String)] {
            let folder = try packageRepoRoot().appendingPathComponent("Sources/AnglesiteIntents")
            return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "swift" }
                .map { file in
                    let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
                    let code = lines.filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                    return (file.lastPathComponent, code.joined(separator: "\n"))
                }
        }

        /// The text between the parentheses of each `call(…)` in `source`.
        private static func arguments(of call: String, in source: String) -> [String] {
            source.components(separatedBy: "\(call)(").dropFirst().map { rest in
                var text = ""
                var depth = 1
                var quoted = false
                var escaped = false
                for character in rest {
                    if escaped {
                        escaped = false
                    } else if character == "\\" {
                        escaped = true
                    } else if character == "\"" {
                        quoted.toggle()
                    } else if !quoted, character == "(" {
                        depth += 1
                    } else if !quoted, character == ")" {
                        depth -= 1
                    }
                    if depth == 0 { break }
                    text.append(character)
                }
                return text
            }
        }

        @Test("every parameter has a description")
        func parametersHaveDescriptions() throws {
            var found = 0
            for source in try Self.sources() {
                for parameter in Self.arguments(of: "@Parameter", in: source.text) {
                    found += 1
                    #expect(parameter.contains("description:"), "\(source.name): @Parameter(\(parameter))")
                }
            }
            #expect(found > 50, "the scan must find the parameters")
        }

        @Test("titles, descriptions and parameters use no developer words")
        func noDeveloperWords() throws {
            let developerWords = #/\b(?:deploy\w*|production|scaffold\w*|commit|push|routes?|slugs?|audits?|collections?|repo|natural-language)\b/#
                .ignoresCase()
            for source in try Self.sources() {
                var words = ["@Parameter", "@Property", "IntentDescription", "Summary"]
                    .flatMap { Self.arguments(of: $0, in: source.text) }
                    .flatMap { $0.matches(of: #/"((?:[^"\\]|\\.)*)"/#).map { String($0.1) } }
                words += source.text
                    .matches(of: #/static let title: LocalizedStringResource = "([^"]*)"/#).map { String($0.1) }
                for text in words {
                    // `\(\.$slug)` is the name of a property, which the owner never sees.
                    let shown = text.replacing(#/\\\(\\\.\$\w+\)/#, with: "")
                    #expect(!shown.contains(developerWords), "\(source.name): \(text)")
                }
            }
        }
    }
}
