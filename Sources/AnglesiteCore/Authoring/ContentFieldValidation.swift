// Sources/AnglesiteCore/Authoring/ContentFieldValidation.swift
import Foundation

/// Value checks shared by anything that accepts a `ContentTypeField`-shaped value, applied before
/// that value is persisted or otherwise acted on.
///
/// Scaffolding renders; this validates. Kept separate from `ContentScaffold` so a create path can
/// reject a bad value *before* asking for a render, and so the rules are testable on their own.
/// Not limited to content entries — `IntegrationPlanner` also validates its `.url` fields against
/// `isAbsoluteURL` below, since a wizard field feeding a CSP domain has the same host and
/// port/whitespace hazards as a `u-*` microformat property does.
public enum ContentFieldValidation {
    /// Whether `value` is an absolute URL with a scheme **and** a non-empty host.
    ///
    /// Deliberately stricter than the template's `z.string().url()`, which accepts anything
    /// `new URL()` parses — including `mailto:` and other host-less schemes. A `.url` field feeds a
    /// `u-*` microformat property (`u-bookmark-of`, `u-in-reply-to`, `u-like-of`) or a CSP domain
    /// entry, both of which need a dereferenceable target, so requiring a host is the useful rule.
    /// Anything accepted here is accepted by `z.string().url()`, because ``WebAddress`` reads as
    /// `new URL()` does, so a value that passes never fails `astro check`.
    ///
    /// The single definition of "is this a URL" for the module — see #1016.
    public static func isAbsoluteURL(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              // A browser drops a line break inside an address, but this value is also written into
              // YAML frontmatter as it was typed, where the break would start a second line.
              trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              WebAddress.isAbsolute(trimmed), WebAddress(trimmed)?.host?.isEmpty == false
        else { return false }
        return true
    }
}
