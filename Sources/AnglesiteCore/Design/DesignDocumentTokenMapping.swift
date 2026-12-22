import Foundation

/// Maps a ``DesignDocument``'s tokens onto the CSS custom properties the site template declares
/// in `src/styles/global.css` (#2555).
///
/// The template has a fixed set of slots (`--color-primary`, `--font-heading`, `--radius-md`, …),
/// while design.md files name tokens freely: the spec only recommends names, and generators use
/// their own (`on-surface` vs `text`, `headline-lg` vs `h1`). So each slot takes the first of a
/// short list of common names. A token no slot takes is listed in ``unusedTokens`` so the import
/// preview can say what was left out, rather than the owner finding out later.
///
/// Every value is checked before it can reach `global.css`. An imported file comes from outside
/// the site, so a value that is not a plain colour, length or font list (anything with `;`, `{`,
/// `}` or similar) is refused and listed in ``rejected`` instead of written.
public struct DesignDocumentTokenMapping: Sendable, Equatable {
    /// A token that matched a slot but whose value the checks refused.
    public struct Rejection: Sendable, Equatable {
        /// The token's dot path, e.g. `colors.primary`.
        public let tokenPath: String
        /// The value as the file gave it.
        public let value: String

        /// Creates a rejection record.
        public init(tokenPath: String, value: String) {
            self.tokenPath = tokenPath
            self.value = value
        }
    }

    /// The values to write, keyed like ``DesignTokenWriter``'s output (no `--` prefix), ready for
    /// ``DesignApplyInput/cssVars``.
    public let cssVars: [String: String]
    /// For each key of ``cssVars`` that came from the file, the token path it came from. Keys
    /// derived rather than read (`ui-lightness-min`/`-max`) have no entry.
    public let sources: [String: String]
    /// Token paths no template slot uses yet, sorted — motion, components and so on.
    public let unusedTokens: [String]
    /// Tokens that matched a slot but carried a value the checks refused.
    public let rejected: [Rejection]

    /// Creates a mapping result. Public so tests can state expectations directly.
    public init(cssVars: [String: String], sources: [String: String], unusedTokens: [String], rejected: [Rejection]) {
        self.cssVars = cssVars
        self.sources = sources
        self.unusedTokens = unusedTokens
        self.rejected = rejected
    }

    /// `true` when nothing from the file can be applied — no slot matched a valid value.
    public var isEmpty: Bool { sources.isEmpty }

    // MARK: - Slots

    /// What kind of value a slot holds, which decides the check its value must pass.
    enum ValueKind {
        case color, length, fontFamily
        /// A length where a bare number means pixels, as design.md tools often write a font size
        /// or a width (`fontSize: 16`); `16` becomes `16px`, which CSS needs.
        case size
        /// A line height, written back as a multiplier (`1.5`) or a fixed length. A bare number
        /// above ``maxLineHeightMultiplier`` is pixels (`lineHeight: 24` beside `fontSize: 16`),
        /// and `150%` or `1.5em` become `1.5`, so the height follows the body text size rather
        /// than the root's.
        case lineHeight
        /// `none`, or one or more `box-shadow` layers of lengths and colours.
        case shadow
    }

    /// One template slot and the token paths that can fill it, most specific first.
    struct Slot {
        let cssVar: String
        let kind: ValueKind
        let candidates: [String]
    }

    /// Colour names under `colors.` (also tried under `colors.light.`, the spec's convention for a
    /// light/dark split). Order matters: the first name the file defines wins.
    ///
    /// The camel-case names are the paired roles freedesignmd.com (`freedesignmd/v2`) and
    /// shadcn/ui use: `card` is the card colour, `mutedForeground` the secondary text and
    /// `destructive` the danger colour. There `muted` is a pale fill, not text, so
    /// `mutedForeground` comes before it.
    static let colorSlots: [(cssVar: String, names: [String])] = [
        ("color-primary", ["primary", "brand"]),
        // `secondary` is the spec's (and Material's) second brand colour and `tertiary` the
        // contrasting third, so the second one is the closer match for the template's accent.
        // A file with paired roles tries `pairedRoleAccentCandidates(_:groups:)` first; see there.
        ("color-accent", ["accent", "secondary", "tertiary"]),
        ("color-background", ["background", "surface", "neutral"]),
        ("color-surface", ["surface-container", "surface-variant", "surface-alt", "card", "surface"]),
        ("color-text", ["text", "on-surface", "on-background", "foreground", "ink"]),
        ("color-text-muted", [
            "text-muted", "mutedForeground", "muted-foreground", "muted", "on-surface-variant", "text-secondary",
        ]),
        ("color-success", ["success"]),
        ("color-danger", ["error", "danger", "destructive"]),
    ]

