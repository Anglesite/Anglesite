/** Runs `holdTrackers` on every page: in a build, in the preview, and in an EmDash site's Worker. */
import { defineMiddleware } from "astro:middleware";
import { holdTrackers } from "../privacy-signal.ts";

export const onRequest = defineMiddleware(async (_context, next) => {
  const response = await next();
  if (!response.body || !response.headers.get("content-type")?.startsWith("text/html")) return response;
  const html = await response.text();
  const headers = new Headers(response.headers);
  headers.delete("content-length");
  return new Response(holdTrackers(html), { status: response.status, statusText: response.statusText, headers });
});
