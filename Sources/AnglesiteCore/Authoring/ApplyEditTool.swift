import Foundation

/// What a reviewed assistant edit's dry run decides: which files it snapshots for ⌘Z (#2344),
/// and whether the card shows at all (#2358). Not gated, so CI tests it.
enum ApplyEditSnapshot {
    /// Whether the sidecar can preview `op` (anglesite-skills `server/apply-edit-dispatcher.mjs`,
    /// #2398). It refuses a dry run of an image edit (`not-implemented`: the preview would have
    /// to write optimized images), and it refuses `apply-instruction` at all (`needs-agent`).
    /// For those the tool skips the dry run: it could only fail, and costs a round trip.
    /// An allow-list (#2403 review): a new op gets no dry run, and its card shows, until the
    /// sidecar is checked to preview it.
    static let dryRunOps: Set<String> = [EditMessage.Op.replaceText, EditMessage.Op.replaceAttr]

    static func canDryRun(op: String) -> Bool { dryRunOps.contains(op) }

    /// What the tool tells the model in place of an edit it can never apply, or `nil` when the
    /// edit can go ahead (#2407). The sidecar's `replace-image-src` needs the image's bytes
    /// (`{filename, mimeType, dataURL}`, anglesite-skills `server/apply-edit-dispatcher.mjs`
    /// `processImageDrop`), and the model can only give a string, so the edit always failed with
    /// `image-optimize-failed` — after the owner had accepted its card. Refusing here shows no
    /// card and sends nothing. Dropping an image on the preview is the path that works.
    static func refusalBeforeSending(op: String) -> String? {
        guard op == EditMessage.Op.replaceImageSrc else { return nil }
        return "I can't replace an image from chat, so the page is unchanged. "
            + "Ask the owner to drag the new image onto the old one in the preview. Don't try this edit again."
    }

    /// The sidecar's refusal reasons that the real edit would also give, for the same page and
    /// element (#2398, checked against anglesite-skills `server/`): no element matches, several
    /// match, the text comes from a dynamic expression, or the page source doesn't parse.
    /// Others — `not-implemented`, `needs-agent`, `write-failed`, `internal-error`, and
    /// `invalid-input`, which can depend on the text the owner may still edit — keep the card,
    /// with a warning (``mayNotApply(_:op:)``).
    static let refusingReasons: Set<String> = ["no-match", "ambiguous", "dynamic-expression", "parse-failed"]

    /// True when the dry run says the site can't apply the edit, so the owner gets no card for
    /// it and the model gets the refusal instead (#2358): a refusal with one of the
    /// ``refusingReasons``, or an `.ambiguous` reply. Anything else — a transport error, an
    /// unparsable reply, a reason not in the list — still shows the card: the dry run is only a
    /// check, and the real edit reports its own error.
    static func refuses(_ preview: EditReply, op: String) -> Bool {
        guard canDryRun(op: op) else { return false }
        switch preview.status {
        case .ambiguous: return true
        case .failed: return preview.reason.map(refusingReasons.contains) ?? false
        case .applied, .preview: return false
        }
    }

    /// True when the card shows but should warn that the change may fail as written (#2407): the
    /// dry run failed with a reason that isn't one of the ``refusingReasons``. A failure with no
    /// reason (a transport error, an unparsable reply) gets no warning: the dry run couldn't
    /// check, which says nothing about the edit. See
    /// `docs/specs/2026-12-09-assistant-dry-run-warning-decision.md`.
    static func mayNotApply(_ preview: EditReply, op: String) -> Bool {
        guard canDryRun(op: op), preview.status == .failed, let reason = preview.reason else { return false }
        return !refusingReasons.contains(reason)
    }

    /// The files to snapshot around a reviewed edit (#2344): the file the model named, plus the
    /// file a dry run says the edit lands in when that differs. A dry run that fails or names no
    /// file adds nothing — the edit itself then reports what went wrong. A target that is not a
    /// plain path relative to `Source/` (absolute, or with a `..` part) is dropped too: one bad
    /// path makes `AssistantEditSnapshot.wrap` skip every snapshot, and the named file must keep
    /// its ⌘Z step. The edit's Debug-pane log then names the uncovered file.
    static func paths(named filePath: String, preview: EditReply) -> [String] {
        guard preview.status == .preview, let target = preview.file, isPlainRelative(target),
              target != filePath else {
            return [filePath]
        }
        return [filePath, target]
    }