    /// The `--color-accent` candidates for a file with paired roles (`hasPairedRoles(_:)`), most
    /// likely first.
    ///
    /// In that layout `accent` is sometimes a pale fill for hovered rows and quiet buttons
    /// (freedesignmd's own example gives `accent: #e8f1ff`) and sometimes the brand's vivid second
    /// colour (`stadium-bank`'s `#ccf24d`, `magazine-bold`'s `#ffe500`). The template's
    /// `--color-accent` draws the Callout and Badge borders, clamped to a dark enough lightness
    /// but keeping its chroma (`src/lib/block-colors.css`), so a pale tint would draw grey marks.
    /// So the choice goes by measured colourfulness:
    ///
    /// 1. `accent`, when it is a hex colour with an OKLCH chroma of at least
    ///    `vividAccentChroma`.
    /// 2. `ring`, the focus-ring colour, which is by convention the brand's vivid hue — unless it
    ///    is the same colour as `primary` (24 of freedesignmd's 31 systems), where it adds nothing.
    /// 3. `accentForeground`, the next most likely vivid one.
    /// 4. The usual names (`accent`, `secondary`, `tertiary`).
    ///
    /// A non-hex `accent` (`oklch()`, a name) can't be measured here, so it keeps the order from
    /// step 2. None of these is ever text on the page background in the template, and the
    /// readability check does not look at the accent, so a dull choice costs nothing but a duller
    /// border.
    ///
    /// - Parameters:
    ///   - tokens: The file's tokens.
    ///   - groups: Where the palette's colours sit: `colors.` and `colors.light.` for the light
    ///     palette, `colors.dark.` for the dark one.
    static func pairedRoleAccentCandidates(
        _ tokens: [String: String], groups: [String] = ["colors.", "colors.light."]
    ) -> [String] {
        func paths(_ name: String) -> [String] { groups.map { $0 + name } }
        /// The value of the first of `names` the file defines, as `checked(_:as:)` reads a colour.
        func color(_ names: [String]) -> String? {
            let raw = names.flatMap(paths).compactMap { tokens[$0] }.first
            return raw.flatMap { checked($0, as: .color) }?.lowercased()
        }
        var candidates: [String] = []
        if let accent = color(["accent"]), let chroma = oklchChroma(accent), chroma >= vividAccentChroma {
            candidates += paths("accent")
        }
        let primary = color(["primary", "brand"])
        let ring = color(["ring"])
        if ring == nil || ring != primary {
            candidates += paths("ring")
        }
        candidates += ["accentForeground", "accent-foreground"].flatMap(paths)
        return candidates
    }

    /// The OKLCH chroma at or above which a paired-role file's own `accent` is used as the
    /// template's accent. freedesignmd's vivid accents measure about 0.16 to 0.19 (`#ffd23f`
    /// 0.162, `#ccf24d` 0.190), its pale fills below 0.03 (`#e8f1ff` 0.021), so 0.12 sits well
    /// between them.
    static let vividAccentChroma = 0.12

