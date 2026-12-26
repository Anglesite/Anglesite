# ControlWorker Smoke Test (editor without a Mac)

**Issue:** [#1645](https://github.com/Anglesite/Anglesite/issues/1645) — record all evidence there. [#1646](https://github.com/Anglesite/Anglesite/issues/1646) (the app part) starts after a PASS.
**Scope:** one real deploy of [`Workers/ControlWorker`](../../Workers/ControlWorker/README.md) with the "Deploy to Cloudflare" button, and one real site in its container.

## Purpose

CI builds the Worker and its image, but never deploys them. Verify on a real Cloudflare account that the button works from the folder in this repository, that the key protects the Worker, that a site starts, and that its container stops.

## Preconditions

- A Cloudflare account that the tester controls, on the [Workers Paid plan](https://developers.cloudflare.com/workers/platform/pricing/). [Containers](https://developers.cloudflare.com/containers/platform/pricing/) are not in the free plan, and a running container is billed.
- A GitHub account in which Cloudflare may make a repository.
- A **public** GitHub repository that holds an Anglesite site. The container can't read a private one.
- For cases 4 to 8: a computer with Node 24, `curl`, `openssl` and a checkout of this repository. Cases 1 to 3 also work on a phone.

## Acceptance Matrix

| # | Case | Result | Notes |
|---|---|---|---|
| 1 | The button deploys the Worker |  |  |
| 2 | Without the key, the Worker refuses |  |  |
| 3 | With the key, the Worker is ready |  |  |
| 4 | A wrong key is refused |  |  |
| 5 | A real site starts, answers and stops |  |  |
| 6 | A failed clone is reported, and nothing keeps running |  |  |
| 7 | An idle container stops by itself |  |  |
| 8 | A new deploy keeps the key |  |  |

## Test Cases

### 1. The button deploys the Worker

Open the [README of the Worker](../../Workers/ControlWorker/README.md) on GitHub, press **Deploy to Cloudflare**, and follow Cloudflare's page.

Expected:

- Cloudflare copies the folder to a new repository in the tester's GitHub account, builds the container image and deploys the Worker. Record how long the first build takes.
- The build does not stop to ask for `CONTROL_API_SECRET`.

If this fails, record the build log. The button may not accept a folder of this repository, and the design has to change ([decision](../superpowers/specs/2026-08-27-control-worker-template-repo-design.md)).

### 2. Without the key, the Worker refuses

Open the Worker's address in a browser, before case 3.

Expected: `{"error":"CONTROL_API_SECRET not configured"}`.

### 3. With the key, the Worker is ready

Make a long random key, for example with a password manager. In the Cloudflare dashboard, open the Worker, then **Settings** and **Variables and Secrets**. Add a secret with the name `CONTROL_API_SECRET` and the key as its value. Open the Worker's address again.

Expected: `{"error":"not found"}`. This means that the Worker is ready.

### 4. A wrong key is refused

On the computer, in the folder `Workers/ControlWorker` of the checkout, set these for this case and the next ones. The first command keeps the key out of the shell's history.

```sh
read -rs CONTROL_API_SECRET && export CONTROL_API_SECRET   # paste the key, then press Return
WORKER=https://<the Worker's address>
SITE=https://github.com/<owner>/<site>
```

```sh
curl -s "$WORKER/status" -H 'authorization: Bearer wrong' -H 'content-type: application/json' -d '{"siteID":"qa"}'
```

Expected: `{"error":"unauthorized"}`.

### 5. A real site starts, answers and stops

```sh
node scripts/check-live.ts "$WORKER" "$SITE"
```

It uses the branch `main`. For a different branch, add its name to the end of the command.

Expected: nine lines that start with `ok`, and no line that starts with `FAIL`:

- `start`. Record its time. A site with the template's own packages is faster than one with others. The script waits for up to 8 minutes.
- The preview address, the home page and live reload.
- The list of the MCP server's tools.
- A wrong token, refused by the preview and by the MCP server.
- `status`, and then `stop`.

The script does not change a page, so it does not prove that an edit shows in the preview.

### 6. A failed clone is reported, and nothing keeps running

```sh
node scripts/check-live.ts "$WORKER" https://github.com/Anglesite/no-such-site
```

Expected: `FAIL start: found 500 {"error":"clone failed","exitCode":128}`, and then `ok   stop`.

### 7. An idle container stops by itself

```sh
TOKEN=$(openssl rand -hex 32)
curl -s "$WORKER/start" -H "authorization: Bearer $CONTROL_API_SECRET" -H 'content-type: application/json' \
  -d "{\"siteID\":\"qa\",\"gitRemote\":\"$SITE\",\"gitRef\":\"main\",\"token\":\"$TOKEN\"}"
```

It answers with `previewURL` and `mcpURL`. Then send nothing to the Worker for 12 minutes. Do not ask for the status earlier, because each request to a running container starts the 10 minutes again.

```sh
curl -s "$WORKER/status" -H "authorization: Bearer $CONTROL_API_SECRET" -H 'content-type: application/json' -d '{"siteID":"qa"}'
```

Expected: `{"siteID":"qa","previewReady":false,"mcpReady":false}`.

If either value is `true`, the container still runs and costs money. Record a FAIL, and stop it:

```sh
curl -s "$WORKER/stop" -H "authorization: Bearer $CONTROL_API_SECRET" -H 'content-type: application/json' -d '{"siteID":"qa"}'
```

### 8. A new deploy keeps the key

Change a line of the README in the repository that Cloudflare made in case 1, and commit it to the main branch. Wait until Cloudflare has built and deployed it.

Expected: the Worker's address still shows `{"error":"not found"}`, not the message of case 2.

## Run closeout

- File the matrix, the times of cases 1 and 5, and the text of each FAIL on [#1645](https://github.com/Anglesite/Anglesite/issues/1645). Leave the key out.
- On a full PASS, close #1645. #1646 can then start.
- If the Worker is not needed any more, delete it and its container in the Cloudflare dashboard, and the copied repository on GitHub.
