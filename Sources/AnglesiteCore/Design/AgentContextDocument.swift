import Foundation

/// Renders `Source/AGENTS.md` — a short pointer that tells an outside coding agent (Codex, Claude
/// Code, an ACP backend) to read `DESIGN.md` and `PRODUCT.md` before it changes how the site looks
/// or reads (#2555). Agents look for `AGENTS.md` at a repo's root on their own; they do not look
/// for `DESIGN.md` unless told to.
///
/// Written by ``DesignApplyService`` only when the site has no `AGENTS.md`. It carries no
/// ownership marker: once written it is the owner's file, and agents are told they may add their
/// own notes to it, so a later apply never replaces it.
public enum AgentContextDocument {
    /// The whole file. Fixed text: it points at the documents rather than copying them, so it
    /// never goes stale when the design changes.
    public static func render() -> String {
        """
        # Notes for coding agents

        This website is managed with Anglesite. Before you change how it looks or how it reads:

        - Read `DESIGN.md`. Its front matter holds the design tokens in the design.md format \
        (https://github.com/google-labs-code/design.md); its sections hold the rules, \
        including any "Do's and Don'ts".
        - Read `PRODUCT.md`, when the site has one, for who the site is for and what it is for.
        - Change colors, fonts, corner sizes and spacing only through the CSS custom properties in \
        `src/styles/global.css`. Do not hard-code a color or a font anywhere else.
        - Put new rules in `src/styles/global.css` too, and in no `@layer`, so that they win over the theme. `src/styles/look.css`, when the site has it, \
        is the style of its theme, and a change of theme replaces it.
        - When you change one of those properties, change the same token in `DESIGN.md`, so the \
        two stay in step.

        Anglesite wrote this file because the site had none. It won't replace it, so add notes \
        for later agents below.

        """
    }
}
