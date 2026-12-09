# Warn on a chat edit card when the dry run doubts it

**Date:** 2026-12-09
**Status:** current
**Issue:** #2407 item 3 (related: #2358, #2398, #2403)

## Context

With a reviewer, `ApplyEditTool` makes a sidecar dry run before a text or setting edit card shows
(#2358). `ApplyEditSnapshot.refusingReasons` lists the refusals that the real edit would also
give: `no-match`, `ambiguous`, `dynamic-expression` and `parse-failed`. For those, the owner gets
no card and the model gets the refusal.

Other refusal reasons keep the card (#2398). Before this decision, the card did not show that the
dry run had failed. If the owner accepted the card without a change, the edit failed only after
they accepted it.

#2407 named `stale` and `invalid-input`. In
[anglesite-skills](https://github.com/Anglesite/anglesite-skills) `server/` (v1.15.2), neither
comes from a dry run of the two ops that get one (`replace-text`, `replace-attr`):

- `stale` needs `component.baseVersion`. `ApplyEditTool` never sends a component payload.
- `invalid-input` comes only from component ops, design tokens, `edit-style` and path checks.
  The text and attribute resolvers refuse with `no-match`, `ambiguous` or
  `dynamic-expression`.

Some reasons can still come from these dry runs, for example `write-failed` (the sidecar can't
read the file) or `internal-error`. A later sidecar can also add reasons.

## Decision

1. The card stays for a dry-run failure whose reason is not in `refusingReasons`. The owner can
   still edit the text, and the real edit reports its own error.
2. That card warns the owner. `ApplyEditSnapshot.mayNotApply(_:op:)` sets
   `AssistantProposal.mayNotApply`, and the app adds one fixed sentence to the card's detail:
   "This change may not work as written. Edit the text, or ask for a different change."
3. The card never shows the sidecar's message. That text names files, ops and parsers, and the
   owner must not have to read it (#1963 D1). The Debug pane still logs the edit.
4. A dry run that fails with no reason gets no warning. A transport error or an unparsable reply
   tells nothing about the edit.
5. One sentence covers all reasons. No reason that can come from these dry runs today has a
   different fix that the owner can do, so a sentence for each reason gives nothing more.

## Consequences

- If a later sidecar can say that a refusal depends on the text, it must give a reason that is
  not in `refusingReasons`. Then the card shows with the warning. If the real edit will always
  fail, add the reason to `refusingReasons` instead.
- A new op that gets a dry run (`ApplyEditSnapshot.dryRunOps`) gets the same rule.