    private static func isPlainRelative(_ path: String) -> Bool {
        !path.isEmpty && !path.hasPrefix("/") && !path.split(separator: "/").contains("..")
    }
}

// Gated on canImport: FoundationModels exists only on Apple platforms (cross-platform port
// design §5).
#if canImport(FoundationModels)
import FoundationModels

/// A FoundationModels `Tool` that lets the on-device model apply a structured edit to an element
/// on a page of the current site, routing through ``IntentEditBridge`` (and on to the plugin's
/// edit pipeline). Reuses ``GeneratedEditCommand`` (#154) as its arguments so the model speaks one
/// edit vocabulary.
public struct ApplyEditTool: Tool, Sendable {
    /// The tool's stable name. Exposed statically so callers (e.g. `FoundationModelAssistant`'s
    /// `.started` event) can report the attached tools without constructing an instance.
    public static let toolName = "applyEdit"
    /// `Tool` conformance — always ``toolName``, kept as an instance property only because the
    /// protocol requires one.
    public let name = ApplyEditTool.toolName
    /// `Tool` conformance: the prompt-visible description the on-device model reads to decide
    /// when (and how) to invoke this tool — instructions to the model, not UI copy.
    public let description = "Apply a structured text or attribute edit to a specific element in a page's source file. Provide the source file path, an element selector (or a simple tag like h1), the operation kind, and the replacement value. Use the selector 'selected' for the element the owner has selected. Images can't be replaced this way."

    private let bridge: IntentEditBridge
    private let siteID: String
    /// The structured `ElementInfo` for the element the user selected in the overlay, if any —
    /// taken from `AssistantContext.selectedElementSelector`. Preferred over a model-supplied
    /// selector because it's a real, resolved selector rather than a guess.
    private let contextSelector: JSONValue?
    /// The chat turn's selected element and the editor it is in. `nil` outside chat.
    private let selection: Selection?
    /// Shows the edit to the owner before it runs (#2318). `nil` applies directly (Siri, tests).
    private let reviewer: AssistantProposalReviewer?

    /// Where the tool finds the element that the owner selected when they sent the message, and the
    /// block editor that changes it. An edit through the editor names the block itself, so it can't
    /// land on another element with the same words, as a search in the page's source can.
    public struct Selection: Sendable {
        let turn: AssistantTurnSelection
        let siteDirectory: URL
        let access: @Sendable () async -> (any WYSIWYGBlockTextAccess)?

        /// - Parameters:
        ///   - turn: The element that the running chat turn is about.
        ///   - siteDirectory: The site's `Source/` directory.
        ///   - access: The block editor that is open now, if any.
        public init(
            turn: AssistantTurnSelection, siteDirectory: URL,
            access: @escaping @Sendable () async -> (any WYSIWYGBlockTextAccess)?
        ) {
            self.turn = turn
            self.siteDirectory = siteDirectory
            self.access = access
        }
    }

    /// A tool instance is scoped to one site and one selection snapshot: pass the overlay's
    /// resolved `ElementInfo` as `contextSelector` (or `nil` when nothing is selected) at
    /// construction, since FoundationModels tools can't receive per-call context beyond the
    /// model-generated arguments.
    public init(
        bridge: IntentEditBridge, siteID: String, contextSelector: JSONValue?,
        selection: Selection? = nil,
        reviewer: AssistantProposalReviewer? = nil
    ) {
        self.bridge = bridge
        self.siteID = siteID
        self.contextSelector = contextSelector
        self.selection = selection
        self.reviewer = reviewer
    }

