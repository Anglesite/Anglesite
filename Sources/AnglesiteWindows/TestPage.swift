/// The page that the test window shows. It asks Swift one time when it opens and again for each
/// press of the button, and logs the answer so that a run without a person can check it.
enum TestPage {
    static let html = """
        <!doctype html>
        <html lang="en">
        <meta charset="utf-8">
        <title>Anglesite test page</title>
        <style>
          :root { color-scheme: light dark; font: 16px/1.5 system-ui, sans-serif; }
          body { max-width: 36rem; margin: 3rem auto; padding: 0 1.5rem; }
          form { display: flex; gap: .5rem; align-items: end; }
          label { flex: 1; }
          input { box-sizing: border-box; width: 100%; }
          input, button { font: inherit; padding: .4rem .6rem; }
          output { display: block; margin-top: 1.5rem; padding: 1rem; border: 1px solid; border-radius: .5rem; }
        </style>
        <h1>Anglesite on Windows</h1>
        <p>This page is in a WebView2 control. Its messages go through the same code as the block editor's.</p>
        <form>
          <label>Message for Swift <input name="text" value="Hello from the page"></label>
          <button>Send</button>
        </form>
        <output>Waiting for Swift…</output>
        <script>
          const bridge = window.webkit.messageHandlers.wysiwyg;
          const form = document.querySelector("form");
          let count = 0;
          window.__anglesiteWysiwygHost = {
            _handleWritingHelpReply: (requestId, reply) => {
              const answer = reply.text ?? reply.message;
              document.querySelector("output").textContent = answer;
              bridge.postMessage({ type: "log", message: `page shows answer ${requestId}: ${answer}` });
            },
          };
          const send = () => bridge.postMessage({
            type: "writing-help-request", requestId: String(++count), text: form.text.value, instruction: "",
          });
          form.addEventListener("submit", (event) => { event.preventDefault(); send(); });
          send();
        </script>
        </html>
        """
}
