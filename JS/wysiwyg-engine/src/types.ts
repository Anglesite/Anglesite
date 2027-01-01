// The ops protocol (spec: docs/superpowers/specs/2026-08-03-modern-wysiwyg-editor-design.md §3.2).
// This file has no runtime logic beyond the ROOT_PARENT_ID sentinel — it is the shared vocabulary
// every other module in this package (and, eventually, every host) speaks.

export type BlockId = string;

export type PropValue = string | number | boolean | null | { [key: string]: PropValue } | PropValue[];

/** The inline elements that a text can have, by their tags. Each has no attributes, but `bdo-ltr` and
 *  `bdo-rtl`, which are `<bdo>` with that direction. */
export type FormatKind =
  | "bdi" | "bdo-ltr" | "bdo-rtl" | "ins" | "del" | "strong" | "b" | "em" | "i" | "u" | "s" | "mark" | "small" | "q" | "cite" | "dfn" | "abbr"
  | "code" | "kbd" | "samp" | "var" | "sup" | "sub";

/** The inline elements with a value of their own, which the host asks for. */
export type ValueKind = "time" | "ruby";

export interface RichTextRun {
  /** `"break"` is a line break inside the block (`<br>`); its `text` is `"\n"`. `"wbr"` is a place where a
   *  long word can break; its `text` is a zero-width space, which is the same thing as a character.
   *  `"math"` is a formula; its `text` is the character that stands for an object in a text. */
  kind: "text" | "link" | "break" | "wbr" | "math" | ValueKind | FormatKind;
  text: string;
  /** The date and time of a `"time"` in the form that computers read, empty where it has none, or the
   *  reading of a `"ruby"`, which isn't part of its `text`. Of a `"math"`, the whole `<math>` element, as
   *  the page's file has it. */
  value?: string;
  /** Only for a `"ruby"`: `"pair"` when its text and reading are in the same `<ruby>` as those of the run
   *  before it, as with a reading for each character. `"ruby"` when it is a new `<ruby>` right after one
   *  with the same reading, which a list of runs doesn't show. */
  start?: "pair" | "ruby";
  /** Only for a `"ruby"`: the two `<rp>` around its reading, for a reader that can't show it over the text. */
  brackets?: [string, string];
  /** Only meaningful when kind === "link". */
  href?: string;
  children?: RichTextRun[];
}

/** Reply to a writing-help request (#1227 PR 2) — mirrors Swift's `WritingHelpOutcome`.
 *  `notice` (#1965) is the host's model-tier badge ("runs on the on-device model…"), present
 *  only when the feature ran on a smaller model than it was designed for; the toolbar shows it
 *  under the preview so the degradation is labeled, never silent. */
export type WritingHelpReply =
  | { status: "rewritten"; text: string; notice?: string }
  | { status: "unavailable"; message: string };

export type BlockKind =
  | "astro"
  | "custom-element"
  | "text"
  /** A plain HTML element with no block-manifest registration — a wrapper/container node that's
   *  still a valid insertBlock/moveBlock target even though it's not itself a theme-authored
   *  block. Mirrors Swift's `BlockKind.element` (WYSIWYGOps.swift, added for #1222). */
  | "element"
  /** The page's synthetic fragment root, or any nested fragment. Never itself editable, but
   *  still addressable as a `parentId`. Mirrors Swift's `BlockKind.fragment`. */
  | "fragment";

export interface BlockNode {
  id: BlockId;
  kind: BlockKind;
  /** Manifest component name (e.g. "Testimonial"), or a tag/role name for "text" blocks. */
  componentName: string;
  props: Record<string, PropValue>;
  /** Slot name -> ordered child block IDs. Empty for leaf/text blocks. */
  slots: Record<string, BlockId[]>;
  /** [start, end) byte offsets into the source file this block was parsed from. */
  sourceSpan: [number, number];
  /** Present only on "text" blocks — the rich-text runs `editText` operates on. */
  richText?: RichTextRun[];
  /** The `blocks.manifest.json` entry's owner-facing `name` (e.g. "H-Card"), when this node
   *  resolved to one. `undefined` for a plain element/component the manifest doesn't know about.
   *  Mirrors Swift's `BlockNode.manifestName` (WYSIWYGOps.swift, #1602 item 3). */
  manifestName?: string;
  /** Where the node starts in the page source, 1-based. Paired with Astro's dev-only
   *  `data-astro-source-loc` to find the block's element on the live preview (#2239).
   *  Mirrors Swift's `BlockNode.sourceLoc`. */
  sourceLoc?: SourceLoc;
  /** Project-relative `.astro` file a manifest component is defined in (e.g.
   *  `src/components/Hero.astro`) — what its rendered elements name in `data-astro-source-file`.
   *  Mirrors Swift's `BlockNode.componentPath`. */
  componentPath?: string;
  /** `true` on an element whose text can't be edited in place, because it also holds content a
   *  text edit would lose (a component, a live value, …). Return on it explains why, in place of
   *  starting an edit (#2393). Mirrors Swift's `BlockNode.textLocked`. */
  textLocked?: boolean;
  /** The source of a `<math>` that isn't in a text, which the host's Equation sheet changes. Mirrors
   *  Swift's `BlockNode.math`. */
  math?: string;
  /** `true` when the source has an HTML comment between this block and the one before it, which
   *  joining the two would delete (#2831). Mirrors Swift's `BlockNode.commentBefore`. */
  commentBefore?: boolean;
  /** `true` when the source has an HTML comment beside this block's children. A list that has one
   *  can't go with its last item. Mirrors Swift's `BlockNode.commentInside`. */
  commentInside?: boolean;
}

