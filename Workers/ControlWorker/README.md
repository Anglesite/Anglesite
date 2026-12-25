# Anglesite ControlWorker

This Worker runs the Anglesite editor for a site without a Mac. It starts a container in your own Cloudflare account, clones the site's GitHub repository into it, and gives the app two addresses: the live preview and the editor's MCP server.

[![Deploy to Cloudflare](https://deploy.workers.cloudflare.com/button)](https://deploy.workers.cloudflare.com/?url=https://github.com/Anglesite/Anglesite/tree/main/Workers/ControlWorker)

## Before you start

- You need the [Workers Paid plan](https://developers.cloudflare.com/workers/platform/pricing/), because [Containers](https://developers.cloudflare.com/containers/platform/pricing/) are not in the free plan. You pay for the time that a container runs. It stops 10 minutes after the last request.
- The site's repository must be public. The container has no GitHub sign-in, so it can't read a private repository, and it can't send edits back to GitHub.

## Set it up

1. Press the button and follow Cloudflare's page. Cloudflare copies this folder to a new repository in your GitHub account, builds the container and deploys the Worker. The first build takes several minutes.
2. Make a long random key, for example with a password manager.
3. In the Cloudflare dashboard, open the Worker, then **Settings** and **Variables and Secrets**. Add a secret with the name `CONTROL_API_SECRET` and the key as its value.
4. Open the Worker's address. `{"error":"not found"}` means that it is ready. `{"error":"CONTROL_API_SECRET not configured"}` means that step 3 is still to do.

## Check it with a real site

This starts the site, asks for the preview, live reload and the MCP server, and stops the site again. It needs [Node](https://nodejs.org/) 24 on a computer. The site's repository must be an Anglesite site that anyone can read.

```sh
read -rs CONTROL_API_SECRET && export CONTROL_API_SECRET   # paste the key, then press Return
node scripts/check-live.ts https://<your Worker's address> https://github.com/<owner>/<site>
```

It uses the branch `main`. For a different branch, add its name to the end of the command.

## How it works

The app calls the Worker with `Authorization: Bearer <CONTROL_API_SECRET>`:

| Request | Answer |
|---|---|
| `POST /start` with `siteID`, `gitRemote`, `gitRef` and `token` | `previewURL` and `mcpURL`, when both answer |
| `POST /status` with `siteID` | `previewReady` and `mcpReady`. It never starts a container. |
| `POST /stop` with `siteID` and, if you want, `token` | Stops the container. With `token`, only the container of the start that had that token |

`token` is 64 hexadecimal digits that the app makes for each start. The two servers in `in-guest/` check it: the preview wants it in the cookie `session_token`, and the MCP server as a bearer token.

The Worker passes on all other requests to the container. `previewURL` sets a cookie that names the site and then goes to `/`, because a dev server asks for its files at the root. So one browser shows one site at a time.

## Work on it

The [Anglesite repository](https://github.com/Anglesite/Anglesite) holds the source, under the ISC license. From this folder:

```sh
npm ci --ignore-scripts
npm test
npm run typecheck
npm run build   # what a deploy bundles; needs no account
npm run dev     # the real Worker and container; needs Docker, and CONTROL_API_SECRET=<key> in .dev.vars
```
