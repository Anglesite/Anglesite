# E2E Acceptance — Part 5: Cloudflare Services on a Real Account

**Sequence:** Part 5 of 5 — requires Part 4's exit state (published site, signed in to Cloudflare, preview ready).
**Scope:** the features that use the owner's own Cloudflare account besides publishing ([Cloudflare comes first](../specs/2026-12-22-cloudflare-first-providers-decision.md)). Automatic tests use a stand-in for Cloudflare, so only this run shows that the real service accepts what the app sends.

## Preconditions

- Part 4 passed on the same site, and the preview is ready. The safety check before each upload runs in the site's container.
- A Cloudflare account the tester controls. A free account is enough unless a case says otherwise.
- No `CLOUDFLARE_API_TOKEN` in the environment that opened Anglesite. It wins over the sign-in and hides the result of these cases.
- **These cases make real things in that account.** Each section says what it makes and how to remove it.

## Acceptance Matrix

| # | Case | Result | Notes |
|---|---|---|---|
| 1 | Site copy: sign in again, then keep a copy |  |  |
| 2 | Site copy: Backup sends later changes |  |  |
| 3 | Site copy: the site remembers its copy |  |  |
| 4 | Site copy: a sign-in without the Artifacts permission |  |  |
| 5 | Site copy: signed out, or no network |  |  |
| 6 | Site copy: a site that is too large |  |  |
| 7 | Site copy: GitHub as the advanced option |  |  |
| 8 | Contact form: a message arrives in the site |  |  |
| 8a | Forms: the owner's own fields, their answers, the export and the check for robots |  |  |
| 9 | Email forwarding: a domain with no email |  |  |
| 10 | Email forwarding: a domain that has email |  |  |
| 11 | Workers AI answers in the chat |  |  |
| 12 | Bot settings: Bot Preference Sync and `robots.txt` on the live domain |  |  |
| 13 | Bot settings: Bot Fight Mode keeps the other settings |  |  |
| 14 | Bot settings: Bot Fight Mode without the access |  |  |
| 15 | Drafts: share one, and the live site stays the same |  |  |
| 16 | Drafts: the draft can't reach the live site's data |  |  |
| 17 | Drafts: delete one, and sites that can't have drafts |  |  |
| 18 | Bluesky sign-in: a contact reads a restricted post |  |  |
| 19 | Bluesky sign-in: anyone else doesn't |  |  |

## Site copy (Cloudflare Artifacts, #1266)

**Makes:** one private repository for each site that you copy, in the account's Artifacts storage. A free account has 32 MB for each repository and 100 MB in total.
**Remove afterwards:** delete the repositories in the Cloudflare dashboard, under **Storage & databases ▸ Artifacts**.
**Site to use:** a site that Anglesite made and that has no `origin` remote (`git -C <site>.anglesite/Source remote` prints nothing). The Part 1–4 site is correct.

### 1. Sign in again, then keep a copy

This case matters most. It shows that Cloudflare accepts the full list of permissions, and that a real upload works.

- In **Settings ▸ Advanced ▸ Credentials**, click **Sign In Again…** next to "Cloudflare (OAuth)" (**Sign In to Cloudflare…** if you are signed out).
- In the **Connect to Cloudflare** sheet, click **Sign in with Cloudflare**. Cloudflare's page must list Artifacts. Approve it. The sheet closes, the row says **Connected**, and no site is published.
- Choose **Website ▸ Keep a Copy on Cloudflare…**.

Expected:

- No second sign-in. The sheet "Keep a copy of "<site>" on Cloudflare" shows progress, then **"Your Cloudflare account has a private copy of this site"**.
- The dashboard has one new repository under **Storage & databases ▸ Artifacts**. Record its name and size.
- `git -C <site>.anglesite/Source remote get-url origin` prints `https://<account ID>.artifacts.cloudflare.net/git/anglesite/<name>.git`, with no user name or token in it.
- No token shows in the debug pane.

