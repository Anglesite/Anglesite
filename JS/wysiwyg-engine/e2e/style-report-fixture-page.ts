import { installComponentCanvas } from "../src/host/component-canvas.js";

// The native side of the bridge: keeps what the canvas posts, for the spec to read.
const posts: unknown[] = [];
Object.assign(window, {
  __posts: posts,
  webkit: { messageHandlers: { wysiwyg: { postMessage: (message: unknown) => posts.push(message) } } },
});
installComponentCanvas();
