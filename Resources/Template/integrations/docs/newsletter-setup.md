# Newsletter subscribe Worker setup

The newsletter integration's subscribe form posts to a small Cloudflare Worker
that forwards each submission to your newsletter platform. Running it as a
separate Worker keeps your platform API key off the client — it never appears
in the site's HTML or JavaScript.

The Worker is in this site's `newsletter-worker/` folder. Publishing it is a
one-time, manual step from a terminal with [Node.js](https://nodejs.org) (it
isn't published when you publish the site itself):

1. **Get an API key.**
   - **Buttondown**: sign up at buttondown.email, then Settings → API → copy the key.
   - **Mailchimp**: sign up at mailchimp.com, create an audience, then Account → Extras → API keys → create a key. Also note the Audience ID (Audience → Settings → Audience name and defaults).
   - **beehiiv**: sign up at beehiiv.com (the free Launch plan includes API access), then Settings → API → create a key. Also note your publication ID (starts with `pub_`, shown on the same page).
   - **Kit**: sign up at kit.com (the free Newsletter plan includes API access), then Settings → Developer → create a V4 API key. Also create a form (Grow → Landing Pages & Forms) with **double opt-in enabled** in its settings, and note the form ID — the number in the form's URL.

2. **Write the Worker's settings to a file.** Make `newsletter-worker/secrets.env`
   with these lines, and put your own values after each `=`:

   ```sh
   NEWSLETTER_API_KEY=
   NEWSLETTER_PLATFORM=
   SITE_DOMAIN=
   ```

   `NEWSLETTER_PLATFORM` is `buttondown`, `mailchimp`, `beehiiv` or `kit`, and
   `SITE_DOMAIN` is your site's domain (e.g. `example.com`). Three platforms need
   one more line:

   - **Mailchimp**: `MAILCHIMP_LIST_ID=` and the Audience ID.
   - **beehiiv**: `BEEHIIV_PUBLICATION_ID=` and the publication ID.
   - **Kit**: `KIT_FORM_ID=` and the form ID.

   Git leaves this file out, so the key doesn't get into the site's history.

3. **Publish the Worker** with Cloudflare's `cf` tool. In a terminal, in this
   site's folder:

   ```sh
   cd newsletter-worker
   npm install
   npx cf auth login
   npx cf deploy --secrets-file secrets.env
   ```

   `cf` shows the Worker's address (something like
   `https://newsletter-subscribe.<your-account>.workers.dev`). Then delete
   `secrets.env`: Cloudflare keeps the values. To change one later, make the file
   again with only that line, and run the last command again.

4. **Paste that URL into the newsletter wizard's "Subscribe Worker URL" field.**
   The wizard writes it to `.site-config` and allows it through the site's
   Content-Security-Policy automatically.
