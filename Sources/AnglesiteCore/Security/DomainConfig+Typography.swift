import Foundation

extension DomainConfig {
    /// `anglesite.json`'s `typography` value (#2557): whether the site's build fixes punctuation
    /// (curly quotes, dashes, ellipses, …) by each page's language, and which polytypo rules it
    /// uses. The template's `scripts/typography.ts` is the reader that acts on it; this mirrors
    /// its rules so the Settings pane shows what the build will really do.
    ///
    /// The file may hold either shape the template accepts, and each is kept as written so a save
    /// by any other producer never rewrites the owner's own choice of shape:
    /// - ``shorthand(_:)``: the bare `"typography": true` / `false`.
    /// - ``settings(enabled:rules:sourceCheck:)``: the object
    ///   `{ "enabled": …, "rules": { "dashes": false }, "sourceCheck": true }`.
    ///   A rule whose value isn't a boolean is dropped on read, like the template drops it; it
    ///   still survives on disk because `DomainConfigStore`'s merge leaves keys it isn't given.
    ///   Unknown rule names with a boolean value are kept, so a rule a newer polytypo adds round-trips.
    ///   `sourceCheck` (#2557) has the safety check point out plain punctuation in the site's
    ///   Markdown source; off unless `true` (`scripts/typography-source-gate.ts`).
    public enum Typography: Equatable, Sendable {
        case shorthand(Bool)
        case settings(enabled: Bool?, rules: [String: Bool]?, sourceCheck: Bool? = nil)

        /// The rule names `scripts/typography-settings.ts`' `TYPOGRAPHY_RULES` lists, in the same order.
        public static let ruleNames: [String] = [
            "spaces", "ellipsis", "dashes", "ranges", "hyphen",
            "quotes", "quote-punctuation", "apostrophe", "symbols", "nbsp",
        ]

        /// Whether `rule` is on when the file doesn't name it: every rule is, except
        /// `quote-punctuation` (polytypo's own default; it moves a period inside closing quotes).
        public static func defaultValue(forRule rule: String) -> Bool {
            rule != "quote-punctuation"
        }

        /// Whether the build typesets the site: `false` only for `"typography": false` or
        /// `"enabled": false`, the same test as the template's `typographyEnabled`.
        public var isEnabled: Bool {
            switch self {
            case .shorthand(let on):
                return on
            case .settings(let enabled, _, _):
                return enabled != false
            }
        }

        /// The rule switches the file sets, `[:]` for the shorthand.
        public var rules: [String: Bool] {
            switch self {
            case .shorthand:
                return [:]
            case .settings(_, let rules, _):
                return rules ?? [:]
            }
        }

        /// Whether the safety check looks for plain punctuation in the Markdown source: only for
        /// `"sourceCheck": true` with typography on, the same test as the template's
        /// `typographySourceCheckEnabled`. Never for the shorthand.
        public var isSourceCheckEnabled: Bool {
            switch self {
            case .shorthand:
                return false
            case .settings(let enabled, _, let sourceCheck):
                return enabled != false && sourceCheck == true
            }
        }

        /// Whether `rule` is on: the file's own switch, else the rule's default.
        public func isRuleEnabled(_ rule: String) -> Bool {
            rules[rule] ?? Self.defaultValue(forRule: rule)
        }

        /// This value with typography turned on or off, always as an explicit `"enabled"` in the
        /// object form. Explicit because `DomainConfigStore` merges over the file: leaving the key
        /// out would leave an old `"enabled": false` in place.
        public func settingEnabled(_ on: Bool) -> Typography {
            switch self {
            case .shorthand:
                return .settings(enabled: on, rules: nil)
            case .settings(_, let rules, let sourceCheck):
                return .settings(enabled: on, rules: rules, sourceCheck: sourceCheck)
            }
        }

        /// This value with one rule switched, as an explicit value in the object form. A shorthand
        /// keeps its on/off as an explicit `"enabled"`: the object replaces the bare boolean on
        /// disk, and an object without `"enabled"` would mean on.
        public func settingRule(_ rule: String, enabled: Bool) -> Typography {
            var rules = self.rules
            rules[rule] = enabled
            switch self {
            case .shorthand(let on):
                return .settings(enabled: on, rules: rules)
            case .settings(let current, _, let sourceCheck):
                return .settings(enabled: current, rules: rules, sourceCheck: sourceCheck)
            }
        }

        /// This value with the source check turned on or off, as an explicit `"sourceCheck"` in
        /// the object form (explicit for the same merge reason as ``settingEnabled(_:)``). A
        /// shorthand keeps its on/off as an explicit `"enabled"`.
        public func settingSourceCheck(_ on: Bool) -> Typography {
            switch self {
            case .shorthand(let enabled):
                return .settings(enabled: enabled, rules: nil, sourceCheck: on)
            case .settings(let enabled, let rules, _):
                return .settings(enabled: enabled, rules: rules, sourceCheck: on)
            }
        }
    }

    /// Whether the build typesets this site. A site with no `typography` value is on.
    public var typographyEnabled: Bool {
        typography?.isEnabled ?? true
    }

    /// Whether the safety check looks for plain punctuation in this site's Markdown source. Off
    /// for a site with no `typography` value.
    public var typographySourceCheckEnabled: Bool {
        typography?.isSourceCheckEnabled ?? false
    }

    /// Whether the build uses `rule` on this site, with the template's defaults.
    public func typographyRuleEnabled(_ rule: String) -> Bool {
        typography?.isRuleEnabled(rule) ?? Typography.defaultValue(forRule: rule)
    }
}

extension DomainConfig.Typography: Codable {
    /// The object form's keys. Not named `CodingKeys`, so it can't be read as input to the
    /// compiler's enum-case synthesis: both directions are written out below.
    private enum ObjectKeys: String, CodingKey {
        case enabled, rules, sourceCheck
    }

    /// A rule name, which can be any string.
    private struct RuleKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }

        init(stringValue: String) {
            self.stringValue = stringValue
        }

        init?(intValue: Int) {
            return nil
        }
    }

    /// Reads a bare boolean or an object. An object's `enabled` that isn't a boolean reads as
    /// absent (on), a `sourceCheck` that isn't a boolean as absent (off), and a rule that isn't a
    /// boolean is skipped, matching the template. Anything
    /// else (a string, a number, an array) throws; `DomainConfig`'s decoder turns that into `nil`.
    public init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(), let on = try? single.decode(Bool.self) {
            self = .shorthand(on)
            return
        }
        let container = try decoder.container(keyedBy: ObjectKeys.self)
        let enabled = try? container.decodeIfPresent(Bool.self, forKey: .enabled)
        let sourceCheck = try? container.decodeIfPresent(Bool.self, forKey: .sourceCheck)
        var rules: [String: Bool]?
        if let nested = try? container.nestedContainer(keyedBy: RuleKey.self, forKey: .rules) {
            var decoded: [String: Bool] = [:]
            for key in nested.allKeys {
                if let value = try? nested.decode(Bool.self, forKey: key) {
                    decoded[key.stringValue] = value
                }
            }
            rules = decoded
        }
        self = .settings(enabled: enabled, rules: rules, sourceCheck: sourceCheck)
    }

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .shorthand(let on):
            var container = encoder.singleValueContainer()
            try container.encode(on)
        case .settings(let enabled, let rules, let sourceCheck):
            var container = encoder.container(keyedBy: ObjectKeys.self)
            try container.encodeIfPresent(enabled, forKey: .enabled)
            try container.encodeIfPresent(rules, forKey: .rules)
            try container.encodeIfPresent(sourceCheck, forKey: .sourceCheck)
        }
    }
}