/** A block that `replaceBlocks` puts on the page (#2831). */
export interface NewBlock extends BlockNode {
  /** Copies the attributes of this replaced block, so that both halves of a split paragraph keep
   *  its class. Without it the new block gets `props`. */
  attrsFrom?: BlockId;
  /** This is one of the replaced blocks (`id`), put back as it is, with everything inside it. */
  existing?: boolean;
  /** New blocks inside this one, such as the first item of a list. */
  children?: NewBlock[];
}

/** A new block that has no id yet, as the host's list of blocks describes it. */
export type BlockSpec = Omit<NewBlock, "id" | "attrsFrom" | "existing" | "children"> & { children?: BlockSpec[] };

/** A 1-based line/column position in a source file. */
export interface SourceLoc {
  line: number;
  column: number;
}

/** Sentinel parent for blocks that live at the page root rather than inside another block's slot. */
export const ROOT_PARENT_ID = "__root__" as const;
export type ParentRef = BlockId | typeof ROOT_PARENT_ID;

export interface BlockModel {
  /** Project-relative path of the page this model describes. */
  path: string;
  /** Content hash of the page's current source — the staleness signal (spec §3.2, §9). */
  version: string;
  rootIds: BlockId[];
  blocks: Record<BlockId, BlockNode>;
}

// Engine -> host semantic ops (spec §3.2). Every variant here MUST have a matching case in
// ops.ts's invertOp — that is the protocol's "no op ships without its inverse" guarantee.
export type Op =
  | {
      kind: "insertBlock";
      parentId: ParentRef;
      slot: string;
      index: number;
      newId: BlockId;
      block: Omit<BlockNode, "id">;
    }
  | {
      kind: "deleteBlock";
      parentId: ParentRef;
      slot: string;
      index: number;
      blockId: BlockId;
      block: BlockNode;
    }
  | {
      kind: "moveBlock";
      blockId: BlockId;
      fromParentId: ParentRef;
      fromSlot: string;
      fromIndex: number;
      toParentId: ParentRef;
      toSlot: string;
      /** Interpreted against the destination slot AFTER `blockId` has been removed from `fromIndex`
       *  — a same-slot move whose pre-removal target index is `n` submits `n - 1` when moving down. */
      toIndex: number;
    }
  | {
      /** Replaces siblings that follow each other with other blocks, in one edit (#2831). Each list
       *  has at least one block. An id in both lists is the same block, changed; an id the engine
       *  made up for a new block lasts until the host answers. */
      kind: "replaceBlocks";
      parentId: ParentRef;
      slot: string;
      removed: BlockNode[];
      inserted: NewBlock[];
    }
  | {
      kind: "setProp";
      blockId: BlockId;
      propName: string;
      value: PropValue;
      previousValue: PropValue;
    }
  | {
      kind: "editText";
      blockId: BlockId;
      runs: RichTextRun[];
      previousRuns: RichTextRun[];
    }
  | {
      kind: "setDesignToken";
      tokenName: string;
      value: string;
      previousValue: string;
    };

export interface OpEnvelope {
  id: string;
  /** The model version (content hash) this op was computed against — spec §9. */
  targetVersion: string;
  op: Op;
}

/** `set-aside`: the edit couldn't be saved because the same file also changed in another app
 *  (#2251). The host kept a copy, put the page back to its saved version, and sends that model. */
export type OpRejectionReason = "version-mismatch" | "invalid-target" | "host-error" | "set-aside";

export type OpResult =
  | { status: "applied"; model: BlockModel }
  | {
      status: "rejected";
      reason: OpRejectionReason;
      message?: string;
      /** Sent by the host on version-mismatch so the engine can replay against current state. */
      freshModel?: BlockModel;
    };

/** Host -> engine seam (spec §3.2/§3.3). A real host adapts this to the sidecar's MCP transport;
 *  FixtureHost (src/testing/fixture-host.ts) adapts it to an in-memory model for tests. */
export interface HostTransport {
  sendOp(envelope: OpEnvelope): Promise<OpResult>;
  /** Host-initiated model push — a re-render notification, e.g. after an outside hand edit. */
  onModelUpdate(listener: (model: BlockModel) => void): () => void;
}

// `EngineEvent` deliberately does NOT live here. It composes op-queue.ts's `AppliedEvent`/
// `RejectedEvent` rather than restating their shape, and op-queue.ts imports this file — so it is
// declared in engine.ts (which already depends on both) and re-exported from src/index.ts.
