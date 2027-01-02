// The injected entry point: bundled as an IIFE and evaluated in the capture WKWebView, where it
// installs the globals the Swift side calls to pull a record back out as JSON.
import { capturePage, extractPage } from "./extract.ts";
import { settle } from "./settle.ts";

declare global {
  interface Window {
    /** The text of an entry of an export file (`OffscreenHTMLConverter`). */
    __anglesiteImportExtract: () => string;
    /** Everything of a live page, when it has all of its parts (`OffscreenPageReader`). */
    __anglesiteImportCapture: () => Promise<string>;
  }
}

window.__anglesiteImportExtract = () => JSON.stringify(extractPage(document, document.location.href));
window.__anglesiteImportCapture = async () => {
  await settle(window);
  return JSON.stringify(capturePage(document, document.location.href));
};
