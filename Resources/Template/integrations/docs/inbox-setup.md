# Inbox

The Inbox integration adds a **Keystatic-managed collection** for messages you want to keep track
of on your own site instead of (or alongside) email.

## Adding a message

1. Open your site in Anglesite and start the dev server (or run `npx astro dev` inside `Source/`).
2. Visit `/keystatic` in the preview.
3. Under **Inbox**, click **Create**, and fill in the subject, sender, received date, and message.
   A **status** field (New/Reviewed/Archived) is also on the entry, defaulting to "New" — set it
   later as you triage.
4. Save — the entry is written to `src/content/inbox/` as a Markdown file in your site's git repo.
   Everyone who can read the repo can read it.

Use it for anything you'd otherwise handle by copying an email into a note: a message forwarded
from your contact form provider, a question someone asked in person, a reminder to follow up.

## Messages from visitors

What visitors send with the form on your site doesn't go into this collection. Read it in Anglesite,
in **Website ▸ Form Messages…**. Those messages are private, so they stay outside the site's files
and its git history: git keeps a message after you delete it, and each copy of the repository has it.

To receive messages, go to **Site Settings ▸ Workers** and turn on **Inbox Capture**. It starts with
your next publish: a Worker route (`/inbox`) keeps each message in a Cloudflare KV store until
Anglesite moves it to your Mac.

The **Contact Form** integration turns this on for you when you choose **Your site (Cloudflare)**:
it adds a `/contact` page whose form posts to `/inbox`.

A form with your own questions is in `forms.json`, and the **Form** block puts it on a page. Its
answers come to the same place. The Worker checks each answer against `forms.json`, so a form
receives messages only after you publish the site.

To stop spam, turn on **Check for robots** for a form in **Website ▸ Forms…**. The next publish makes
a [Cloudflare Turnstile](https://developers.cloudflare.com/turnstile/) widget for your site, which is
free. The form then loads a script from Cloudflare, and it needs JavaScript. Tell your visitors about
Cloudflare in your privacy policy if you use the check.

If you'd rather not provision Cloudflare resources for this site, choose another option in the
Contact Form integration, such as a plain email link.
