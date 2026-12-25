/**
 * Checks a deployed Worker (#1645): starts a public site, asks for the preview, the live-reload
 * WebSocket and the MCP server, and stops the site again. It needs only Node, no `npm ci`.
 *
 *   CONTROL_API_SECRET=<key> node scripts/check-live.ts <Worker address> <GitHub repository> [branch]
 */
import { randomBytes } from "node:crypto";
import { request as httpRequest } from "node:http";
import { request as httpsRequest } from "node:https";

const secret = process.env.CONTROL_API_SECRET;
const [address, gitRemote, gitRef = "main"] = process.argv.slice(2);
if (!secret || !address || !gitRemote) {
  console.error(
    "usage: CONTROL_API_SECRET=<key> node scripts/check-live.ts <Worker address> <GitHub repository> [branch]",
  );
  process.exit(2);
}

const siteID = "live-check";
const token = randomBytes(32).toString("hex");

type Status = { previewReady: boolean; mcpReady: boolean };

/**
 * More than `/start` takes at most (`src/sandbox.ts`: 120 s to clone, 300 s for the packages, 30 s
 * for the servers). It answers only then, and `fetch` gives up after 300 s without headers.
 */
const CONTROL_TIMEOUT_MS = 480_000;

function control(path: string, body: object): Promise<{ status?: number; text: string }> {
  const url = new URL(path, address);
  const request = url.protocol === "http:" ? httpRequest : httpsRequest;
  return new Promise((resolve, reject) => {
    const outgoing = request(url, {
      method: "POST",
      headers: { authorization: `Bearer ${secret}`, "content-type": "application/json" },
      signal: AbortSignal.timeout(CONTROL_TIMEOUT_MS),
    });
    outgoing.on("error", reject);
    outgoing.on("response", (response) => {
      let text = "";
      response.setEncoding("utf8");
      response.on("data", (chunk) => (text += chunk));
      response.on("end", () => resolve({ status: response.statusCode, text }));
      response.on("error", reject);
    });
    outgoing.end(JSON.stringify({ siteID, ...body }));
  });
}

async function status(): Promise<Status> {
  const response = await control("/status", {});
  expect(response.status === 200, `${response.status} ${response.text}`);
  return JSON.parse(response.text);
}

/** `fetch` says only "fetch failed". The reason is in the cause. */
function reason(e: unknown): string {
  if (!(e instanceof Error)) return String(e);
  return e.cause ? `${e.message} (${reason(e.cause)})` : e.message || e.name;
}

function expect(ok: boolean, found: unknown): void {
  if (!ok) throw new Error(`found ${typeof found === "string" ? found : JSON.stringify(found)}`);
}

async function check<T>(name: string, work: () => Promise<T>): Promise<T> {
  const begin = Date.now();
  try {
    const result = await work();
    console.log(`ok   ${name} (${((Date.now() - begin) / 1000).toFixed(1)} s)`);
    return result;
  } catch (e) {
    console.error(`FAIL ${name}: ${reason(e)}`);
    throw e;
  }
}

/** Resolves with the first message of Vite's live-reload WebSocket. */
function firstMessage(url: URL, cookie: string): Promise<string> {
  // Node's WebSocket takes headers, which the browser's type doesn't have.
  const options = { protocols: ["vite-hmr"], headers: { cookie } } as unknown as string[];
  const socket = new WebSocket(url, options);
  return new Promise<string>((resolve, reject) => {
    setTimeout(() => reject(new Error("no message in 15 s")), 15_000).unref();
    socket.onmessage = ({ data }) => resolve(String(data));
    socket.onerror = () => reject(new Error("the WebSocket did not open"));
    socket.onclose = ({ code }) => reject(new Error(`the WebSocket closed with ${code}`));
  }).finally(() => socket.close());
}

async function run(): Promise<void> {
  const { previewURL, mcpURL } = await check("start", async () => {
    const response = await control("/start", { gitRemote, gitRef, token });
    expect(response.status === 200, `${response.status} ${response.text}`);
    return JSON.parse(response.text) as { previewURL: string; mcpURL: string };
  });

  let cookie = "";
  const root = new URL("/", previewURL);
  await check("the preview address names the site", async () => {
    const response = await fetch(previewURL, { redirect: "manual" });
    const site = response.headers.get("set-cookie")?.split(";")[0];
    const found = `${response.status} with the cookie ${site ?? "missing"}`;
    expect(response.status === 302 && site === `anglesite_site=${siteID}`, found);
    cookie = `${site}; session_token=${token}`;
  });
  await check("the preview shows the home page", async () => {
    const response = await fetch(root, { headers: { cookie } });
    expect(response.status === 200, response.status);
    expect((await response.text()).includes("/@vite/client"), "a page without live reload");
  });
  await check("the preview refuses a wrong token", async () => {
    const wrong = `anglesite_site=${siteID}; session_token=${"0".repeat(64)}`;
    const { status } = await fetch(root, { headers: { cookie: wrong } });
    expect(status === 401, status);
  });
  await check("live reload connects", async () => {
    const url = new URL(root);
    url.protocol = url.protocol.replace("http", "ws");
    const message = await firstMessage(url, cookie);
    expect(message.includes('"connected"'), message);
  });

  const listTools = (bearer: string) =>
    fetch(mcpURL, {
      method: "POST",
      headers: {
        authorization: `Bearer ${bearer}`,
        "content-type": "application/json",
        accept: "application/json, text/event-stream",
      },
      body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/list" }),
    });
  await check("the MCP server lists its tools", async () => {
    const response = await listTools(token);
    const body = await response.text();
    expect(response.status === 200 && body.includes('"tools"'), `${response.status} ${body}`);
  });
  await check("the MCP server refuses a wrong token", async () => {
    const { status } = await listTools("0".repeat(64));
    expect(status === 401, status);
  });
  await check("status says that both are ready", async () => {
    const body = await status();
    expect(body.previewReady === true && body.mcpReady === true, body);
  });
}

let failed = false;
await run().catch(() => (failed = true));
// Also after a failure: a container that keeps running costs money.
await check("stop", async () => {
  const response = await control("/stop", { token });
  expect(response.status === 200, `${response.status} ${response.text}`);
  const body = await status();
  expect(body.previewReady === false && body.mcpReady === false, body);
}).catch(() => (failed = true));
process.exit(failed ? 1 : 0);