    /// The OKLCH chroma of a `#rgb`/`#rrggbb` colour (0 for a grey, about 0.32 at most for sRGB),
    /// or `nil` for any other form. sRGB is made linear, taken to OKLab with Björn Ottosson's
    /// matrices, and the chroma is the length of (a, b).
    static func oklchChroma(_ hex: String) -> Double? {
        guard isCheckableHex(hex), let rgb = WCAGContrast.hexToRGB(hex) else { return nil }
        func linear(_ channel: Int) -> Double {
            let c = Double(channel) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let (r, g, b) = (linear(rgb.r), linear(rgb.g), linear(rgb.b))
        // Linear sRGB is never negative, so a plain cube root is safe.
        let l = pow(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b, 1.0 / 3.0)
        let m = pow(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b, 1.0 / 3.0)
        let s = pow(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b, 1.0 / 3.0)
        let a = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
        let bAxis = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
        return (a * a + bAxis * bAxis).squareRoot()
    }

    /// `true` when `tokens` use paired colour roles — `primary` with `primaryForeground`, as
    /// freedesignmd.com and shadcn/ui do — flat or under `colors.light` or `colors.dark`.
    static func hasPairedRoles(_ tokens: [String: String]) -> Bool {
        ["colors.", "colors.light.", "colors.dark."].contains { group in
            ["primaryForeground", "primary-foreground", "accentForeground", "accent-foreground"]
                .contains { tokens[group + $0] != nil }
        }
    }

    /// The prefix of the keys that hold the dark palette (#2555). `dark-color-background` is the
    /// page colour in dark mode: ``DesignApplyService`` writes it as `--color-background` in the
    /// stylesheet's `@media (prefers-color-scheme: dark) { :root { … } }` block, and drops it when
    /// the stylesheet has no such block. A design file gives these as `colors.dark.<name>`, with
    /// the same names as the light colours.
    public static let darkKeyPrefix = "dark-"

    /// The dark palette's slots: each colour slot again, read from `colors.dark.<name>`, and the
    /// dark link colour `color-link-dark` from `colors.dark.link`. When a file has dark colours
    /// but no dark link colour, ``map(_:)`` sets the link to the dark primary.
    static var darkColorSlots: [Slot] {
        colorSlots.map { slot in
            Slot(cssVar: darkKeyPrefix + slot.cssVar, kind: .color, candidates: slot.names.map { "colors.dark.\($0)" })
        } + [Slot(cssVar: "color-link-dark", kind: .color, candidates: ["colors.dark.link"])]
    }

    /// Typography style names, most heading-like first, for `--font-heading`.
    static let headingStyles = ["headline-display", "display", "headline-lg", "h1", "headline-md", "h2", "headline", "heading", "title-lg", "title"]
    /// Typography style names, most body-like first, for `--font-body`.
    static let bodyStyles = ["body-md", "body", "body-lg", "body-sm", "text", "paragraph"]

    static var slots: [Slot] {
        var slots = colorSlots.map { slot in
            Slot(cssVar: slot.cssVar, kind: .color,
                 candidates: slot.names.flatMap { ["colors.\($0)", "colors.light.\($0)"] })
        }
        // freedesignmd.com names its faces by role under `fonts` (`fonts.display`, `fonts.body`).
        slots.append(Slot(cssVar: "font-heading", kind: .fontFamily,
                          candidates: headingStyles.map { "typography.\($0).fontFamily" }
                            + ["typography.fontFamily.heading", "typography.fontFamily.display",
                               "fonts.heading", "fonts.display"]))
        slots.append(Slot(cssVar: "font-body", kind: .fontFamily,
                          candidates: bodyStyles.map { "typography.\($0).fontFamily" }
                            + ["typography.fontFamily.body", "fonts.body"]))
        for size in ["sm", "md", "lg"] {
            slots.append(Slot(cssVar: "radius-\(size)", kind: .length, candidates: ["rounded.\(size)", "radius.\(size)"]))
        }
        slots.append(Slot(cssVar: "spacing-unit", kind: .length, candidates: ["spacing.unit", "spacing.base"]))
        slots += sizeSlots
        slots += darkColorSlots
        return slots
    }

    /// Body text size and line height, the three largest heading sizes, two shadows and the page
    /// width — the template tokens added for #2555's fifth part. They are kept apart from
    /// ``slots``'s first tokens because a site made before them has no CSS rule that reads them
    /// (see ``DesignSettingsModel/offersSizes``).
    ///
    /// freedesignmd.com's `type` group (`type.body.size`, `type.body.leading`, `type.h1.size`),
    /// `radius`, `shadow.light` and `layout.max_width` are read too. Its `layout.measure` (a line
    /// length such as `60ch`) is not the page width, so it stays unused. A heading's
    /// `size_mobile` turns its size into a fluid one; see `fluidSize(mobile:desktop:)`.
    static var sizeSlots: [Slot] {
        var slots = [
            Slot(cssVar: "font-size-body", kind: .size,
                 candidates: bodyStyles.map { "typography.\($0).fontSize" } + ["typography.fontSize.body", "type.body.size"]),
            Slot(cssVar: "line-height-body", kind: .lineHeight,
                 candidates: bodyStyles.map { "typography.\($0).lineHeight" }
                    + ["typography.lineHeight.body", "type.body.leading"]),
        ]
        // Most specific first: `headline-lg` is the spec's name for the page heading, and the
        // display styles are larger than any heading the template draws outside the hero.
        let headings: [(level: Int, names: [String])] = [
            (1, ["headline-lg", "h1", "heading-1"]),
            (2, ["headline-md", "h2", "heading-2"]),
            (3, ["headline-sm", "h3", "heading-3"]),
        ]
        for heading in headings {
            slots.append(Slot(cssVar: "font-size-h\(heading.level)", kind: .size,
                              candidates: heading.names.map { "typography.\($0).fontSize" } + ["type.h\(heading.level).size"]))
        }
        for size in ["sm", "md"] {
            slots.append(Slot(cssVar: "shadow-\(size)", kind: .shadow, candidates: [
                "shadows.\(size)", "shadow.\(size)", "elevation.\(size)", "shadows.light.\(size)", "shadow.light.\(size)",
            ]))
        }
        slots.append(Slot(cssVar: "content-width", kind: .size, candidates: [
            "layout.content-width", "layout.contentWidth", "layout.max-width", "layout.maxWidth",
            "layout.max_width", "layout.container", "spacing.container", "sizes.container",
        ]))
        return slots
    }

    // MARK: - Mapping

    /// Maps `document`'s tokens onto the template's slots.
    ///
    /// `--color-surface` takes `surface` only when `--color-background` came from a different
    /// token, so a file that names just `surface` does not paint cards and page the same colour
    /// by accident of the name list — the template's own `--color-surface` stays instead. The
    /// dark palette follows the same rule.
    ///
    /// A file with dark colours but no `colors.dark.link` gets its dark primary as the dark link
    /// colour, `color-link-dark`, which the template's dark block points `--color-link` at. The
    /// dark primary is the file's brand colour chosen for a dark page, while the site's old dark
    /// link colour was chosen for the old dark background and may not be readable on the new one.
    /// Like the decoration range, it is derived, so ``sources`` has no entry for it.
    ///
    /// - Parameter document: A parsed `DESIGN.md`.
    /// - Returns: The values to write and an account of what was used, left out or refused.
    public static func map(_ document: DesignDocument) -> DesignDocumentTokenMapping {
        let tokens = document.tokens
        var cssVars: [String: String] = [:]
        var sources: [String: String] = [:]
        var rejected: [Rejection] = []

        let pairedRoles = hasPairedRoles(tokens)
        for slot in slots {
            let palette = slot.cssVar.hasPrefix(darkKeyPrefix) ? darkKeyPrefix : ""
            var candidates = slot.candidates
            if pairedRoles, slot.cssVar == palette + "color-accent" {
                let groups = palette.isEmpty ? ["colors.", "colors.light."] : ["colors.dark."]
                candidates = pairedRoleAccentCandidates(tokens, groups: groups) + candidates
            }
            for path in candidates {
                guard let raw = tokens[path] else { continue }
                if slot.cssVar == palette + "color-surface", sources[palette + "color-background"] == path { continue }
                guard let value = checked(raw, as: slot.kind) else {
                    rejected.append(Rejection(tokenPath: path, value: raw))
                    continue
                }
                cssVars[slot.cssVar] = value
                sources[slot.cssVar] = path
                break
            }
        }
        if cssVars["color-link-dark"] == nil, let darkPrimary = cssVars[darkKeyPrefix + "color-primary"] {
            cssVars["color-link-dark"] = darkPrimary
        }
        // freedesignmd gives each heading a phone size beside its desktop one
        // (`h1: { size: 64, size_mobile: 44 }`); the template has one size per heading, so the
        // two become a fluid size between them.
        var alsoRead: [String] = []
        for level in 1...3 {
            let key = "font-size-h\(level)"
            guard let source = sources[key], source.hasSuffix(".size"), let desktop = cssVars[key],
                  let raw = tokens[source + "_mobile"] else { continue }
            guard let mobile = checked(raw, as: .size) else {
                rejected.append(Rejection(tokenPath: source + "_mobile", value: raw))
                continue
            }
            alsoRead.append(source + "_mobile")
            if let fluid = fluidSize(mobile: mobile, desktop: desktop) { cssVars[key] = fluid }
        }

        // Heading and body fall back to each other when a file gives only one font family.
        if cssVars["font-heading"] == nil, let body = cssVars["font-body"] {
            cssVars["font-heading"] = body
            sources["font-heading"] = sources["font-body"]
        }

        // Block decoration's lightness range follows the page background, as for generated
        // designs (#2432) — see `DesignTokenWriter.templateCSSVars(for:)`.
        if let background = cssVars["color-background"], WCAGContrast.hexToRGB(background) != nil {
            let darkPage = WCAGContrast.contrastRatio(background, "#ffffff")
                > WCAGContrast.contrastRatio(background, "#000000")
            let lightness = darkPage
                ? DesignTokenWriter.darkPageDecorationLightness
                : DesignTokenWriter.lightPageDecorationLightness
            cssVars["ui-lightness-min"] = lightness.min
            cssVars["ui-lightness-max"] = lightness.max
        }

        let used = Set(sources.values).union(rejected.map(\.tokenPath)).union(alsoRead)
        let unused = tokens.keys.filter { !used.contains($0) }.sorted()
        return DesignDocumentTokenMapping(cssVars: cssVars, sources: sources, unusedTokens: unused, rejected: rejected)
    }

    // MARK: - Value checks

    /// Characters no accepted value may contain: anything that could end a declaration, open a
    /// block, start markup or escape out of the value.
    static let forbidden = CharacterSet(charactersIn: ";{}<>\\`@\n\r")

    /// `raw` normalized for `global.css`, or `nil` when it is not a safe value of `kind`.
    static func checked(_ raw: String, as kind: ValueKind) -> String? {
        let value = raw.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty, value.count <= 200, value.rangeOfCharacter(from: forbidden) == nil else { return nil }
        switch kind {
        case .color:
            guard isColor(value) else { return nil }
            // `#rgb` → `#rrggbb`: the contrast audit and the wizard's swatches read six digits.
            if value.count == 4, value.hasPrefix("#") {
                return "#" + value.dropFirst().map { "\($0)\($0)" }.joined()
            }
            return value
        case .length: return isLength(value) ? value : nil
        case .fontFamily: return fontStack(value)
        case .size:
            if isFluidSize(value) { return value }
            guard isLength(value), !value.hasPrefix("-") else { return nil }
            return value.allSatisfy({ $0.isNumber || $0 == "." }) && Double(value) != 0 ? value + "px" : value
        case .lineHeight:
            guard isLength(value), !value.hasPrefix("-") else { return nil }
            if let number = Double(value) {
                return number > maxLineHeightMultiplier ? value + "px" : value
            }
            for (unit, scale) in [("%", 100.0), ("em", 1.0)] where value.hasSuffix(unit) && !value.hasSuffix("rem") {
                guard let number = Double(value.dropLast(unit.count)) else { return nil }
                return multiplier(number / scale)
            }
            return value
        case .shadow: return isShadow(value) ? value : nil
        }
    }

    /// The narrowest and widest viewport widths, in pixels, that `fluidSize(mobile:desktop:)`
    /// scales between: a common phone width and freedesignmd's usual page width.
    static let fluidViewportRange = (min: 375.0, max: 1280.0)

    /// A size that is `mobile` on a 375px-wide screen, `desktop` from 1280px up, and in between
    /// grows with the screen width: `clamp(44px, 35.71px + 2.21vw, 64px)` for 44px and 64px.
    /// `nil` unless both are pixel sizes and `mobile` is the smaller, so the caller keeps
    /// `desktop` as it is. The result is the one shape `isFluidSize(_:)` accepts.
    static func fluidSize(mobile: String, desktop: String) -> String? {
        guard mobile.hasSuffix("px"), desktop.hasSuffix("px"),
              let small = Double(mobile.dropLast(2)), let large = Double(desktop.dropLast(2)),
              small > 0, small < large else { return nil }
        let range = fluidViewportRange
        // 1vw is 1% of the screen width, so the slope per pixel of width × 100.
        let slope = (large - small) / (range.max - range.min)
        let intercept = small - slope * range.min
        let growth = "\(twoDecimals(slope * 100))vw"
        // A phone size far below the desktop one gives a negative intercept: `9.94vw - 27.29px`.
        let preferred = intercept < 0
            ? "\(growth) - \(twoDecimals(-intercept))px"
            : "\(twoDecimals(intercept))px + \(growth)"
        return "clamp(\(twoDecimals(small))px, \(preferred), \(twoDecimals(large))px)"
    }

    /// `number` to two decimal places, without trailing zeros.
    private static func twoDecimals(_ number: Double) -> String {
        let value = (number * 100).rounded() / 100
        return value == value.rounded() ? String(Int(value)) : String(value)
    }

    /// `true` for `clamp(<min>, <length> ± <number>vw, <max>)` — the fluid size
    /// `fluidSize(mobile:desktop:)` writes, or the same with the two middle terms swapped.
    /// `<min>`, `<max>` and `<length>` are non-negative lengths in `px`, `rem` or `em`. Nothing
    /// else inside `clamp()` is accepted, so the value can never hold more than arithmetic on
    /// lengths.
    static func isFluidSize(_ value: String) -> Bool {
        guard value.hasPrefix("clamp("), value.hasSuffix(")"),
              let parts = splitTopLevel(String(value.dropFirst("clamp(".count).dropLast()), on: ","),
              parts.count == 3 else { return false }
        func plainLength(_ part: String) -> Bool {
            guard !part.hasPrefix("-"), ["px", "rem", "em"].contains(where: { part.hasSuffix($0) }) else { return false }
            return isLength(part)
        }
        func viewportWidth(_ part: String) -> Bool {
            guard part.hasSuffix("vw"), !part.hasPrefix("-") else { return false }
            let number = part.dropLast(2)
            return !number.isEmpty && number.allSatisfy({ $0.isNumber || $0 == "." }) && Double(number) != nil
        }
        guard plainLength(parts[0]), plainLength(parts[2]) else { return false }
        let middle = parts[1].split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard middle.count == 3, middle[1] == "+" || middle[1] == "-" else { return false }
        return (plainLength(middle[0]) && viewportWidth(middle[2]))
            || (viewportWidth(middle[0]) && plainLength(middle[2]))
    }

    /// The largest bare number read as a line-height multiplier; a larger one is pixels.
    static let maxLineHeightMultiplier = 4.0

    /// `number` as a plain multiplier, without a trailing `.0`.
    static func multiplier(_ number: Double) -> String {
        let rounded = (number * 10_000).rounded() / 10_000
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(rounded)
    }

    /// `none`, or comma-separated `box-shadow` layers: each one 2 to 4 lengths, an optional
    /// `inset` and at most one colour that passes ``isColor(_:)``. A value can therefore never
    /// load a URL or reach outside the declaration, and an elevation level such as `3` is
    /// refused rather than written as a shadow the browser drops.
    static func isShadow(_ value: String) -> Bool {
        if value.lowercased() == "none" { return true }
        guard let layers = splitTopLevel(value, on: ","), !layers.isEmpty else { return false }
        return layers.allSatisfy(isShadowLayer)
    }

    /// One `box-shadow` layer; see ``isShadow(_:)``.
    static func isShadowLayer(_ layer: String) -> Bool {
        guard let parts = splitTopLevel(layer, on: " ") else { return false }
        var lengths = 0
        var colors = 0
        var insets = 0
        for part in parts where !part.isEmpty {
            if part.lowercased() == "inset" {
                insets += 1
            } else if isLength(part) {
                lengths += 1
            } else if isColor(part) {
                colors += 1
            } else {
                return false
            }
        }
        return (2...4).contains(lengths) && colors <= 1 && insets <= 1
    }

    /// `value` split on `separator` outside brackets, each part trimmed; `nil` when the
    /// brackets don't balance.
    static func splitTopLevel(_ value: String, on separator: Character) -> [String]? {
        var parts: [String] = []
        var current = ""
        var depth = 0
        for c in value {
            if c == "(" { depth += 1 }
            if c == ")" { depth -= 1; if depth < 0 { return nil } }
            if c == separator, depth == 0 {
                parts.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(c)
            }
        }
        guard depth == 0 else { return nil }
        parts.append(current.trimmingCharacters(in: .whitespaces))
        return parts
    }

    /// Hex, a named colour, or a CSS colour function (`rgb()`, `oklch()`, `color-mix()`, …)
    /// built only from numbers, names, units and separators.
    static func isColor(_ value: String) -> Bool {
        if value.hasPrefix("#") {
            let digits = value.dropFirst()
            return [3, 4, 6, 8].contains(digits.count) && digits.allSatisfy(\.isHexDigit)
        }
        if value.allSatisfy({ $0.isASCII && $0.isLetter }) { return namedColors.contains(value.lowercased()) }
        let functions = ["rgb", "rgba", "hsl", "hsla", "hwb", "lab", "lch", "oklab", "oklch", "color", "color-mix"]
        guard let open = value.firstIndex(of: "("), value.hasSuffix(")"),
              functions.contains(value[..<open].lowercased()) else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.,%/ +-#()")
        guard value.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return false }
        var depth = 0
        for c in value {
            if c == "(" { depth += 1 }
            if c == ")" { depth -= 1; if depth < 0 { return false } }
        }
        return depth == 0
    }

