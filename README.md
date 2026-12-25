# Test lab: Anglesite and Pixelfed (Anglesite/Anglesite#1241)

This branch is only for a test. Do not merge it, and do not open a pull request from it.

Misskey, Friendica and Akkoma were tested on 2026-12-25 with this lab. Pixelfed is left, because its image
is only on `ghcr.io`, and the first test computer couldn't reach `pkg-containers.githubusercontent.com`.

## Start

1. Check out Anglesite at `claude/1241-public-posts-only` (PR #2764), or at `main` when that is merged.
2. In its `Resources/Template`: `npm ci --ignore-scripts`, then
   `npx tsx scripts/experiments-artifact.ts && npx tsx scripts/mcp-artifact.ts`.
3. `TEMPLATE=/path/to/Resources/Template sh setup.sh`. It makes keys, a closed Docker network (`fedi`,
   10.77.0.0/24), Caddy for TLS, and the site's Worker in workerd. The site is `my-site.test`, and its
   handle is `@my-site.test@my-site.test`.
4. Run Pixelfed from its project's own image, `ghcr.io/pixelfed/pixelfed` (the newest release tag), as
   the container `pixelfed` on the network `fedi`, port 8080, with its database, Redis, a queue worker
   (Horizon) and `APP_DOMAIN=pixelfed.test`. Give it `certs/bundle.crt` as its CA list. Pixelfed refuses
   private addresses: change only what that needs, and write down what you changed.

`lab.py` signs in to the site (Micropub, and the Mastodon API) and has helpers. `example-posts.py` posts text,
HTML, an article, a JPEG, a WebP and a photo with no text.

### Pixelfed scripts

- `pixelfed.sh` does step 4 with `v0.15.2`. It makes the users `bob` and `carol` with API tokens in `pf/`, and
  permits `10.77.0.*` in `isPublicIp` (`Helpers.php`). That is the only change to Pixelfed's code.
- `TEMPLATE=... sh restart-site.sh shipped|cavage [fresh]` restarts the site, with its own signatures or with
  draft-cavage only. `fresh` starts with a new site state.
- `pf_lab.py` has the Pixelfed helpers. Run `t_follow.py`, `example-posts.py`, `t_posts.py`, `t_inter.py`,
  `t_inter2.py`, `t_edit.py` and `t_small.py` in this order in `cavage`. Then run `t_shipped.py` in `shipped fresh`.

## Test

- Find the handle, which has a dot and a hyphen, and look at name, bio and picture.
- Follow, `Accept`, unfollow, follow again.
- Posts: JPEG with alt text, WebP (a default server may refuse it: `media_types`), photo with no text. Text alone does not
  show, because Pixelfed shows only posts with a picture.
- Like, boost and comment from Pixelfed to the site, and a like and a reply from the site to Pixelfed.
- Edit: change the text, then remove one of two photos. Delete. Make a public post private.
- A draft, a private, an unlisted and a contacts-only post: none may arrive.
- Which HTTP signature Pixelfed accepts. Friendica answered `202` to RFC 9421 signatures that it can't read, and
  then dropped edits and likes. Does Pixelfed do the same?

## Report

For each line: works, fails, or not tested, with the cause in the code. Say what you changed on Pixelfed for
the closed network. If something looks like a security or privacy fault, tell dwk only: nothing public.
