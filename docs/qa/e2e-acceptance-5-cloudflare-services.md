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
| 9 | Email forwarding: a domain with no email |  |  |
| 10 | Email forwarding: a domain that has email |  |  |
| 11 | Workers AI answers in the chat |  |  |

## Site copy (Cloudflare Artifacts, #1266)

**Makes:** one private repository for each site that you copy, in the account's Artifacts storage. A free account has 32 MB for each repository and 100 MB in total.
**Remove afterwards:** delete the repositories in the Cloudflare dashboard, under **Storage & databases ▸ Artifacts**.
**Site to use:** a site that Anglesite made and that has no `origin` remote (`git -C <site>.anglesite/Source remote` prints nothing). The Part 1–4 site is correct.

### 1. Sign in again, then keep a copy

This case matters most. It shows that Cloudflare accepts the full list of permissions, and that a real upload works.

- **Settings ▸ Advanced ▸ Credentials ▸ Sign Out…**, and confirm.
- Click **Publish Site**. In the **Connect to Cloudflare** sheet, click **Sign in with Cloudflare**. Cloudflare's page must list Artifacts. Approve it, and let the publish finish.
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

- Sign out in Settings, then run **Backup** on the site from case 1, after an edit. The drawer says that Anglesite couldn't send the changes, that the site on this Mac is unchanged, and to check the sign-in. Sign in again at **Publish Site** and run Backup again: it succeeds and sends the edit.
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
**Remove afterwards:** leave the form on the QA site, or delete the site and its Worker.

### 8. A message arrives in the site

1. Choose **Website ▸ Add Integration…**, select **Contact Form**, then **Continue**.
2. Look at the provider step, then go on to the review and click **Set Up**.
3. Publish the site.
4. In a browser, open `/contact` on the live site. Send a message with a subject that you can recognize.
5. Wait one minute. Close the site window, then open the site again.

Expected:

- **Your site (Cloudflare)** is already selected. Formspree shows only under **Other Services**.
- The review says "Turn on Inbox Capture, so your site can receive messages after the next publish" and shows no warning about the Cloudflare sign-in.
- `git log` in `Source/` has the commit "anglesite: set up contact".
- After the send, the page shows "Thank you. Your message was sent."
- After the site opens again, the message is in `Source/src/content/inbox/` as `<subject>-<8 characters>.md`, with your subject, address and text. `git log` has "inbox: capture 1 visitor submission".
- **Site Settings ▸ Workers ▸ Inbox Capture** is on and says "Active".

Then, in Add Integration, select Contact Form again and choose **Formspree** under **Other Services**. Click **Continue**, then **Back**: **Other Services** is open and Formspree is still selected. Click **Cancel**.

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
- The answer arrives in the chat, and Anglesite asks for no key.
- The Cloudflare dashboard shows the use under Workers AI. It can take some minutes.

Then sign out in **Settings ▸ Advanced ▸ Credentials** and send another message. Expected: the chat says that you aren't signed in to Cloudflare, and nothing crashes. Known gap: the message says to sign in from Settings, but only **Publish Site…** has the sign-in. Sign in again there.

Set the model back to **Apple Intelligence (On-Device)**.

## Run closeout

- File the evidence (matrix, repository name, screenshots of any FAIL) on #706, and a short result on the issue of each section.
- Remove what the run made in the Cloudflare account.
