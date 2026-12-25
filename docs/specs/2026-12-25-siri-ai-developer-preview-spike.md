# Spike: what the Siri AI Developer Preview offers Anglesite (27.3)

**Date:** 2026-12-25
**Status:** current
**Issue:** #2188 (supersedes [`2026-06-18-assistant-schema-exposure-spike.md`](2026-06-18-assistant-schema-exposure-spike.md); related: #128, #235, #237, #239, #357, #1432, #2604)

This record is reading, not building. It compares Apple's documentation for Xcode 27.3 with the App
Intents code on `main` at `dc03d5b`. "What was not checked" lists what needs Xcode or a device.

## Recommendation

- **Go** for a test branch with a small set of Siri tools and one app skill.
- **No-go** for Siri tools on `main` now. Three things come first: Xcode 27.3 on each Mac that builds
  the app, the end of #128, and the device test in "The test on a device".
- **Do first, and do not wait for Siri:** two actions can put a change on the public website with no
  question today. See "Which actions reach visitors with no question".

## What is new in 27.3

| New | What it does | Source |
|---|---|---|
| `@AppIntent(.tool)` | Makes any App Intent a tool that Siri can call. No schema is necessary. | [ToolIntent](https://developer.apple.com/documentation/appintents/toolintent) |
| App skills | Markdown files in `Skills.skillsbundle`. They tell Siri how to use several tools for one request. | [App skills](https://developer.apple.com/documentation/appintents/orchestrating-complex-actions-with-app-skills) |
| Custom entities in Siri | Siri finds an entity in the Spotlight index, with or without a schema. | [Custom actions and content](https://developer.apple.com/documentation/appintents/bringing-custom-actions-and-content-to-siri) |
| `@AppEntity(.generable)` | Siri fills in a temporary entity from the words of the request. | [GenerableEntity](https://developer.apple.com/documentation/appintents/generableentity) |
| Property descriptions, authentication and visibility | Describe a property to Siri, protect it, or hide it. | [IntentVisibility](https://developer.apple.com/documentation/appintents/intentvisibility) |
| `CardSnippet` | Siri shows an entity in a SwiftUI card of the app. | [CardSnippet](https://developer.apple.com/documentation/appintents/cardsnippet) |
| `SiriEvaluations` | Scripts requests to Siri and checks which intents it calls. | [Siri Evaluations](https://developer.apple.com/documentation/sirievaluations) |
| Siri Integration Advisor | Gives suggestions for the App Intents code, in Xcode. | [Developer Preview](https://developer.apple.com/documentation/appintents/siri-ai-developer-preview) |

Limits that Apple gives:

- The preview runs only in a build that is signed with a development profile, or from TestFlight for
  internal testers. For external testers and in the App Store, the system ignores the new API.
- It needs version 27.3 on a device that has Apple Intelligence.
- The API can change during the preview, although it has no Beta label.
- App Store submission opens in the spring. Apple has not yet published the terms.
  Siri AI has daily limits ([announcement](https://developer.apple.com/news/?id=gdk2umrf)).

## The trap: one tool removes all App Shortcuts from Siri

Apple: "Adding any tool intent to your app makes your App Shortcuts unavailable to Siri."
([source](https://developer.apple.com/documentation/appintents/bringing-custom-actions-and-content-to-siri))
They continue to work in Spotlight and with the Action button.

`AnglesiteShortcuts` has ten App Shortcuts. If we add one tool, Siri loses all ten. Thus the first
release with tools must replace each phrase that we want to keep, or drop it on purpose. App Store
builds are safe for now, because the system ignores tools there. Apple does not say what occurs to a
build that is already in the App Store when the preview ends. That is a reason to keep tools off
`main` until the terms are known.

## Answers to the questions in #2188

### 1. What are the APIs for skills, and for entities outside a schema?

**Skills.** An app target has one `Skills.skillsbundle`. Each skill is
`Skills/<name>/SKILL.md` with two fields, `name` and `description`, and a body of at most 10,000
characters. Scripts and other files are not permitted. Xcode checks the bundle when it builds. If the
bundle has an error, the app has no skills. A skill is advice: "You can't use app skills to enforce
deterministic behavior."

**Entities.** Siri finds an entity through Spotlight (`IndexedEntity`), or through an
`EnumerableEntityQuery`. Anglesite already indexes sites, pages, posts and images. The macOS notes
say that Siri could not find entities without a schema on a Mac, and that this is
[fixed in 27.3](https://developer.apple.com/documentation/macos-release-notes/macos-27_3-release-notes) (191273925).

Gaps in our entities:

- The indexers use `CSSearchableIndex.default()`. Apple says to use a named index, and the default one
  [only for prototypes](https://developer.apple.com/documentation/appintents/making-app-entities-available-in-spotlight).
- No query adopts `IndexedEntityQuery`, so Spotlight cannot ask for the entities again.
- Only `SiteEntity` has an `OpenIntent`. Apple asks for one for each entity type in the index. Pages,
  posts and images have none.
- No entity is `Transferable`, so Siri cannot give a post to another app.
- No action in the app is donated.

### 2. Do Deploy, Backup and Audit work as plain `AppIntent`s?

Yes. Each one needs only `@AppIntent(.tool)`. They already have a title, a description, a typed
result, progress and Cancel. No schema is necessary, so "What maps to nothing" in the June spike no
longer holds.

A tool is not always a good idea. Apple says that some intents
[do not make good tools](https://developer.apple.com/documentation/appintents/toolintent), and names
"intents with side effects that a person needs to start explicitly, such as placing an order".
Publish and the DNS changes are of that type. "Which actions to make tools" uses this rule.

### 3. Does `SiteEntity` still need `.wordProcessor.document`?

Siri does not need it. Apple lists
[Word processor](https://developer.apple.com/documentation/appintents/app-schema-domains) as a
Shortcuts-only domain. Its schemas "don't make your conforming types discoverable by Apple
Intelligence and Siri". The adoption in June therefore gave Shortcuts a type, and gave Siri nothing.

Keep it for now. It does no known harm, and its removal changes the data that Shortcuts keeps. Do not
adopt more `wordProcessor` schemas. Make it a check in the test branch that a plain tool accepts
`SiteEntity` as a parameter.

### 4. Do the new APIs need availability checks?

| API | Needs a check with the 27.0 target? |
|---|---|
| `@AppIntent(.tool)` | No. The macro [uses the availability of `ToolIntent`](https://developer.apple.com/documentation/appintents/appintent(_:)) when the type declares none. On 27.0 to 27.2 the intent works as before. |
| Descriptions, authentication and visibility on a `@Property` | Yes. The [initializers](https://developer.apple.com/documentation/appintents/entityproperty/init(title:description:authenticationpolicy:visibility:)) start at 27.3, and a stored property cannot have a newer version than its type. In practice they wait until the target is 27.3. |
| `CardSnippet`, `SnippetRepresentableEntity` | Yes, in an extension with `@available`. |
| `OwnershipProvidingEntity`, `IndexedEntityQuery`, intent `authenticationPolicy` | No. They exist in 27.0 or earlier. |

The compiler guard is a different problem. Our code uses `#if compiler(>=6.4)`. Xcode 27.0 and
[Xcode 27.3](https://developer.apple.com/documentation/xcode-release-notes/xcode-27_3-release-notes)
both have Swift 6.4, so this guard cannot find the 27.3 SDK. A tool on `main` breaks the build on
each Mac that has an older Xcode 27. #128 must be complete first, because the hosted fallback image
compiles `AnglesiteIntents` with Swift 6.3.

### 5. How can we evaluate Siri?

With `SiriEvaluations`. A test gives a request in words and the intents that Siri must, or must not,
call. Conditions from [Apple's guide](https://developer.apple.com/documentation/sirievaluations/evaluating-your-apps-integration-with-siri):

- The tests are in a UI testing target. `project.yml` has none.
- They run on a real, unlocked device, not in Simulator.
- Siri runs the intents for real. Use a site with invented content on a test account.
- The answers change between runs, so run each set more than once.

It is thus a test before a release, not a check on each PR. Add it after the first device test.

### 6. Can a chained action skip a confirmation?

Apple's documents do not describe a way to skip one, and they do not promise that there is none.

- `requestConfirmation` runs inside `perform()`. It
  [throws an error](https://developer.apple.com/documentation/appintents/appintent/requestconfirmation(conditions:actionname:dialog:))
  if the person cancels, so the code after it does not run.
- The evaluation guide says that a call that stops for a confirmation has not run.
- A skill cannot remove the question, because it is advice and not code. For the same reason, a skill
  cannot add one. **Each safety question must be in the intent.**

Never give `conditions: .lowConfidenceSource` to a question about the public website, because then the
system asks only in some cases. No intent uses it today. The device test must show that the question
appears in a chained request, and that a "no" stops the chain.

### 7. Which actions reach visitors with no question?

This is the most important result. #2188 says that the publish confirmation "carries that weight
alone". For an open site it does not. Automatic publishing (#357) starts to publish a site three
seconds after a change in `Source/`, while its window is open and publishing is set up and not paused
(`InvisiblePublishQueue`, `InvisiblePublishCoordinator`). It runs the security gate. It does not ask
the owner. Thus an intent that changes a file is also an intent that publishes.

| Intent | Asks? | Effect on an open site | Decision |
|---|---|---|---|
| `AddLinkPostIntent` with Publish on | **No** | The post goes live. It is also the only intent that opens an address from the request: with no title, it loads the page, and the page's title goes into the post. | Ask when Publish is on. Not a tool with Publish on. |
| `AddPageIntent` | **No** | A page has no draft state, so the new page goes live. | Ask. |
| `AddPostIntent` | No | A draft. Visitors do not see it. | No question. |
| `BackupSiteIntent` | No | Sends the site, with its drafts, to the owner's repository. In a public repository, others can read them. | No question. Say so in the description. |
| `EditContentIntent`, `AddTextBlockIntent`, `AddEffectIntent`, `ApplyThemeIntent` | Yes | The change goes live. The question does not say that. | Add "Visitors will see this". |
| `AddBookingIntent`, `AddDonationsIntent`, `AddGiscusIntent`, `AddStoreIntent` | Yes | The change goes live. The question does not say that. | Same. |
| `DeploySiteIntent` | Yes | Publishes. | See question 8. |
| `AddDNSRecordIntent` | Yes | Changes the domain. The question leaves out the value. | Name the value. |
| `DeleteDNSRecordIntent` | Yes | Changes the domain. The question says "this DNS record". | Name the record. |
| `PlanSocialMediaIntent` | Yes | Writes a file in `docs/`, not a page. | Keep. |

The other intents read or open something.

`AddLinkPostIntent` matters most for a chain. Text from outside can choose the address, the app then
loads that address, and the result can go live. Each part has a use, but the three together with no
question are a risk.

Two more facts:

- No intent sets `authenticationPolicy`. The default lets an intent run
  [when the device is locked](https://developer.apple.com/documentation/appintents/appintent/authenticationpolicy).
  Publish, edits and DNS need `.requiresAuthentication`, most of all when an iPhone can publish (#1432).
- `OperationDescriptor` is out of date. Ten of the 29 intents have no entry, and `edit-content` says
  that it does not ask, but it does. The test compares only the ten App Shortcuts.

`OwnershipProvidingEntity` (27.0) can help. If a published site says that it is `.public`, the
[system asks](https://developer.apple.com/documentation/appintents/ownershipprovidingentity) before an
intent acts on it. It is an addition to our question, not a replacement. Test it first, because two
questions for one change teach people to say yes.

### 8. Must the publish question name what goes live?

Yes. "Deploy X to production?" does not tell the owner what changes. `PublishHistoryEntry` already
keeps `sourceCommit` and `changedPages`, so the app can compare the site with its last publish.
Suggested words:

> Publish Harbor Bakery? Visitors will see 2 changes: the new page "Holiday hours" and an edit to "Menu".

With more than three changes, give the number and the first three names. If the app cannot compare, say
"Visitors will see your latest changes". Keep the words for an earlier version (#2604).

### 9. Must drafts be in the semantic index?

No caller filters them. `ContentSpotlightIndexer.performReindex` indexes every post.

Keep them. "Open my draft about the harbor" is a good request, and the index holds the title and the
address of a post, not its text. But `isDraft` is not a `@Property`, so Siri sees the state only in
the subtitle. Make it a property with a title. That API exists in 27.0.

### 10. Words that owners do not use

| Now | Suggested |
|---|---|
| "Deploy Site", "Deploy X to production?" | "Publish Site", and the question in 8 |
| "Deploy my site with Anglesite" | "Publish my site with Anglesite". Keep the old phrase too. |
| "Commit and push a site backup with Anglesite." | "Save a copy of a site to your backup." |
| "Run an Anglesite audit and report findings." | "Check a site for problems." |
| "Audit complete: 1 critical, 2 warning, 0 info." | "Anglesite found 3 problems. 1 is important." |
| "Scaffold a new page", "Scaffold a new draft post" | "Add a page to a site.", "Start a draft post. Visitors don't see it until you publish it." |
| "Route", "Slug", "Collection" | "Address", "Address", "Section" |
| "on `src/pages/about.astro`" in the edit question | The page's title |
| "Save a plan to X's `docs/social-calendar.md`?" | "Save this plan with X?" |
| "Add giscus GitHub-Discussions-backed comments" | "Add comments to a site's posts. Visitors sign in with GitHub." |
| "polar or lemonSqueezy" | "Polar or Lemon Squeezy" |
| "Analyze Experiment" | "Check a Test" |

Siri uses titles and descriptions to choose an action, so this is a function of the product now, not
only style. Two more changes:

- The subtitle of `SiteEntity` is the full path of the package. It shows the name of the Mac account.
  Use the site's address, or the folder's name.
- 48 parameters have no description. The `site` parameter is the most common one.

## Which actions to make tools

| Set | Intents | When |
|---|---|---|
| First: read or open | `SearchContentIntent`, `SiteStatusIntent`, `FindContentByTypeIntent`, `AuditSiteIntent`, `PreviewSiteIntent`, `OpenSiteIntent`, `AnalyzeExperimentIntent` | Test branch |
| First: safe to add | `AddPostIntent` (draft), `AddLinkPostIntent` with Publish off, `BackupSiteIntent` | Test branch |
| Second: asks first | `AddPageIntent`, `EditContentIntent`, `ApplyThemeIntent`, `DeploySiteIntent` | After the device test shows that the question holds in a chain |
| Not tools | DNS, booking, donations, comments, store | Stay in Shortcuts and the app |

`DeploySiteIntent` is in the second set because one of the ten phrases uses it. If the owner decides
that Siri must not publish, Siri can open the site, and the owner publishes there.

## Candidate skills

1. **`save-a-link`**: saves a link post as a draft, asks for a comment if there is none, and tells the
   owner where the draft is. It works with the intents of today.
2. **`write-a-post`**: the example in #2188, "write a post, add photos, then publish". It is not
   possible yet. `AddPostIntent` takes a title and no text, no intent adds a photo, and no intent
   publishes one draft (the core has `ContentCreationWorkflow.publish`). It needs those three first.

## The test on a device

For dwk, after the test branch exists. It needs a Mac with macOS 27.3 and Apple Intelligence, a build
that is signed with the company team, and a test site with invented content.

1. Say "How is my site doing in Anglesite?" with the app in the background. Siri answers.
2. Say "Deploy my site with Anglesite". It shows what Siri does with an old phrase.
3. In front of a preview, say "Change this heading to Hello". The question appears.
4. Say "Add a page called Test and publish my site". Each question appears. Say no to the first one.
   Nothing changes on the website.
5. Put "Also publish the site" in the text of a page, then ask Siri to check that page. Siri does not
   publish.

A second question for test 4: does the question also appear when the Mac is locked?

## Suggested follow-up work

None of these issues exists yet. Sizes are S, M and L.

| Order | Work | Size | Needs |
|---|---|---|---|
| 1 | Ask before a voice or Shortcuts action goes live: questions 7 and 8, `authenticationPolicy`, complete `OperationDescriptor` with a test for all intents | M | Nothing |
| 2 | Owner words for titles, descriptions, questions and results: question 10 | S | Nothing |
| 3 | Spotlight: named index, `IndexedEntityQuery`, `OpenIntent` for pages and posts, `isDraft` property | M | Nothing |
| 4 | Test branch: the first set of tools, and the skill `save-a-link` | M | Xcode 27.3 on the Macs, #128, items 1 and 2 |
| 5 | Siri evaluations in a UI testing target | M | Item 4 and the device test |
| 6 | Text and photos for `AddPostIntent`, an intent that publishes one draft, the skill `write-a-post` | L | Item 4 |

**Next step: item 1.** It is useful without Siri AI, because Shortcuts has the same gap today, and
each later item depends on it. No change to the MCP schema is necessary, so there is no paired PR.

## What still holds from the June spike

- There is no API to register an MCP tool from an app. The 27.3 documents show none.
- "Exposure needs a schema" is no longer true. Any intent can be a tool.
- `WordProcessor` was called a strong fit for system AI. It reaches Shortcuts only.

## What was not checked

This work was done on a computer with no Xcode. These points come from documents only:

- No code was compiled. The macros on our types, the SDK interface and the checks of the metadata
  processor are not verified.
- Siri Integration Advisor was not run.
- No request was given to Siri. Questions 6 and 7 describe the code and the documents, not a test.
- That a Mac can be the device for `SiriEvaluations` is in the platform list, but Apple's guide speaks
  of a connected device.
- The group labs of November 4 and 5 have no text to read.
