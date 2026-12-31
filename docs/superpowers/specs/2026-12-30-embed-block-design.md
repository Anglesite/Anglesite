# Embed block for live services — design

**Date:** 2026-12-30
**Status:** current
**Issue:** [#2944](https://github.com/Anglesite/Anglesite/issues/2944)
**Related:** [Privacy-preserving embeds](2026-07-25-privacy-preserving-embeds-design.md),
[CSP headers](2026-06-22-csp-headers-enforcement-design.md),
[ADR-0008, no third-party JavaScript](https://github.com/Anglesite/anglesite-skills/blob/main/docs/decisions/0008-no-third-party-javascript.md)

## 1. Why a second kind of embed

An embed card is a saved copy of a post or a video, and it makes no request to the platform. That stays
the way to show a post or a video. A saved copy of an event calendar, a map or a route is wrong after a
week, so those need the service itself.

| | Embed card | Embed block |
|---|---|---|
| For | A post, a video | A calendar, a map, another live service |
| What is on the page | Text and pictures from the owner's site | The service, in a frame |
| Request to the other company | Never | When the visitor scrolls to it, or presses a button |
| Permission | None needed | The owner allows each service once |
| Third-party code on the page | None | None. It runs in the frame only |

## 2. Decisions

- **A key of its own.** `FRAME_ALLOW` in `.site-config` holds the allowed hosts, and they go to
  `frame-src` only. `SCRIPT_ALLOW` opens five directives, `script-src` among them, which a frame doesn't
  need.
- **The app asks first.** The owner answers a question about their visitors, not about a policy. "Use a
  Link Instead" is always an answer, because the block without a permission is a link.
- **Only the address is kept.** An embed code's sizes, styles, event handlers and permissions never reach
  the page. A code with a script and no frame is refused, with the reason.
- **No frame in the published HTML.** A small first-party script makes it when the block comes into view.
  `loading="lazy"` isn't enough: browsers start such a frame long before it is in view.
- **The visitor's choice.** The block waits for a button when the owner chose that, when the consent
  banner's Embeds category isn't allowed, or when the browser sends Global Privacy Control. The banner's
  `geo` policy counts as allowed, but not against Global Privacy Control: only the visitor's own answer does.
- **A sandbox.** `allow-scripts allow-same-origin allow-forms allow-popups
  allow-popups-to-escape-sandbox`. The first two are safe together only for another origin, so the site's
  own host is refused. No navigation of the visitor's tab, no downloads, no alerts.
- **A link is a choice of the block.** The permission is for a whole service, and one of its pages can
  refuse frames while another doesn't. So the app writes `load="link"` on the block that must stay a link.
- **What the owner pasted outlives the inspector.** The check and the question belong to the canvas, by
  block, so they are still there after the owner selected another block. The newest paste wins.
- **The link always stays.** A page can't find out that another site's frame is empty.

## 3. Parts

| Part | Job |
|---|---|
| `src/components/Embed.astro` | The block: the box, the link, the notices in the edit preview |
| `src/lib/embed-frame.ts` | Which hosts and addresses count; shared by the block and `scripts/csp.ts` |
| `src/lib/embed-frame-enhance.ts` | Makes the frame |
| `EmbedAddress` (AnglesiteCore) | Reads what the owner pasted. The same rules as `embed-frame.ts` |
| `EmbedFrameCheck` (AnglesiteCore) | Asks the service whether other sites may show the page |
| `WYSIWYGInspectorModel` (app) | The question, the permission and its commit |

A site from before this block gets it when it opens: `BlockManifestSync` adds the block, and the other
template files are the app's own.

## 4. Limits

- A service can change its mind about frames after the owner pasted the address. The link is then what
  works.
- A browser checks `frame-src` for each step of a redirect. The app follows one when the owner pastes the
  address, and keeps the address at its end. A service that starts to use another host later needs a new
  paste.
- A permission stays when the last block of a service goes. It lets no code run, and "Stop Allowing…" in
  any block of that service removes it.
- Posts in Markdown can't hold a block, so this one is for pages.
