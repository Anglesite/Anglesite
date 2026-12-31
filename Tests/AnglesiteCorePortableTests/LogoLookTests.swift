import Foundation
import Testing
@testable import AnglesiteCore

@Suite("What the app measures in a logo")
struct LogoLookTests {
    /// Draws a picture point by point. `nil` is a clear pixel.
    private static func measure(size: Int = 120, _ color: (_ x: Double, _ y: Double) -> String?) -> LogoLook? {
        var pixels: [UInt8] = []
        for y in 0..<size {
            for x in 0..<size {
                let rgb = color(Double(x) / Double(size), Double(y) / Double(size)).flatMap { WCAGContrast.hexToRGB($0) }
                pixels += rgb.map { [UInt8($0.r), UInt8($0.g), UInt8($0.b), 255] } ?? [0, 0, 0, 0]
            }
        }
        return LogoLook.measure(rgba: pixels, width: size, height: size)
    }

    private static func isInCircle(_ x: Double, _ y: Double, _ centerX: Double, _ centerY: Double, _ radius: Double) -> Bool {
        (x - centerX) * (x - centerX) + (y - centerY) * (y - centerY) < radius * radius
    }

    /// Two filled circles in strong colors.
    static let balloons = measure { x, y in
        isInCircle(x, y, 0.32, 0.5, 0.26) ? "#ff5a1f" : isInCircle(x, y, 0.7, 0.5, 0.22) ? "#1f7aff" : nil
    }
    /// Heavy black blocks and one red one, on white.
    static let blocks = measure { x, y in
        guard (0.1..<0.9).contains(x), (0.3..<0.7).contains(y) else { return "#ffffff" }
        return x < 0.6 ? "#141414" : "#d2200a"
    }
    /// Thin brown lines on nothing.
    static let lines = measure { x, y in
        let isLine = (0.2..<0.22).contains(x) || (0.5..<0.52).contains(x) || (0.8..<0.82).contains(x)
        return isLine && (0.1..<0.9).contains(y) ? "#6b3f22" : nil
    }
    /// Thin bright lines on a dark ground.
    static let tubes = measure { x, y in
        let isLine = (0.2..<0.22).contains(x) || (0.6..<0.62).contains(x) || (0.4..<0.42).contains(y)
        return isLine && (0.1..<0.9).contains(x) && (0.1..<0.9).contains(y) ? (x < 0.5 ? "#ff6bd7" : "#7cf6c5") : "#0c0818"
    }

    @Test("round and heavy, with its colors in the order of their strength")
    func roundForms() throws {
        let look = try #require(Self.balloons)
        #expect(look.colors == ["#ff5a1f", "#1f7aff"])
        #expect(look.shape == .round)
        #expect(look.weight == .heavy)
        #expect(look.palettes == [.bright])
    }

    @Test("straight and heavy: the ground isn't a color of the logo, and red comes before black")
    func straightForms() throws {
        let look = try #require(Self.blocks)
        #expect(look.colors == ["#d2200a", "#141414"])
        #expect(look.shape == .straight)
        #expect(look.weight == .heavy)
        #expect(look.palettes.contains(.mono))
    }

    @Test("thin lines, in brown and in light colors on a dark ground")
    func thinForms() throws {
        let lines = try #require(Self.lines), tubes = try #require(Self.tubes)
        #expect(lines.weight == .thin && lines.shape == .straight)
        #expect(lines.palettes == [.mono, .earth, .deep])
        #expect(tubes.weight == .thin && tubes.palettes.contains(.neon))
    }

    @Test("a picture with nothing in it, or with the wrong size, gives nothing")
    func empty() {
        #expect(Self.measure { _, _ in nil } == nil)
        #expect(LogoLook.measure(rgba: [0, 0, 0], width: 1, height: 1) == nil)
        #expect(LogoLook.measure(rgba: [], width: 10, height: 10) == nil)
        #expect(LogoLook.measure(rgba: [], width: -4, height: -4) == nil)
    }

    @Test("a plain square of one color gives that color")
    func onePlainColor() {
        #expect(Self.measure { _, _ in "#0b7285" }?.colors == ["#0b7285"])
    }

