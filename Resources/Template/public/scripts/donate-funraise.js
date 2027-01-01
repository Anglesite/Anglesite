// Funraise loader for DonationButton.astro (#2943). Served as a same-origin static file, so the site's
// CSP needs no 'unsafe-inline'. It does what Funraise's "Aware Code" and form code do together
// (https://help.funraise.io/en/articles/15522814-giving-forms-for-developers-advanced), with the
// organization's ID and the form's number from the link. Funraise's script then opens the form when
// a visitor uses a link with `data-formId`. Without the script, the link opens the donation page.
(function () {
  var link = document.querySelector("a[data-funraise-org][data-formid]");
  if (!link || window.funraise) return;

  var data = {
    window: window,
    document: document,
    tag: "script",
    data: "funraise",
    orgId: link.dataset.funraiseOrg,
    uri: "https://assets.funraise.io",
    common: "/widget/common/2.0",
    client: "/widget/client",
    script: "/inject-form.js",
  };
  window.funraise = [];
  window.funraise.loading = true;
  window.funraise.push("init", data);
  window.funraise.push("create", { form: Number(link.dataset.formid) });

  var script = document.createElement("script");
  script.async = true;
  script.src = data.uri + data.common + data.script + "?orgId=" + encodeURIComponent(data.orgId);
  document.head.appendChild(script);
})();