    /// `Tool` conformance. Never throws in practice: every outcome — applied, ambiguous
    /// selector, unresolvable selector, bridge failure — is returned as a sentence for the model
    /// to relay or act on, because a thrown error would end the model's turn instead of letting
    /// it recover (e.g. by asking the user to select an element).
    public func call(arguments: GeneratedEditCommand) async throws -> String {
        // #2407: an edit the sidecar can never apply gets no card and no round trip.
        if let refusal = ApplyEditSnapshot.refusalBeforeSending(op: Self.opString(for: arguments.operation)) {
            return refusal
        }
        if let selection {
            if let element = selection.turn.current {
                if SelectedElementEdit.targets(element, selector: arguments.selector, filePath: arguments.filePath) {
                    return await edit(element, in: selection, arguments: arguments)
                }
            } else if SelectedElementEdit.selectors.contains(arguments.selector.lowercased()) {
                return RewriteBlockReply.confirmation(for: .nothingSelected)
            }
        }
        if arguments.operation == .setStyle {
            return "I can set a style only on the element that the owner has selected. "
                + "Ask them to select it, or use the selector 'selected' if they did. Nothing was changed."
        }
        guard let selector = resolveSelector(arguments.selector) else {
            return "Couldn't identify which element to edit — select one in the preview, or name a simple tag like h1."
        }
        // #1410: the bare-tag fallback path (below) has no `textContent` — and the sidecar
        // locates the target element by searching for its *current* text/attribute value for
        // every op except applyInstruction. Sending that incomplete selector downstream is
        // guaranteed to fail two layers away with a confusing message; refuse clearly up front.
        if contextSelector == nil, Self.requiresCurrentText(arguments.operation) {
            return "I don't know this element's current text, so I can't find it in the page's source. "
                + "Select it in the preview, or tell me its exact current text, and try again."
        }
        let reply: EditReply
        if let reviewer {
            // #2318: the edit waits as a suggestion; it runs only on Use Suggestion, with the
            // owner's text if they edited it. The app snapshots `filePaths` around it for ⌘Z.
            let holder = ReplyHolder()
            let filePath = arguments.filePath
            let op = Self.opString(for: arguments.operation)
            // #2344: the site can apply the edit in another file than the one the model named
            // (e.g. a component). A dry run says which, so that file is snapshotted too.
            // Skipped for an op the sidecar can't preview (#2398).
            let preview: EditReply? = ApplyEditSnapshot.canDryRun(op: op)
                ? await bridge.applyEdit(
                    siteID: siteID, filePath: filePath, selector: selector, op: op,
                    value: .string(arguments.value), dryRun: true)
                : nil
            if let preview, ApplyEditSnapshot.refuses(preview, op: op) {
                // #2358: the site can't apply it, so show no card; tell the model why instead.
                return Self.replyText(for: preview, filePath: filePath)
            }
            let mayNotApply = preview.map { ApplyEditSnapshot.mayNotApply($0, op: op) } ?? false
            if mayNotApply, let preview {
                // #2407: the card only warns, so the reason goes to the Debug pane.
                await LogCenter.shared.append(
                    source: "assistant:\(siteID)", stream: .stderr,
                    text: "Assistant edit check failed (\(preview.reason ?? "?")): \(preview.message ?? "no message"). "
                        + "The suggestion shows with a warning.")
            }
            let snapshotPaths = preview.map { ApplyEditSnapshot.paths(named: filePath, preview: $0) } ?? [filePath]
            let proposal = AssistantProposal(
                kind: .pageEdit(Self.pageChange(for: arguments.operation)),
                text: arguments.value,
                filePaths: snapshotPaths,
                mayNotApply: mayNotApply)
            let outcome = await reviewer(proposal) { [bridge, siteID] chosen in
                let reply = await bridge.applyEdit(
                    siteID: siteID, filePath: filePath, selector: selector, op: op, value: .string(chosen))
                if reply.status == .applied, let landedIn = reply.file, !snapshotPaths.contains(landedIn) {
                    // The dry run didn't name this file, so the ⌘Z step doesn't cover it.
                    // Say so in the Debug pane.
                    await LogCenter.shared.append(
                        source: "assistant:\(siteID)", stream: .stderr,
                        text: "Assistant edit landed in \(landedIn), not \(filePath); it has no Undo step.")
                }
                await holder.set(reply)
                return reply.status == .applied
            }
            switch outcome {
            case .dismissed:
                return "You dismissed this edit, so the page is unchanged. Don't make it again unless you're asked to."
            case .applied, .failed:
                guard let landed = await holder.reply else { return "Edit failed: unknown error." }
                reply = landed
            }
        } else {
            reply = await bridge.applyEdit(
                siteID: siteID,
                filePath: arguments.filePath,
                selector: selector,
                op: Self.opString(for: arguments.operation),
                value: .string(arguments.value)
            )
        }
        return Self.replyText(for: reply, filePath: arguments.filePath)
    }