    /// `true` for a `#rgb`/`#rrggbb` value — the forms the readability check and the wizard's
    /// swatches can read. Other valid colours (named, `oklch()`, …) apply fine but go unchecked.
    public static func isCheckableHex(_ value: String) -> Bool {
        WCAGContrast.hexToRGB(value) != nil && value.hasPrefix("#")
    }

    /// The CSS named colours, plus `transparent` and `currentcolor`, so a misspelt name is refused
    /// rather than written as a value the browser drops.
    static let namedColors: Set<String> = Set("""
        aliceblue antiquewhite aqua aquamarine azure beige bisque black blanchedalmond blue \
        blueviolet brown burlywood cadetblue chartreuse chocolate coral cornflowerblue cornsilk \
        crimson cyan darkblue darkcyan darkgoldenrod darkgray darkgreen darkgrey darkkhaki \
        darkmagenta darkolivegreen darkorange darkorchid darkred darksalmon darkseagreen \
        darkslateblue darkslategray darkslategrey darkturquoise darkviolet deeppink deepskyblue \
        dimgray dimgrey dodgerblue firebrick floralwhite forestgreen fuchsia gainsboro ghostwhite \
        gold goldenrod gray green greenyellow grey honeydew hotpink indianred indigo ivory khaki \
        lavender lavenderblush lawngreen lemonchiffon lightblue lightcoral lightcyan \
        lightgoldenrodyellow lightgray lightgreen lightgrey lightpink lightsalmon lightseagreen \
        lightskyblue lightslategray lightslategrey lightsteelblue lightyellow lime limegreen linen \
        magenta maroon mediumaquamarine mediumblue mediumorchid mediumpurple mediumseagreen \
        mediumslateblue mediumspringgreen mediumturquoise mediumvioletred midnightblue mintcream \
        mistyrose moccasin navajowhite navy oldlace olive olivedrab orange orangered orchid \
        palegoldenrod palegreen paleturquoise palevioletred papayawhip peachpuff peru pink plum \
        powderblue purple rebeccapurple red rosybrown royalblue saddlebrown salmon sandybrown \
        seagreen seashell sienna silver skyblue slateblue slategray slategrey snow springgreen \
        steelblue tan teal thistle tomato turquoise violet wheat white whitesmoke yellow \
        yellowgreen transparent currentcolor
        """.split(separator: " ").map(String.init))