### 2. Backup sends later changes

Make a visible edit (Part 3, case 3 style), then choose **Website ▸ Backup**.

Expected:

- The drawer shows **"Backed up to Cloudflare"**. **Copy Details** gives the commit, the branch and the remote. The commit is the same as `git -C <site>.anglesite/Source rev-parse HEAD`.
- Backup again with no change: **"Already backed up"**.
- Record the branch. Backup refuses a site whose branch is `main`, on purpose: the reason is under **Show Details**. If a site that Anglesite made is on `main`, that is a FAIL, because its copy can then never get later changes.

### 3. The site remembers its copy

Close the site, quit Anglesite, and open both again.

Expected: the Website menu and the toolbar show **View on Cloudflare**, not **Keep a Copy on Cloudflare…**. The item opens the account in the Cloudflare dashboard.

### 4. A sign-in without the Artifacts permission

Someone who signed in with an older Anglesite is in this state. To make it again: sign out in Settings, make an API token in the Cloudflare dashboard with the "Edit Cloudflare Workers" template, and save it as the API token in **Settings ▸ Advanced ▸ Credentials**. Use a second site that has no copy.

- Choose **Keep a Copy on Cloudflare…**. The sign-in sheet opens and says that the sign-in "doesn't let Anglesite keep copies of sites yet".
- **Cancel:** the sheet closes, and nothing starts later. The dashboard has no new repository.
- Choose it again, and sign in. The copy continues by itself, with no second click on the menu item.

Afterwards, delete the token in the Cloudflare dashboard.

### 5. Signed out, or no network

- Sign out in Settings, then run **Backup** on the site from case 1, after an edit. The drawer says that Anglesite couldn't send the changes, that the site on this Mac is unchanged, and to check the sign-in. Sign in with **Sign In to Cloudflare…** in Settings and run Backup again: it succeeds and sends the edit.
- On a site with no copy, turn off the network and choose **Keep a Copy on Cloudflare…**. The sheet shows **"Couldn't keep a copy"** with a reason. It must not ask for a sign-in, because the sign-in is not the problem. No `origin` stays behind. Do this soon after a sign-in: when the saved sign-in needs a refresh and there is no network, the app reads it as signed out and shows the sign-in sheet. Record it if you see that.

### 6. A site that is too large

Free account only: a paid account has more room. Use a site that you can throw away, because the file stays in its history.

- Add a file that does not compress: `dd if=/dev/urandom of=<site>.anglesite/Source/public/big.bin bs=1m count=40`.
- Choose **Keep a Copy on Cloudflare…**.

Expected:

- **"Couldn't keep a copy"**. The text says that the site may be too big and gives the 32 MB and 100 MB limits. **Other Options** has **Use GitHub Instead…**.
- The dashboard has no empty repository for this site, and the site has no `origin`. The menu still shows **Keep a Copy on Cloudflare…**.
- Record what **Show Details** says. Cloudflare's real answer for this case is not known.

### 7. GitHub as the advanced option

- **Settings ▸ Advanced ▸ Copies of your sites** has **Keep new copies on**, set to **Cloudflare** on a fresh install.
- Set it to **GitHub**. On a site with no copy, the menu shows **Publish to GitHub…**. The site from case 1 still shows **View on Cloudflare**. Set it back.
- A site that is already on GitHub shows **View on GitHub** with either setting. Anglesite must not move it or make a second copy.

## Contact form (#2663)

**Makes:** the Inbox Capture part of the site's Worker, with its storage.
**Remove afterwards:** leave the form on the QA site, or delete the site and its Worker. For case 8a, also delete the widget in the Cloudflare dashboard, under **Turnstile**.

### 8. A message arrives in the site