    /// Changes the selected element through the block editor, after the owner accepts the card.
    private func edit(
        _ element: SelectedElement, in selection: Selection, arguments: GeneratedEditCommand
    ) async -> String {
        guard element.editor == .page else { return SelectedElementReply.inComponentEditor }
        let parse: @Sendable (String) -> SelectedElementEdit?
        let refusal: String
        switch arguments.operation {
        case .replaceText, .applyInstruction, .replaceImageSrc:
            // An instruction can't run here: the writing tool has the model that follows one.
            guard arguments.operation == .replaceText else {
                return "Use rewriteBlock to change the words of the selected element, or setStyle for its look. Nothing was changed."
            }
            parse = { .text($0) }
            refusal = SelectedElementReply.noText
        case .replaceAttr:
            parse = { SelectedElementEdit.attribute(from: $0) }
            refusal = SelectedElementReply.badAttribute
        case .setStyle:
            guard element.isPlainElement else { return SelectedElementReply.componentStyle }
            parse = { SelectedElementEdit.style(from: $0) }
            refusal = SelectedElementReply.badStyle
        }
        guard parse(arguments.value) != nil else { return refusal }
        guard let access = await selection.access() else { return SelectedElementReply.canvasNotOpen }
        let turn = selection.turn
        guard turn.isKnown(element, onPage: await access.element(element.id)) else { return SelectedElementReply.changed }
        if case .attribute(let name, _)? = parse(arguments.value),
           await !access.canSetAttribute(blockId: element.id, name: name) {
            return SelectedElementReply.dynamicAttribute
        }
        if arguments.operation == .setStyle, await !access.canSetAttribute(blockId: element.id, name: "class") {
            return SelectedElementReply.dynamicAttribute
        }
        var kind = AssistantProposal.Kind.pageEdit(Self.pageChange(for: arguments.operation))
        if arguments.operation == .replaceText {
            guard let original = await access.blockText(element.id) else { return SelectedElementReply.noText }
            kind = .blockRewrite(original: original)
        }
        // The block editor takes a new phone number for one that the owner typed, and lets it publish.
        // A number that the model wrote waits for the owner's word (`PublicPhoneNumbers`).
        let current = [element.text ?? ""] + element.attributes.map(\.value)
        PublicPhoneNumbers(sourceDirectory: selection.siteDirectory)
            .noteSuggestion(arguments.value, for: current.joined(separator: "\n"))

        let apply: @Sendable (String) async -> Bool = { chosen in
            // The card can wait a long time, so look at the page again.
            guard let change = parse(chosen), turn.isKnown(element, onPage: await access.element(element.id)) else { return false }
            let landed = switch change {
            case .text(let text): await access.submitRewrite(blockId: element.id, newText: text)
            case .attribute(let name, let value):
                await access.submitAttribute(blockId: element.id, name: name, value: value)
            case .style(let property, let value):
                await access.submitStyle(blockId: element.id, property: property, value: value)
            }
            if landed { turn.didChange(to: await access.element(element.id)) }
            return landed
        }
        guard let reviewer else {
            return await apply(arguments.value) ? SelectedElementReply.applied : SelectedElementReply.failed
        }
        // Text and attributes register their own ⌘Z step in the block editor. A style is two edits of
        // the page's file, so the file's snapshot makes them one step.
        let proposal = AssistantProposal(
            kind: kind, text: arguments.value, filePaths: arguments.operation == .setStyle ? [element.file] : [])
        switch await reviewer(proposal, apply) {
        case .applied: return SelectedElementReply.applied
        case .failed: return SelectedElementReply.failed
        case .dismissed: return SelectedElementReply.dismissed
        }
    }

