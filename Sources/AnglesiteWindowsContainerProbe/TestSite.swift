#if os(Windows)
import AnglesiteCore
import Foundation

/// Makes a made-up site with the size of a large real one: the app's template, with many posts and
/// photos, all in git.
enum TestSite {
    /// A photo of 8 by 6 pixels. Random bytes after its end give it the size of a real one: image
    /// readers ignore them, and git cannot make them smaller.
    private static let photo = Data(base64Encoded: """
        /9j/4AAQSkZJRgABAQAAAQABAAD/2wBDABsSFBcUERsXFhceHBsgKEIrKCUlKFE6PTBCYFVlZF9VXVtqeJmBanGQc1td\
        hbWGkJ6jq62rZ4C8ybqmx5moq6T/wAALCAAGAAgBAREA/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QA\
        tRAAAgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0\
        NTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2\
        t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/9oACAEBAAA/AJ6//9k=
        """)!

    private static let words = """
        the street library opens early and people bring books bread coffee maps seeds tools music \
        stories photos letters plans ideas work together city river garden market bridge school \
        winter spring summer autumn morning evening weekend
        """.split(separator: " ")

    static func postFile(_ number: Int) -> String { "src/content/blog/post-\(String(format: "%04d", number)).md" }
    static func postPath(_ number: Int) -> String { "/blog/post-\(String(format: "%04d", number))/" }

    static func make(template: URL, at site: URL, posts: Int, photos: Int, photoBytes: Int) async throws {
        try FileManager.default.copyItem(at: template, to: site)
        let images = site.appending(path: "public/images/photos", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)

        var random = SplitMix64(state: 569)
        for number in 1...photos {
            var data = photo
            data.append(contentsOf: (0..<photoBytes / 8).flatMap { _ in withUnsafeBytes(of: random.next()) { Array($0) } })
            try data.write(to: images.appending(path: "photo-\(number).jpg"))
        }
        for number in 1...posts {
            let day = Date(timeIntervalSince1970: 1_200_000_000 + Double(number) * 259_200)
            let paragraphs = (0..<6).map { _ in
                (0..<70).map { _ in String(words.randomElement(using: &random)!) }.joined(separator: " ") + "."
            }
            let image = "![A street](/images/photos/photo-\((number - 1) % photos + 1).jpg)"
            let post = """
                ---
                title: "Post \(number): \(words.randomElement(using: &random)!) and \(words.randomElement(using: &random)!)"
                pubDate: \(day.formatted(.iso8601.year().month().day()))
                description: "Made-up post number \(number)."
                tags: ["\(words[number % words.count])", "\(words[number % 7])"]
                ---

                \(paragraphs[0])

                \(image)

                ## More

                \(paragraphs.dropFirst().joined(separator: "\n\n"))

                """
            try Data(post.utf8).write(to: site.appending(path: postFile(number)))
        }

        try await git(["init", "-q", "-b", "main"], in: site)
        try await git(["add", "-A"], in: site)
        try await git(["commit", "-q", "-m", "A made-up site"], in: site)
    }

    /// Runs the app's own git, with the settings that the app gives it.
    static func git(_ arguments: [String], in folder: URL) async throws {
        let result = try await ProcessSupervisor.shared.run(
            source: "probe:git", executable: URL(fileURLWithPath: "/usr/bin/git"),
            arguments: ["-c", "user.name=Probe", "-c", "user.email=probe@example.invalid"] + arguments,
            currentDirectoryURL: folder)
        guard result.exitCode == 0 else {
            throw ProbeError("git \(arguments.joined(separator: " ")) failed: \(result.stderr)")
        }
    }
}

/// A fast source of random numbers that gives the same site each time.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
#endif
