import Foundation

/// Renders `Source/AGENTS.md` — a short pointer that tells an outside coding agent (Codex, Claude
/// Code, an ACP backend) to read `DESIGN.md` and `PRODUCT.md` before it changes how the site looks
/// or reads (#2555). Agents look for `AGENTS.md` at a repo's root on their own; they do not look
/// for `DESIGN.md` unless told to.
///
/// Written by ``DesignApplyService`` on every design apply, under the same ownership gate as
/// `DESIGN.md` (``GeneratedDesignDocument``): an `AGENTS.md` the owner or a tool wrote is never
/// replaced, and is left without a notice, because it is theirs and not a design document.
public enum AgentContextDocument {
    /// The whole file. Fixed text: it points at the documents rather than copying them, so it
    /// never goes stale when the design changes.
    public static func render() -> String {
        """
        \(GeneratedDesignDocument.marker)

        # Notes for coding agents

        This website is managed with Anglesite. Before you change how it looks or how it reads:

        - Read `DESIGN.md`. Its front matter holds the design tokens in the design.md format \
        (https://github.com/google-labs-code/design.md); its sections hold the rules, \
        including any "Do's and Don'ts".
        - Read `PRODUCT.md` for who the site is for and what it is for.
        - Change colors, fonts, corner sizes and spacing only through the CSS custom properties in \
        `src/styles/global.css`. Do not hard-code a color or a font anywhere else.
        - When you change one of those properties, change the same token in `DESIGN.md`, so the \
        two stay in step.

        """
    }
}