    // MARK: - From the logo to a theme

    private static func finder(choose: ThemeFinder.Chooser? = nil) throws -> ThemeFinder {
        let directory = SiteKindDescriptions.templateDirectory
        return ThemeFinder(
            catalog: try ThemeCatalog.load(templateURL: directory),
            words: try ThemeWordList.load(templateDirectory: directory), choose: choose)
    }

    @Test("the forms choose the theme without a model")
    func themes() async throws {
        let finder = try Self.finder()
        let expected: [(LogoLook?, Set<String>)] = [
            (Self.balloons, ["memphis", "friendly", "playful"]), (Self.blocks, ["structured"]),
            (Self.lines, ["formal"]), (Self.tubes, ["neon"]),
        ]
        for (logo, right) in expected {
            let logo = try #require(logo)
            let result = try #require(await finder.suggestion(for: "", logo: logo))
            #expect(right.contains(result.theme.id), "\(result.theme.id) for \(logo)")
            #expect(result.others.count == 2)
            #expect(result.colors.main == logo.colors.first)
        }
    }

    @Test("a description chooses the theme, and the logo still gives the colors")
    func wordsAndLogo() async throws {
        let logo = try #require(Self.balloons)
        let result = try #require(await Self.finder().suggestion(for: "an old library in green", logo: logo))
        #expect(result.theme.id == "formal")
        #expect(result.colors.main == "#ff5a1f" && result.colors.accent == "#1f7aff")
        #expect(result.colors.paper == "#f6ecdc")
    }

    @Test("words that name only colors change the logo's colors, and its forms choose the theme")
    func colorsAndLogo() async throws {
        let logo = try #require(Self.blocks)
        let current = try #require(ThemeCatalog.load(templateURL: SiteKindDescriptions.templateDirectory).theme(id: "glass"))
        let result = try #require(await Self.finder().suggestion(for: "make it purple", current: current, logo: logo))
        #expect(result.theme.id == "structured" && result.colors.main == "#6d28d9")
    }

    @Test("the forms of a logo alone never suggest a style of one decade or mood")
    func noStyles() async throws {
        let finder = try Self.finder()
        for shape in [LogoLook.Shape.round, .straight, .mixed] {
            for weight in [LogoLook.Weight.thin, .heavy] {
                for palette in LogoLook.Palette.allCases {
                    let logo = LogoLook(colors: ["#336699"], shape: shape, weight: weight, palettes: [palette])
                    let found = try #require(await finder.suggestion(for: "", logo: logo))
                    let groups = Set(([found.theme] + found.others).map(\.group))
                    #expect(groups.isSubset(of: [.digital, .clear, .warm]), "\(shape) \(weight) \(palette)")
                }
            }
        }
        // The owner's words can.
        let logo = LogoLook(colors: ["#336699"], shape: .straight, weight: .heavy, palettes: [.mono])
        #expect(await finder.suggestion(for: "a haunted cathedral", logo: logo)?.theme.id == "goth")
    }

    @Test("the model sees the logo's question, and isn't asked for colors or a page")
    func model() async throws {
        let logo = try #require(Self.blocks)
        let finder = try Self.finder { prompt, options, _ in
            #expect(prompt.contains("The picture is an owner's logo"))
            #expect(!prompt.contains("The owner's text:"))
            #expect(options.contains("formal"))
            return ["playful"]
        }
        #expect(await finder.suggestion(for: " ", logo: logo)?.theme.id == "playful")
    }

    @Test("only a clear answer makes a logo well known")
    func knownLogo() async throws {
        struct Boom: Error {}
        #expect(await (try Self.finder()).isKnownLogo() == false)
        #expect(await (try Self.finder { _, _, _ in ["well-known"] }).isKnownLogo())
        #expect(await (try Self.finder { _, _, _ in ["unknown"] }).isKnownLogo() == false)
        #expect(await (try Self.finder { _, _, _ in [] }).isKnownLogo() == false)
        #expect(await (try Self.finder { _, _, _ in throw Boom() }).isKnownLogo() == false)
    }
}
