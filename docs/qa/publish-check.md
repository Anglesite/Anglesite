# Publish check

`scripts/publish-check.py` publishes a test site from the installed app six times, and reads the
live site after each publish. Run it before a release, on the build that you will release. It
replaces hand checks of what a publish puts online.

## One-time setup

1. In Anglesite, make a new site for this check only. Use a normal site, not one with EmDash or a
   ready-made design. Put nothing private in it.
2. Publish it once from the app. Then the app has your Cloudflare sign-in, and your answer about
   the license of the content.
3. Optional: turn on webmentions, Fediverse and private posts, and sign in to Bluesky, each with a
   test account. The script reads the site's settings, and skips a feature only when it is off there.
   A feature that is on and does not answer is a `FAIL`.
4. Mark the site as a test site. The script refuses any other site:

   ```sh
   touch "<path to the site>.anglesite/Config/publish-check-test-site"
   ```

macOS asks once if your terminal may control Anglesite. If the site is in iCloud Drive, macOS also
asks for access to its files.

## Run it

```sh
scripts/publish-check.py "<path to the site>.anglesite"
```

- `--app <path>`: the app to test. The default is `/Applications/Anglesite.app`.
- `--workers-dev <address>`: the site's `workers.dev` address, for a site that also has its own
  domain. The script then compares the Fediverse account at both addresses.
- `--clean-up`: takes out what a stopped run left. Publish the site once after it.

Do not edit the site during a run. The script prints `ok`, `FAIL` or `skip` for each check. The exit
status is 0 when nothing failed, 1 when a check failed, and 2 when it could not run, for example
because a publish failed that had to succeed. The script then says if test content can still be on
the live site.

## What it checks

| Publish | Checks |
|---|---|
| Before the first | A script can't publish without `allowing unattended` |
| 1. New content | A page that the app adds, a page from the site's history, a color, a picture and its WebP copy, a draft event that stays private, an item with its price, curly quotes, your own page at `/photos/`, and the headers of the feed list. A map link and a `mailto:` link don't stop the publish |
| 1. Features | The webmention address, the private feed's sign-in page, the Fediverse account, the AI catalog, and the Bluesky record |
| 2. Changes | A new text replaces the old one, the event is live, a new language, typography off, and a `rel="me"` link |
| 3. Must stop | An email address that isn't in the site's profile |
| 4. Goes on | The same address, in the site's profile |
| 5. Must stop | A phone number that nobody allowed |
| 6. As it was | The test content and the test settings are gone |

## What it can't check

- **The app's windows.** The script saves its changes in the site's git history, as an editor does.
  So it doesn't show that Design Settings, the code editor or a sheet saves its change.
- **The first publish of a site, and the sign-in.** Do these by hand.
- **Going back to an earlier version**, and publishing from Shortcuts or Siri.
- **Delivery to other people**, such as a form message, a post to followers, or a post on Bluesky.

## What stays after a run

The script takes out all its files, and puts back only its own values in the settings files. These
stay: its commits in the site's history, the pages at `/events/` and `/items/` that Anglesite adds
for the first entry of each type, and the publishes in the Cloudflare account.

Followers get nothing. The script adds no posts, and its event is in the year 2099: Anglesite doesn't
send an event before its day.

## Tests

`python3 scripts/test-publish-check.py` runs the script against a stand-in for the app and a local
web server, so it needs no Mac and no account. CI runs it in the `help-book-links` lane. It also
compares the sentences that the script looks for with the app's source. When you change one of those
sentences in `SiteOperations` or `DeployModel`, change it in the script too.
