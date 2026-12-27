declare namespace Cloudflare {
  interface Env {
    /** The key that the app presents. Set after the first deploy, so it can be missing. */
    CONTROL_API_SECRET?: string;
  }
  /** Types `ctx.exports.Sandbox`. */
  interface GlobalProps {
    mainModule: typeof import("./worker.js");
    durableNamespaces: "Sandbox";
  }
}
