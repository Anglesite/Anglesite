# E2E Acceptance — Part 5: Cloudflare Services on a Real Account

**Sequence:** Part 5 of 5 — requires Part 4's exit state (published site, signed in to Cloudflare, preview ready).
**Scope:** the features that use the owner's own Cloudflare account besides publishing. Automatic tests use a stand-in for Cloudflare, so only this run shows that the real service accepts what the app sends.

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

## Run closeout

- File the evidence (matrix, repository name, screenshots of any FAIL) on #706, and a short result on the issue of each section.
- Remove what the run made in the Cloudflare account.
