// Global Privacy Control (https://www.w3.org/TR/gpc/) on the page. `scripts/privacy-signal.ts` puts
// this on each page that has analytics or a consent banner, and says what it is for.
(function () {
  var own = document.currentScript;
  // The consent banner started this one, so the visitor or the site's policy allows analytics.
  var allowed = own.hasAttribute("data-consent");
  var optedOut = navigator.globalPrivacyControl === true;

  // The site's default isn't the visitor's answer, so the signal counts for more: the banner then
  // allows nothing until they answer. An answer they gave before is in the banner's cookie.
  var banner = document.getElementById("consent-banner");
  if (banner && optedOut && !allowed) banner.dataset.consentDefaultPolicy = "strict";

  // `data-wait`: the banner asks about analytics, so it decides.
  if (!allowed && (optedOut || own.hasAttribute("data-wait"))) return;
  document.querySelectorAll('script[type="text/plain"][data-privacy-signal]').forEach(function (held) {
    var script = document.createElement("script");
    for (var i = 0; i < held.attributes.length; i++) {
      var name = held.attributes[i].name;
      if (name !== "type" && name !== "data-type" && name !== "data-privacy-signal") script.setAttribute(name, held.attributes[i].value);
    }
    if (held.dataset.type) script.type = held.dataset.type;
    // In the order of the page, as if they were never held back.
    script.async = held.hasAttribute("async");
    held.replaceWith(script);
  });
})();
