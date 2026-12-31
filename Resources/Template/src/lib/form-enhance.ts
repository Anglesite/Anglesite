/**
 * The script behind `SiteForm.astro` (#2946): sends the form without leaving the page, and says what
 * happened. Without it the browser sends the form itself, and the Worker brings the visitor back.
 *
 * It lives here rather than inline in the component so its behaviour can be tested against a DOM
 * (`content-blocks.dom.spec.ts`). It takes the document and the way to send, rather than reaching
 * for the globals, for the same reason.
 */

type Send = (url: string, body: FormData) => Promise<{ status: number }>;

const post: Send = (url, body) => fetch(url, { method: "POST", body });

/** HTML can't say "choose at least one" of several check boxes, so the first one says it. */
function requireOne(group: HTMLElement): void {
  const boxes = [...group.querySelectorAll<HTMLInputElement>("input[type=checkbox]")];
  if (boxes.length === 0) return;
  const update = () =>
    boxes[0].setCustomValidity(boxes.some((box) => box.checked) ? "" : (group.dataset.requireOne ?? ""));
  group.addEventListener("change", update);
  update();
}

export function enhanceForms(doc: Document, send: Send = post): void {
  for (const form of doc.querySelectorAll<HTMLFormElement>("form[data-site-form]")) {
    for (const group of form.querySelectorAll<HTMLElement>("[data-require-one]")) requireOne(group);
    form.addEventListener("submit", async (event) => {
      event.preventDefault();
      const button = form.querySelector<HTMLButtonElement>("button[type=submit]");
      const problem = form.querySelector<HTMLElement>("[role=alert]");
      const sent = doc.getElementById(`${form.id}-sent`);
      if (!button || !problem || !sent || button.disabled) return;
      button.disabled = true;
      problem.textContent = "";
      let status = 0;
      try {
        const view = doc.defaultView as unknown as { FormData: typeof FormData };
        status = (await send(form.getAttribute("action") ?? "", new view.FormData(form))).status;
      } catch {
        // No connection: the message below says that it wasn't sent.
      }
      button.disabled = false;
      if (status >= 200 && status < 300) {
        form.hidden = true;
        sent.dataset.shown = "";
        sent.focus();
        return;
      }
      const { tooMany, invalid, failed } = form.dataset;
      problem.textContent = (status === 429 ? tooMany : status === 400 ? invalid : failed) ?? "";
    });
  }
}
