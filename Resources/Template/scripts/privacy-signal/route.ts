/** Serves `page.js` at `PRIVACY_SIGNAL_SCRIPT_PATH`. A route and not a file in `public/`, because
 * `public/` is the site's own, so a new file there never reaches a site that exists already. */
import type { APIRoute } from "astro";
import script from "./page.js?raw";

export const prerender = true;

export const GET: APIRoute = () =>
  new Response(script, { headers: { "content-type": "text/javascript; charset=utf-8" } });
