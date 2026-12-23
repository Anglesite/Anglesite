# Cloudflare first: the order of providers for every service

**Date:** 2026-12-22
**Status:** current
**Issue:** — (owner decision; related: #1015, #1266, #1249, #2081)

A *provider* is a company that runs a service for the owner's site: hosting, email, analytics,
comments, payments. This record sets which provider Anglesite offers first, and lists every place
where the app, the template or the assistant offers one today.

## Decision

The owner decided on 2026-12-22:

> For Anglesite, Cloudflare should be the preferred provider for any service. The default should be to
> use Cloudflare services, free, then paid; then only offer GitHub or other alternatives as advanced
> options in Settings. (or under a disclosure in dialogs)

In practice:

1. **Free Cloudflare service first.** When a free Cloudflare service does the job, it is the default.
2. **Paid Cloudflare service next.** When only a paid one does the job, it is offered next. The owner
   sees the price, and says yes, before it starts.
3. **Other providers are advanced options.** They are in Settings, or behind a closed disclosure in a
   dialog. The disclosure is open when the site already uses one of them.
4. **Sites that exist keep what they have.** A site that uses another provider keeps it, its settings
   stay visible, and nothing moves it to Cloudflare by itself.
5. **Prices are facts with a date.** A price or a plan limit in the app has a link to Cloudflare's
   page and a comment with the date of the check. A stale price breaks item 2.

The rule is about providers. These are not providers, so it does not change them:

- Things that run on the owner's Mac or inside the site: on-device Apple Intelligence, Pagefind
  search, a `mailto:` link, video and audio files on the site.
- Places that the owner's content goes to or comes from: Bluesky, Mastodon, share buttons, embeds of a
  post that the owner names, website import.
- Apple platform services: iCloud Drive, the Keychain.
- Tools for Anglesite's own development, such as GitHub issues and CI.

## Where providers are offered today

Checked on `main` at `389d6d51` on 2026-12-22. Cloudflare facts are from the pages linked in "Facts".

### Cloudflare is the default already

| # | Service | Where | Cloudflare service | Gap |
|---|---|---|---|---|
| 1 | Site hosting | Publish Site | Workers static assets (free) | None. |
| 2 | Domains and DNS | Buy a Domain, Connect Domain | Registrar, DNS | None. The price shows before the purchase. |
| 3 | Protection | Harden, Onion Routing | Zone settings (free) | None. |
| 4 | Social features (Webmention, WebSub, Microsub and others) | Site Settings ▸ Workers | Workers, D1, KV, R2, Durable Objects, Queues | **The app says that Queues need the Workers Paid plan. They are free since February 2026.** An owner on the free plan stops at that question. |
| 5 | Messages from visitors | Site Settings ▸ Workers ▸ Inbox Capture | Workers, KV, Email Sending to the owner's verified address (free) | None. |
| 6 | AI answers in site search | AI Search | AI Search | **The sheet says "Free during open beta". The beta is over, and Cloudflare charges since 1 December 2026.** |
| 7 | Editing for teams | EmDash sites | Workers, D1, R2 | None. |
| 8 | A/B tests | Experiments | Workers, D1 | None. |

### Cloudflare has the service, but another provider comes first or beside it

| # | Service | Where | Today | Cloudflare service | Gap |
|---|---|---|---|---|---|
| 9 | Site hosting, other host | Site Settings ▸ Website ▸ Publishing | Cloudflare is the default. GitHub Pages is beside it in the same menu. | Workers static assets (free) | Put GitHub Pages under a disclosure. |
| 10 | Visitor analytics | Site Settings ▸ Analytics | A Cloudflare switch, and a box for another provider's code beside it | Web Analytics (free) | Put the box under a disclosure. |
| 11 | Visitor analytics | Add Integration ▸ Analytics | Plausible, Fathom, Google Analytics 4. No Cloudflare. | Web Analytics (free) | Point to Site Settings ▸ Analytics first. |
| 12 | Contact form | Add Integration ▸ Contact Form | Formspree, or an email link | The site's own Worker at `/inbox` (free, see 5) | Add a form that posts to `/inbox`, as the default. |
| 13 | Receiving webmentions | Add Integration ▸ IndieWeb | A field for a `webmention.io` account | The site's own Worker (free, see 4) | Make the field an advanced option. |
| 14 | A copy of the site's files | Publish to GitHub, Back Up | GitHub | Artifacts (free up to 100 MB) | In work in #1266 (#2649, #2652). Not part of this record's PRs. |
| 15 | Email at the site's domain | Set Up Business Email | iCloud+, Apple Business or Fastmail, then Google, Proton, Zoho | Email Routing (free): forwards to a mailbox that the owner has. **Cloudflare sells no mailbox.** | Offer forwarding first. See choice A. |
| 16 | Newsletter | Add Integration ▸ Newsletter | Buttondown, Mailchimp, beehiiv, Kit | Email Sending: **in beta**, and needs Workers Paid to write to subscribers | None for now. See choice B. |
| 17 | AI model that is not on the Mac | Settings ▸ Assistant ▸ External LLM Endpoint | Empty fields with OpenAI as the example | Workers AI (free up to 10,000 neurons a day) | Offer Workers AI first. See choice C. |

### Cloudflare has no such service

| # | Service | Where | Today | Gap |
|---|---|---|---|---|
| 18 | Comments | Add Integration ▸ Comments | giscus, which keeps comments on GitHub | Offer webmentions first. See choice D. |
| 19 | Booking | Add Integration ▸ Booking | Cal.com, Calendly | None for now. See choice E. |
| 20 | Donations | Add Integration ▸ Donations | Stripe, Liberapay, GitHub Sponsors | None for now. See choice E. |
| 21 | Selling | Add a Store, and five integrations | Stripe, Polar, Lemon Squeezy, Paddle, Snipcart, Shopify | None for now. See choice E. #1249 follows Cloudflare's Monetization Gateway. |
| 22 | Podcast player | Add Integration ▸ Podcast | Spotify, Transistor.fm | None for now. See choice E. |

The chat assistant and Siri use the same integration list, so they follow it.

## The five choices

These places had more than one good answer. The owner decided them on 2026-12-22 with "Use all five",
in answer to the five proposals below.

- **A. Business email: free forwarding first.** Email Routing gives an address such as
  `hello@example.com` for free, but it only forwards. A reply goes out from the owner's own address, for
  example at Gmail. Set Up Business Email offers forwarding first, says in one line what it cannot do,
  and puts the mailbox providers under "I want a separate mailbox".
- **B. Newsletter: keep today's providers for now.** Email Sending is in beta, and it can write to
  subscribers only on Workers Paid: $5 a month, with 3,000 emails a month, then $0.35 for each 1,000.
  Cloudflare also [describes it](https://developers.cloudflare.com/email-service/) as a service for
  *transactional* email: "account emails, order confirmations, and alerts". Before anyone builds a
  newsletter on it, check that Cloudflare allows newsletters there. Anglesite would also have to keep
  the list of subscribers, the double opt-in and the unsubscribe link itself.
- **C. AI model that is not on the Mac: Workers AI first.** On-device Apple Intelligence stays the
  default. Workers AI is the first model that is not on the Mac, and other endpoints go under a
  disclosure. It needs one more permission in Anglesite's Cloudflare sign-in. The owner has chosen the
  product, not yet that permission: the PR that needs it names the scope and asks.
- **D. Comments: webmentions first.** Cloudflare has the parts (Workers, D1, Turnstile) but no product.
  Webmentions, which run on the site's own Worker, are the default way to get replies. giscus is an
  advanced option. Anglesite does not build a comment system now.
- **E. Booking, donations, selling, podcasts: no change.** Cloudflare has nothing that fits yet, so
  these providers stay as they are, not under a disclosure. Look again when Cloudflare starts a service
  that does the job.

## Facts

From Cloudflare's documentation, read on 2026-12-22.

| Service | Price and limits | Source |
|---|---|---|
| Workers Paid | From $5 a month for each account | [Pricing](https://developers.cloudflare.com/workers/platform/pricing/) |
| Queues | On Workers Free since 4 February 2026: 10,000 operations a day, messages kept for 24 hours | [Changelog](https://developers.cloudflare.com/changelog/post/2026-02-04-queues-free-plan/), [pricing](https://developers.cloudflare.com/queues/platform/pricing/) |
| Web Analytics | Free. No limit on sites that Cloudflare proxies, 10 on other sites | [Limits](https://developers.cloudflare.com/web-analytics/limits/) |
| Turnstile | Free: 20 widgets, no limit on checks | [Plans](https://developers.cloudflare.com/turnstile/plans/) |
| Email Routing | Free, no limit on incoming mail. It forwards to a verified address. | [Pricing](https://developers.cloudflare.com/email-service/platform/pricing/), [replies](https://developers.cloudflare.com/email-service/reference/postmaster/#replies-from-forwarded-destination-mailboxes) |
| Email Sending | Beta. Free to verified addresses in the account. To anyone else: Workers Paid, 3,000 emails a month, then $0.35 for each 1,000 | [Overview](https://developers.cloudflare.com/email-service/), [pricing](https://developers.cloudflare.com/email-service/platform/pricing/) |
| AI Search | Billed since 1 December 2026. Each month includes 1,000 semantic and 1,000 full-text queries, 5 million ingestion tokens and 10 GB. Then $0.75 for each 1,000 semantic or hybrid queries, $0.75 for each million tokens and $2.00 for each GB | [Limits and pricing](https://developers.cloudflare.com/ai-search/platform/limits-pricing/) |
| Workers AI | 10,000 neurons a day free. More needs Workers Paid: $0.011 for each 1,000 | [Pricing](https://developers.cloudflare.com/workers-ai/platform/pricing/) |

## Consequences

- One PR each, in this order: free Queues (4), the AI Search price (6), the two disclosures in Site
  Settings (9, 10), and the integration list with the contact form (11, 12, 13).
- Then the choices, one PR each: comments (D) with the integration list, business email (A), and
  Workers AI (C). The newsletter (B) waits until Email Sending is out of beta and allows newsletters.
- A new integration or setting that names a provider says in its PR which Cloudflare service was
  considered, and why it is or is not the default.