    /// The model-facing sentence for an edit reply.
    private static func replyText(for reply: EditReply, filePath: String) -> String {
        switch reply.status {
        case .applied:
            return "Applied edit to \(filePath)." + (reply.message.map { " \($0)" } ?? "")
        case .ambiguous:
            return "Edit not applied — the selector matched more than one element. "
                + (reply.message.map { "\($0) " } ?? "")
                + "Select a specific element in the preview and try again."
        case .failed:
            return "Edit failed: \(reply.message ?? "unknown error")."
        case .preview:
            // Only the reviewed path's check is a dry run, and a preview never refuses — so a
            // .preview reply reaching here is unexpected.
            return "Edit not applied (unexpected preview response)."
        }
    }

    // MARK: Selector resolution (hybrid: context first, bare-tag fallback, else nil)

    /// Resolve the structured `ElementInfo` the plugin's `selector.mjs` requires.
    /// 1. Prefer the overlay-resolved context selector.
    /// 2. Else, if the model's selector is a bare tag (`h1`, `p`), build a minimal ElementInfo.
    /// 3. Else, give up — we don't fabricate complex selectors.
    private func resolveSelector(_ raw: String) -> JSONValue? {
        if let contextSelector { return contextSelector }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isBareTag(trimmed) else { return nil }
        // Best-effort convenience only: a bare tag always resolves to the FIRST element of that tag
        // (`nthChild: 1` is synthesized, not parsed). The model cannot target a later occurrence
        // this way — precise targeting comes from `contextSelector` (a real overlay `ElementInfo`).
        return .object([
            "tag": .string(trimmed.lowercased()),
            "classes": .array([]),
            "nthChild": .int(1),
        ])
    }

    /// A bare HTML tag: letters then alphanumerics, nothing else (no combinators, classes, pseudo).
    private static func isBareTag(_ s: String) -> Bool {
        guard let first = s.first, first.isLetter else { return false }
        return s.allSatisfy { $0.isLetter || $0.isNumber }
    }

    /// Ops whose server-side resolver locates the target element by searching for its *current*
    /// text/attribute value (`selector.textContent` — see anglesite-skills' `patcher.mjs`,
    /// `resolveAstro`/`getAttrSearchValue`). `applyInstruction` forwards the raw instruction for
    /// server-side interpretation instead, so it needs no textContent hint.
    private static func requiresCurrentText(_ op: EditOperation) -> Bool {
        switch op {
        case .replaceText, .replaceAttr, .replaceImageSrc: return true
        case .applyInstruction, .setStyle: return false
        }
    }

    /// What the proposal card says the change is (#2318); the app words it (#2330).
    static func pageChange(for op: EditOperation) -> AssistantProposal.Kind.PageChange {
        switch op {
        case .replaceText: return .text
        case .replaceAttr: return .setting
        case .replaceImageSrc: return .image
        case .applyInstruction: return .instruction
        case .setStyle: return .style
        }
    }

    /// Carries the edit reply out of the reviewer's apply closure.
    private actor ReplyHolder {
        var reply: EditReply?
        func set(_ reply: EditReply) { self.reply = reply }
    }

    /// Map the #154 ``EditOperation`` onto the `EditMessage.Op` string vocabulary.
    private static func opString(for op: EditOperation) -> String {
        switch op {
        case .replaceText: return EditMessage.Op.replaceText
        case .replaceAttr: return EditMessage.Op.replaceAttr
        case .replaceImageSrc: return EditMessage.Op.replaceImageSrc
        case .applyInstruction: return EditMessage.Op.applyInstruction
        // Never sent as this op: `call` sends a style through the block editor, or refuses it.
        case .setStyle: return "edit-style"
        }
    }
}
#endif