1. Choose **Website ▸ Add Integration…**, select **Contact Form**, then **Continue**.
2. Look at the provider step, then go on to the review and click **Set Up**.
3. Publish the site.
4. In a browser, open `/contact` on the live site. Send a message with a subject that you can recognize.
5. Wait one minute. Choose **Website ▸ Form Messages…**.
6. Click **Reply…**, then go back and click **Delete…** and **Delete**.

Expected:

- **Your site (Cloudflare)** is already selected. Formspree shows only under **Other Services**.
- The review says "Turn on Inbox Capture, so your site can receive messages after the next publish" and shows no warning about the Cloudflare sign-in.
- `git log` in `Source/` has the commit "anglesite: set up contact".
- After the send, the page shows "Thank you. Your message was sent."
- **Form Messages** shows the message with your subject, address and text. `Config/messages/` has it as one file, and `git log` in `Source/` has no new commit.
- **Reply…** starts a new email to your address, with "Re:" and your subject. After **Delete**, the message and its file are gone, and **Check for New Messages** doesn't bring it back.
- **Site Settings ▸ Workers ▸ Inbox Capture** is on and says "Active".

Then, in Add Integration, select Contact Form again and choose **Formspree** under **Other Services**. Click **Continue**, then **Back**: **Other Services** is open and Formspree is still selected. Click **Cancel**.

### 8a. A form with the owner's own fields (#2946)

1. Choose **Website ▸ Forms…**. Click **+**, type "Volunteer sign-up", and click **Create**.
2. Add one field of each kind from **Add Field**. Change the question of each one, drag one to another place, and delete one.
3. Type "Your password" as a question, look at the warning, then type another question.
4. Click **Add a Page with This Form**, then **Done**.
5. Select the **Contact** form, change its button, and add a field.
6. Turn on **Edit Page** on another page and choose **Insert ▸ Form ▸ Volunteer sign-up**. Select the block and look at the inspector.
7. Publish. On the live site, send the form with each kind of answer, one time with JavaScript off.
8. Choose **Website ▸ Form Messages…**.

Expected:

- If Inbox Capture was off, a notice with **Receive Messages** shows at the top, and the button turns it on.
- The new page shows the form, and its colors fit the theme in light and dark.
- `/contact` shows the new button and field.
- The inspector has a pop-up button with the forms.
- Each send shows the form's own thank-you line, and each message has the questions with the answers.
- A form with a missing required answer isn't sent.

Then, in **Form Messages**:

1. Send two more answers: one that starts with `=1+1`, and one with quotation marks and two lines.
2. Choose one form in **Show**. Then choose **Export…** and open the file in Numbers and, if you have it, in Excel.
3. In **Website ▸ Forms…**, set **Delete answers** to 3 months.

Expected:

- **Show** has one entry for each form that sent a message.
- The file has one row for each message and one column for each question. `=1+1` shows as text and not as 2.
- The time limit deletes nothing, because all messages are new. No question about old messages shows.

Then the check for robots:

1. In **Website ▸ Forms…**, turn on **Check for robots** for one form. Look at the form in the preview.
2. Publish. Send the live form in a usual browser window.
3. Turn off JavaScript and load the page again.
4. In a terminal, run `curl -i -d form=<form> -d answer-<field>=x https://<site>/inbox`, with a value for each required field.
5. Turn **Check for robots** off and publish again.

Expected:

- The preview has a line in place of the check.
- Cloudflare's box shows above the button on the live site, in light and dark, and the message arrives.
- Without JavaScript, the form says that it needs JavaScript.
- `curl` gets status 403, and no message arrives.
- The Cloudflare dashboard has one widget, "Forms of <site> (Anglesite)", also after a second publish.
- After the last step the box is gone, and `curl -I https://<site>/` shows no `challenges.cloudflare.com`.

With a Cloudflare sign-in from before Turnstile was in its permissions, **Forms** asks you to sign in again, and a publish succeeds without the check.