    /// A number with an optional `px`, `rem`, `em`, `ch` or `%` unit.
    static func isLength(_ value: String) -> Bool {
        var number = Substring(value)
        for unit in ["rem", "px", "em", "ch", "%"] where number.hasSuffix(unit) {
            number = number.dropLast(unit.count)
            break
        }
        guard !number.isEmpty, Double(number) != nil else { return false }
        return number.allSatisfy { $0.isNumber || $0 == "." || $0 == "-" }
    }

    /// Generic families CSS defines, which are never quoted.
    static let genericFamilies: Set<String> = [
        "serif", "sans-serif", "monospace", "cursive", "fantasy", "system-ui",
        "ui-serif", "ui-sans-serif", "ui-monospace", "ui-rounded", "-apple-system",
    ]

    /// A font list ready for `font-family`. A single family name gets a fallback stack, so a
    /// font the site does not load still lands on a sensible system face. Returns `nil` for a
    /// value with characters a family name never needs.
    static func fontStack(_ value: String) -> String? {
        let allowed = CharacterSet.letters.union(.decimalDigits).union(CharacterSet(charactersIn: " ,-_.'\""))
        guard value.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        // An unbalanced quote would leave an unterminated CSS string and drop the whole list.
        guard value.filter({ $0 == "\"" }).count.isMultiple(of: 2),
              value.filter({ $0 == "'" }).count.isMultiple(of: 2) else { return nil }
        if value.contains(",") { return value }
        let name = value.trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
        if genericFamilies.contains(name.lowercased()) { return name }
        let quoted = name.contains(" ") ? "\"\(name)\"" : name
        let lower = name.lowercased()
        let fallback = ["mono", "code"].contains { lower.contains($0) } ? "ui-monospace, monospace" : "system-ui, sans-serif"
        return "\(quoted), \(fallback)"
    }
}
