import { env } from "cloudflare:workers";
import { createExecutionContext, waitOnExecutionContext } from "cloudflare:test";
import { afterEach, expect, test, vi } from "vitest";
import { createMicrosubStore } from "@dwk/microsub";
import { createD1Inbox } from "@dwk/webmention";
import worker, { type WorkerEnv } from "./worker";

/**
 * An older site is often not UTF-8. `@dwk/microsub` and `@dwk/webmention` read it in the encoding
 * that it names, and have their own tests for that. These show that the installed versions do so
 * in the site's Worker, because each can bring its own copy of `@dwk/safe-fetch`.
 */

const testEnv = env as unknown as WorkerEnv;

afterEach(() => {
  vi.unstubAllGlobals();
});

/** Every request gets `text` with one byte for each character. */
function answerWith(text: string, contentType: string): void {
  const body = Uint8Array.from(text, (character) => character.charCodeAt(0));
  vi.stubGlobal("fetch", async () => new Response(body, { headers: { "content-type": contentType } }));
}

async function deliver(queue: string, body: unknown): Promise<void> {
  const message = { id: "1", timestamp: new Date(), attempts: 1, body, ack() {}, retry() {} };
  const batch = { queue, messages: [message], ackAll() {}, retryAll() {} };
  const context = createExecutionContext();
  await worker.queue!(batch as unknown as Parameters<NonNullable<typeof worker.queue>>[0], testEnv, context);
  await waitOnExecutionContext(context);
}

test("the Reader keeps the accents of a feed that is not UTF-8", async () => {
  answerWith(
    '<?xml version="1.0" encoding="ISO-8859-1"?><rss version="2.0"><channel><item><guid>a</guid><title>\x93Caf\xe9\x94</title></item></channel></rss>',
    "application/rss+xml",
  );
  const store = createMicrosubStore(testEnv as unknown as Parameters<typeof createMicrosubStore>[0]);
  await store.init();
  const feedUrl = "https://old.example/feed.xml";
  const { uid } = await store.createChannel("Old sites", Date.now());
  await store.addFollow(uid, feedUrl, feedUrl, Date.now());

  await deliver("site-microsub", { kind: "poll", feedUrl });

  const { results } = await testEnv.MICROSUB_DB!.prepare("SELECT * FROM microsub_items").all();
  expect(results).toHaveLength(1);
  expect(JSON.stringify(results)).toContain("“Café”");
});

test("a webmention keeps the accents of a page that is not UTF-8", async () => {
  const target = "https://owner.example/blog/hello/";
  answerWith(
    `<meta charset="shift_jis"><div class="h-entry"><a class="u-in-reply-to" href="${target}">re</a><p class="e-content">\x93\xfa\x96\x7b</p></div>`,
    "text/html",
  );

  await deliver("site-webmention", { source: "https://old.example/reply", target });

  const mentions = await createD1Inbox(testEnv.WEBMENTION_INBOX!).list(target);
  expect(mentions).toHaveLength(1);
  expect(JSON.stringify(mentions)).toContain("日本");
});