Then a starter: make a new site from **Organization ▸ Nonprofit**. Its **Get Involved** page has a sign-up form, and **Website ▸ Forms…** shows the same form. Open **Help ▸ Anglesite Help** and search for "form": the **Forms** page shows.

## Email forwarding (#2665)

**Needs:** a test domain on the same Cloudflare account, with no MX records and no Email Routing rules. Don't use a domain that gets real mail. For case 9, also a mailbox at another address that the tester can read, and that isn't yet a destination address in Cloudflare Email Routing: for an address that Cloudflare already verified, the confirmation step doesn't show.
**Makes:** DNS records, a forwarding rule and a destination address in the Cloudflare account.
**Remove afterwards:** delete the test rule and the test destination address, and turn off Email Routing for the test domain.

### 9. A domain with no email

1. Choose **Website ▸ Email Setup…**.
2. Type `hello` and the test domain, then your mailbox under **Forward its mail to**. Click **Forward My Mail**.
3. Click **Finish Later**, then choose **Email Setup…** again.
4. Click **Check Again** before you open Cloudflare's email.
5. Open the link in Cloudflare's email, then click **Check Again**.
6. Wait a few minutes. From a third address, send a message to `hello@` the test domain.

Expected:

- The sheet opens at forwarding, says that it is free, and keeps mailbox services closed under **I want a separate mailbox**.
- Step 2 ends at "Cloudflare sent an email to <mailbox>." Step 3 opens at that same place, not at an empty form.
- Step 4 says that the mailbox isn't confirmed yet. Nothing else changes.
- Step 5 shows "Mail to hello@<domain> now goes to <mailbox>." with no warning about the SPF record.
- The message arrives in the mailbox. Look in the spam folder too, and record it if it is there.
- In the Cloudflare dashboard, Email Routing is on for the domain with one rule for `hello`, and the domain has exactly one SPF record (a TXT record that starts with `v=spf1`).

### 10. A domain that has email

First remove case 9's rule and turn off Email Routing for the test domain in the Cloudflare dashboard. Then add an MX record there that points to another service, for example `in1-smtp.messagingengine.com` (Fastmail) with priority 10. Record the domain's DNS records.

Choose **Website ▸ Email Setup…**, fill in the form as in case 9, and click **Forward My Mail**.

Expected:

- The sheet stays on the form and says that mail to the domain goes to that service now, "so Anglesite changed nothing".
- The DNS records are the same as before, and Cloudflare has no new rule for `hello`.

After the case, delete the test MX record.

## Workers AI (#2666)

**Makes:** nothing that stays. A short chat fits in Cloudflare's free daily amount. On the Workers Paid plan, Workers AI charges for use above that amount.

### 11. Workers AI answers in the chat

1. Open **Settings ▸ Agents** and look at the **Model** list.
2. Choose **Cloudflare Workers AI**.
3. Close the site window and open the site again. The model is chosen when a site opens.
4. Choose **View ▸ Show Chat** (⌃⌘K) and ask a question about the site, for example "What is this site about?".

Expected:

- The list has **Apple Intelligence (On-Device)** first, then **Cloudflare Workers AI**. Custom endpoints and agents show only under **Other Models**.
- With Workers AI selected, the tab shows the free daily amount, the price above it, a **See Workers AI Prices** link, and what leaves the Mac. Compare the price with [Cloudflare's page](https://developers.cloudflare.com/workers-ai/platform/pricing/); a difference is a FAIL.
- Below the prices, the tab says that Cloudflare can email you about usage charges (#2782). **Set a Budget Alert in Billable Usage** opens the Billing page of your account, and that page has a **Billable Usage** tab where you can make a budget alert (on a free account the tab can be missing; note it). Don't set a spending limit under **Spend Management**: when it is reached, it stops the Worker of every site on the account.
- The answer arrives in the chat, and Anglesite asks for no key.
- The Cloudflare dashboard shows the use under Workers AI. It can take some minutes.

Then sign out in **Settings ▸ Advanced ▸ Credentials** and send another message. Expected: the chat says "You aren't signed in to Cloudflare. Open Settings ▸ Advanced to sign in.", and nothing crashes. Sign in there, send the message again, and get an answer.

Set the model back to **Apple Intelligence (On-Device)**.

## Cloudflare bot settings (own domain)

**Covers:** #1627 (Bot Preference Sync), #2668 (Bot Fight Mode read and write), #2669 (Bot Management access at sign-in).

### Preconditions

- A site that is published to its own domain. The domain is an active Cloudflare zone on the **Free** plan, and the site's address is the zone name itself (`example.com`, not `www.example.com`).
- **Use a domain that is not important.** The cases change live settings, and Bot Fight Mode can challenge real API and app traffic.
- A new Cloudflare sign-in. A sign-in from before Dec 23, 2026 has no Bot Management access. In **Settings ▸ Advanced ▸ Credentials**, click **Sign In Again…** next to "Cloudflare (OAuth)", then **Sign in with Cloudflare**. Cloudflare's consent page must list Bot Management.
- `CLOUDFLARE_API_TOKEN` is not set, except in case 14.
- **Domain Config** and **Harden** in the toolbar. Domain Config is only there: add it with **View ▸ Customize Toolbar…**. Harden is also at **Website ▸ Harden…**.
- For case 13, a Cloudflare API token with only **Zone ▸ Bot Management ▸ Read** for this zone, and the zone ID from the zone's Overview page.

Do the cases in this order. Case 12 sets the crawler policies that case 13 must keep.

### 12. Bot Preference Sync: `robots.txt` on the live domain

1. In **Settings ▸ Advanced ▸ Diagnostics**, turn on **Show Cloudflare bot management option in Content Licensing**.
2. Open **Website ▸ Website Settings… ▸ Licensing**. Set **AI Answers** and **AI Training** to **Disallow**, and turn on **Refuse AI crawlers in robots.txt**.
3. Set **Bot blocklist managed by** to **Cloudflare**. The **Refuse AI crawlers** switch goes away. Select another tab to save.
4. Go back to Licensing and click **Manage in Cloudflare Dashboard →**. It opens **Security ▸ Settings** for this domain.
5. In the dashboard, filter by **Bot traffic** and open **AI Crawler and Agent access policies**. Set **Training** to *Disallow*, turn on **Enable Bot Preference Sync**, and select **Save** ([Cloudflare's steps](https://developers.cloudflare.com/bots/additional-configurations/managed-robots-txt/)).
6. Click **Publish Site**. Then open `https://<domain>/robots.txt` in a browser and reload it.

Expected:

- The dashboard names in the Licensing tab are the same as in the dashboard. Record each difference.
- Cloudflare's block is first, between `# BEGIN Cloudflare Managed content` and `# END Cloudflare Managed Content`.
- Anglesite's rules are under it. They start with `# robots.txt — generated by scripts/edge-artifacts.ts`.
- Anglesite's part has no `# AI crawler / training bot directives` list.
- Record whether Cloudflare's block has its own `Content-signal` line, and whether it agrees with Anglesite's `Content-Signal` line.

### 13. Bot Fight Mode: read, turn on, keep the other bot settings

Cloudflare keeps Bot Fight Mode and the AI crawler policies in one object. Anglesite sends only `fight_mode`. This case proves that the other settings stay.

1. In the dashboard, open **Security ▸ Settings**, filter by **Bot traffic**, and turn **Bot Fight Mode** off.
2. Save the settings. In Terminal (zsh):

   ```sh
   read -rs "CF_TOKEN?Bot Management token: "; echo
   ZONE_ID=<zone ID>
   bot() { curl -sS -H "Authorization: Bearer $CF_TOKEN" \
     "https://api.cloudflare.com/client/v4/zones/$ZONE_ID/bot_management" | jq -S .result; }
   bot | tee ~/Desktop/bot-before.json
   ```

   The output must be an object with `"fight_mode": false`. If it is `null`, correct the token or the zone ID first.
3. In **Harden**, enter the domain and click **Scan**. The list has **+ Enable Bot Fight Mode**. **Do not click Apply.** Harden applies its whole list, and that can include HSTS for one year on all subdomains. Click **Close**.
4. Quit no apps and do not publish until step 9. In the Finder, use **Show Package Contents** on the site and make a copy of `Source/anglesite.json` outside the package.
5. In `Source/anglesite.json`, add `"botFightMode": true` to `edge.cloudflare`. Keep all other content. If there is no `edge` section, add this at the top level:

   ```json
   "edge": { "cloudflare": { "botFightMode": true } }
   ```

6. Click **Domain Config**, then **Check Domain Config**. Under "Can be fixed automatically" there is one item: **Bot Fight Mode is off**. The button says **Apply 1 change**. If it shows a higher number, stop, because the other changes would be applied too.
7. Click **Apply 1 change**.
8. Compare:

   ```sh
   bot > ~/Desktop/bot-after.json; diff ~/Desktop/bot-before.json ~/Desktop/bot-after.json
   ```

9. Put the copy of `anglesite.json` back.
10. In **Harden**, scan the domain again. Do not click Apply.

Expected:

- Step 7 says "1 change applied", and the dashboard shows Bot Fight Mode on.
- In step 8, `fight_mode` goes from `false` to `true`. `enable_js` can also change, because Cloudflare turns on JavaScript detections with Bot Fight Mode. **Any other difference is a FAIL**, above all in `ai_training`, `ai_search`, `ai_user`, `ai_bots_protection`, `bot_preference_sync_enabled`, or `is_robots_txt_managed`. Attach both files to the evidence.
- In step 10, the list has no **+ Enable Bot Fight Mode**.
- The site opens as before in a browser. Record each console error about `/cdn-cgi/challenge-platform/`, because the site's Content Security Policy can block that script.

### 14. Bot Fight Mode: a sign-in without the access

An owner with an older sign-in must see "couldn't be checked", never "off".

1. Make a second API token for this zone with **Zone: Read**, **Zone Settings: Read**, and **DNS: Read**. Do not give it Bot Management.
2. Do step 5 of case 13 again. Quit Anglesite. Then open it with this token, which has priority over the stored sign-in:

   ```sh
   read -rs "LIMITED?Limited token: "; echo
   open -a Anglesite --env CLOUDFLARE_API_TOKEN="$LIMITED"
   ```

3. Open the site, click **Domain Config**, then **Check Domain Config**.
4. Put the copy of `anglesite.json` back, quit Anglesite, and open it from the Finder.

Expected:

- **Bot Fight Mode couldn't be checked** is under "For your awareness". "Bot Fight Mode is off" is not in the list, and there is no Apply button for it.
- If the domain has no other finding, the title is "No drift found for `<domain>`, but not everything could be checked".
- If the check fails with an error about access, the token lacks one of the three permissions. That is not a FAIL.

### Reset after cases 12 to 14

- Make sure that `Source/anglesite.json` is the same as before case 13.
- In the dashboard, turn Bot Fight Mode off, and set the crawler policies back if you do not want to keep them.
- In Licensing, set **Bot blocklist managed by** back to **Anglesite** if you turned off the sync, then publish. If not, no one blocks the named AI crawlers.
- Delete both API tokens in the Cloudflare dashboard. Run `unset CF_TOKEN LIMITED` in Terminal.

## Share a Draft (#2781)

**Makes:** one Worker Preview of the site's own Worker for each draft. The free plan keeps 100 for each Worker.
**Remove afterwards:** delete the drafts in **Website ▸ Share a Draft…**.
**Site to use:** the Part 1–4 site, published with this build, with the contact form of case 8 if you did that case.

### 15. Share one, and the live site stays the same

- In the Cloudflare dashboard, open the site's Worker. Record the newest deployment and its version ID.
- Choose **Website ▸ Pause Automatic Publishing**. Then make a visible edit (Part 3, case 3 style).
- Choose **Website ▸ Share a Draft…** and click **Share a Draft**. Then click **Open** on the new row.

Expected:

- The link is `https://<ten characters>-<worker name>.<subdomain>.workers.dev`, and it opens in a private browser window with the edit on the page.
- The live site doesn't show the edit. The dashboard's newest deployment is still the one that you recorded.
- `curl -sI <link>` has `x-robots-tag: noindex`.
- **Website ▸ Earlier Versions…** has no new row, and the toolbar's publish status never said **Publishing…**.

### 16. The draft can't reach the live site's data

- In the draft, fill in the contact form and send it. If the site has sign-in or `/mcp`, open those addresses in the draft too.
- In the dashboard, open the preview and look at its bindings.

Expected:

- The form fails, and no message arrives in the site. The other addresses give the site's "not found" page.
- The preview has no bindings and no secrets of the live site.

### 17. Delete one, and sites that can't have drafts

- Close the sheet, open it again, and click **Delete…** beside the draft. Confirm.
- Reload the draft's link in the browser.
- Choose **Website ▸ Share a Draft…** on a site that was never published, and on an EmDash site if you have one.

Expected:

- The row goes away, and the link stops working. The live site still works.
- Each of the other two sites says why it can't have a draft, and **Share a Draft** is off. The dashboard has no new Worker.

Choose **Website ▸ Resume Publishing** when you finish.

## Bluesky sign-in for contacts (#1237)

**Needs:** two Bluesky accounts that the tester controls, A and B, and a web browser that isn't signed in to the site. The site has its public address on `https`, as each published site has.
**Makes:** two tables in the site's database, and one contact. The site keeps no access to either Bluesky account.
**Remove afterwards:** delete the contact, turn off **Atmosphere sign-in** and publish.

### 18. A contact reads a restricted post

1. In **Site Settings ▸ Workers**, turn on **Atmosphere sign-in**.
2. Choose **Website ▸ Contacts…**, click **Add Contact…**, and type a name and the handle of account A with an `@` in front. Leave the website empty. Click **Save**.
3. Publish the site. Then choose **Website ▸ Connect for CMS Mode…** and sign in to the site as its owner.
4. Make a post with **Restricted to Contacts**.
5. In the other browser, open `/contacts/feed` on the live site. Click **Sign in**, type the handle of account A under **Or use your Bluesky account**, and approve on Bluesky's page.

Expected:

- The contact shows the handle and no website. With the network off, step 2 says that Anglesite couldn't look up the account, and the sheet stays open.
- Before the sign-in, the page answers "Sign in required" and shows nothing of the post.
- Bluesky's page names the site's address, and asks only for the account's identity.
- After the approval, the browser shows the feed with the post. It also shows it after a restart of the browser.
- Account A's list of connected apps doesn't have the site, because the site gives its access back immediately.

### 19. Anyone else doesn't

1. In a private window, open `/contacts/feed` and sign in with account B.
2. Type a handle that doesn't exist, such as `no-such-account-1237.bsky.social`.
3. Delete the contact in Anglesite, wait one minute, and load the feed again in the browser of case 18.
4. Turn off **Atmosphere sign-in**, publish, and open `/contacts/signin`.

Expected:

- Step 1 says that you're signed in as account B, but that the site doesn't have you as a contact.
- Step 2 says that no account with that handle was found.
- Step 3 answers "Sign in required" again.
- Step 4 shows only the form for a website, and `/oauth-client-metadata.json` answers 404.

## Run closeout

- File the evidence (matrix, repository name, screenshots of any FAIL) on #706, and a short result on the issue of each section.
- Remove what the run made in the Cloudflare account.
