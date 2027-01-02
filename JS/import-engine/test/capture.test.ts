import { describe, expect, it } from "vitest";
import { JSDOM } from "jsdom";
import { capturePage } from "../src/extract.ts";
import { settle } from "../src/settle.ts";

/** What the app takes from a live page. All websites here are invented. */
function capture(html: string, url = "https://old.example/about/") {
  const dom = new JSDOM(`<!doctype html>${html}`, { url, pretendToBeVisual: true });
  return capturePage(dom.window.document, url);
}

const LONG = "<p>A paragraph about clay, glazes, kilns, and the people who come to the studio every week.</p>";

describe("the content of a live page", () => {
  it("keeps every part of the main part, and nothing of the site's frame", () => {
    const { extraction } = capture(`<html lang="en"><head><title>About | Old Pots</title></head><body>
      <header><a href="/">Old Pots</a><nav><ul><li><a href="/a">Menu A</a></li></ul></nav></header>
      <main><nav class="toc"><a href="#x">Contents</a></nav><h1>About us</h1><section><h2>Hours</h2><p>Mon to Fri</p></section>
      <section class="cta"><p>Call us.</p><a class="button" href="shop?x=1">Shop</a></section>
      <div class="cookie-banner"><p>We use cookies.</p></div><aside role="complementary">Latest posts</aside></main>
      <footer>Copyright</footer></body></html>`);
    expect(extraction.title).toBe("About us");
    expect(extraction.lang).toBe("en");
    expect(extraction.markdown).toBe("## Hours\n\nMon to Fri\n\nCall us.\n\n[Shop](https://old.example/about/shop?x=1)");
  });

  it("looks for the text when the page has no main part", () => {
    const { extraction } = capture(`<html><head><title>A walk - Old Pots</title></head><body><div id="nav"><a href="/a">Menu A</a></div>
      <div class="wrap"><div class="post">${LONG.repeat(8)}</div></div><div class="sidebar"><p>Short note.</p></div></body></html>`);
    expect(extraction.title).toBe("A walk");
    expect(extraction.markdown).toContain("A paragraph about clay");
    expect(extraction.markdown).not.toContain("Short note.");
  });

  it("keeps a page of many short parts whole", () => {
    const part = (name: string) => `<div><div><h2>${name}</h2></div><div><span>${name} costs 5.</span></div></div>`;
    const { extraction } = capture(`<html><body><div>${["Cup", "Bowl", "Plate", "Jug", "Vase"].map(part).join("")}</div></body></html>`);
    for (const name of ["Cup", "Bowl", "Plate", "Jug", "Vase"]) expect(extraction.markdown).toContain(`${name} costs 5.`);
  });

  it("keeps what is in a part with a misleading name, and in a form around the page", () => {
    const { extraction } = capture(`<html><body><form id="aspnetForm"><div class="wrap has-sidebar"><h1>Cups</h1><p>We have cups.</p>
      <div class="sidebar">Ads</div><form></form></div></form></body></html>`);
    expect(extraction.markdown).toBe("We have cups.");
  });

  it("takes only addresses that open something on the web", () => {
    const { extraction } = capture(`<html><body><main><p>We have cups. <a href="javascript:show()">More</a> <a href="mailto:ana@old.example">Write</a>
      <img src="javascript:x" alt="A"><img src="" alt="B"><img src="/cup.jpg" alt="Cup"></p><iframe src="data:text/html,x"></iframe></main></body></html>`);
    expect(extraction.markdown).toContain("More [Write](mailto:ana@old.example)");
    expect(extraction.images).toEqual(["https://old.example/cup.jpg"]);
    expect(extraction.markdown).not.toMatch(/javascript|data:|about\/\)/);
  });

  it("keeps closed sections, and leaves out hidden copies of what the page shows", () => {
    const { extraction } = capture(`<html><head><style>.closed, .phone { display: none }</style></head><body><main><p>We are open all week, also in winter.</p>
      <div class="phone"><p>We are open all week, also in winter.</p></div><div class="tab closed"><p>Parking is free.</p></div><div class="tab closed"><p>Open</p></div>
      <h3><button aria-controls="p1" aria-expanded="false">Do you ship?</button></h3><div id="p1" hidden><p>Yes.</p></div></main></body></html>`);
    expect(extraction.markdown).toBe("We are open all week, also in winter.\n\nParking is free.\n\nOpen\n\n### Do you ship?\n\nYes.");
  });

  it("takes the large version of a picture, and one behind a text", () => {
    const { extraction } = capture(`<html><body><main><p>x</p>
      <img src="data:image/gif;base64,R0lG" data-src="/lazy.jpg" alt="Lazy"><img src="s.jpg" srcset="s.jpg 300w, /m.jpg 1200w, /l.jpg 3000w, /xl.jpg 6000w" alt="Set">
      <img src="data:image/gif;base64,R0lG"><div style="background-image: url('/hero.jpg')"><h2>Hi</h2></div></main></body></html>`);
    expect(extraction.images).toEqual(["https://old.example/lazy.jpg", "https://old.example/l.jpg", "https://old.example/hero.jpg"]);
  });
});

describe("a post", () => {
  const post = (body: string, head = "") => capture(`<html><head><title>Kiln news – Old Pots</title>
    <meta property="og:image" content="https://old.example/files/kiln-scaled.jpg">${head}</head><body class="single-post">${body}</body></html>`);

  it("has its tags, its writer, its date and the picture above it", () => {
    const { extraction, tags, kind } = post(
      `<img class="featured" src="/files/kiln-300x200.jpg" alt="The kiln"><article><h1>Kiln news</h1><a rel="author">Ana Potter</a>
      <p>It is hot.</p><footer>Tags: <a rel="tag" href="/tag/kiln">#Kiln</a> <a rel="category tag">Uncategorized</a></footer></article>`,
      '<meta property="article:published_time" content="2024-05-01T10:00:00+00:00"><meta name="author" content="ana@old.example">');
    expect(kind).toBe("post");
    expect(tags).toEqual(["Kiln"]);
    expect(extraction.byline).toBe("Ana Potter");
    expect(extraction.publishedISO).toBe("2024-05-01T10:00:00+00:00");
    expect(extraction.markdown).toMatch(/^!\[The kiln\]\(https:\/\/old\.example\/files\/kiln-scaled\.jpg\)/);
  });

  it("doesn't show the logo that each post has for other websites", () => {
    expect(post("<article><h1>Kiln news</h1><p>It is hot.</p></article>").extraction.images).toEqual([]);
  });

  it("is known by what it tells search engines, and a list of posts isn't one", () => {
    const data = (type: string) => `<script type="application/ld+json">{"@graph":[${type}]}</script><main><p>x</p><a rel="tag">A</a></main>`;
    const one = '{"@type":["BlogPosting"],"datePublished":"2024-05-01","author":{"name":"Ana"}}';
    const { kind, extraction } = capture(`<html><body>${data(one)}</body></html>`);
    expect([kind, extraction.byline, extraction.publishedISO]).toEqual(["post", "Ana", "2024-05-01"]);
    const list = capture(`<html><body>${data(`${one},${one}`)}</body></html>`);
    expect([list.kind, list.tags]).toEqual([null, []]);
    expect(capture(`<html><body class="page">${data(one)}</body></html>`).kind).toBe("page");
  });

  it("isn't a list of posts", () => {
    const entry = (n: number) => `<article class="h-entry"><h2 class="p-name"><a class="u-url" href="/p${n}">P${n}</a></h2></article>`;
    const list = capture(`<html><body><main>${entry(1)}${entry(2)}</main></body></html>`);
    expect([list.kind, list.extraction.mf2JSON]).toEqual(["list", null]);
    const one = capture(`<html><body><main>${entry(1)}</main></body></html>`);
    expect(one.kind).toBe(null);
    expect(one.extraction.mf2JSON).toContain("h-entry");
    expect(capture('<html><body class="archive">x</body></html>').kind).toBe("list");
  });
});

describe("the rest of a page", () => {
  it("has the links for the page finder", () => {
    expect(capture('<html><body><a href="b">B</a><a href="b">B</a><a>no</a><a href="mailto:a@b.example">m</a></body></html>').links)
      .toEqual(["https://old.example/about/b", "mailto:a@b.example"]);
  });

  it("says when it asks for a password", () => {
    const form = '<form class="post-password-form"><input type="password"></form>';
    expect(capture(`<html><body><main>${LONG.repeat(9)}${form}</main></body></html>`).isLocked).toBe(true);
    expect(capture("<html><body><form><input type=password></form></body></html>").isLocked).toBe(true);
    expect(capture(`<html><body><main>${LONG.repeat(9)}</main><div><form><input type="password"></form></div></body></html>`).isLocked).toBe(false);
  });

  it("has the menu at the top with its levels", () => {
    const { menu } = capture(`<html><body><div class="mobile-menu"><ul><li><a href="/a">A</a></li></ul></div><header>
      <a href="/">Old Pots</a><nav class="main-navigation"><a class="skip-link" href="#content">Skip</a><ul><li><a href="/"> Home </a></li>
      <li><button>Visit</button><ul><li><a href="/hours">Hours</a></li><li><a href="/map">Map</a></li></ul></li>
      <li><a href="#">More</a><ul><li><a href="https://other.example/">Shop</a></li></ul></li></ul></nav></header>
      <footer><nav><ul><li><a href="/p">Privacy</a></li><li><a href="/t">Terms</a></li><li><a href="/u">U</a></li><li><a href="/v">V</a></li></ul></nav></footer></body></html>`);
    expect(menu).toEqual([
      { label: "Home", url: "https://old.example/", links: [] },
      { label: "Visit", url: null, links: [
        { label: "Hours", url: "https://old.example/hours", links: [] }, { label: "Map", url: "https://old.example/map", links: [] }] },
      { label: "More", url: null, links: [{ label: "Shop", url: "https://other.example/", links: [] }] },
    ]);
  });

  it("has a menu that is only links in a row, and none when there is only a footer", () => {
    const { menu } = capture('<html><body><header><nav><a href="/a">A</a><a href="/b">B</a><a href="/b">B</a></nav></header></body></html>');
    expect(menu.map((link) => link.label)).toEqual(["A", "B"]);
    expect(capture('<html><body><footer><nav><a href="/a">A</a><a href="/b">B</a></nav></footer></body></html>').menu).toEqual([]);
  });

  it("has the colors and the fonts", () => {
    const { look } = capture(`<html><head><style>body { background-color: rgb(250, 240, 230); color: rgb(17, 17, 17); font-family: "Open Sans", sans-serif }
      h1 { font-family: -apple-system, serif } .btn { background-color: rgb(200, 30, 30) } main { background-color: rgba(0, 0, 0, 0.1) }</style></head>
      <body><main><h1>Hi</h1>${LONG}<a class="btn" href="/x">Buy</a></main></body></html>`);
    expect(look).toEqual({ background: "#faf0e6", text: "#111111", accent: "#c81e1e", headingFont: null, bodyFont: "Open Sans" });
  });

  it("has the fields of the forms, without a search, a sign-in or a comment", () => {
    const { forms, extraction } = capture(`<html><body><form role="search"><input name="s"></form><form><input type="password"></form>
      <form id="commentform"><textarea></textarea></form><main><h2>Write to us</h2><form><input type="hidden" name="h"><label>Name * <input required></label>
      <input type="email" placeholder="Your email"><div style="position:absolute"><input name="trap" tabindex="-1"></div>
      <label for="t">Topic</label><select id="t"><option value="">Choose</option><option>Cups</option><option>Bowls</option></select>
      <fieldset><legend>When?</legend><label><input type="radio" name="w" value="1">Today</label><label><input type="radio" name="w" value="2">Later</label></fieldset>
      <label><input type="checkbox" name="news">Send me news</label><textarea aria-label="Message (required)"></textarea><button>Send</button></form></main></body></html>`);
    expect(forms).toEqual([{ title: "Write to us", fields: [
      { label: "Name", type: "text", isRequired: true, options: [] }, { label: "Your email", type: "email", isRequired: false, options: [] },
      { label: "Topic", type: "select", isRequired: false, options: ["Cups", "Bowls"] },
      { label: "When?", type: "radio", isRequired: false, options: ["Today", "Later"] },
      { label: "Send me news", type: "checkbox", isRequired: false, options: [] }, { label: "Message", type: "textarea", isRequired: false, options: [] },
    ] }]);
    expect(extraction.markdown).toBe("## Write to us");
  });
});

describe("waiting for a page", () => {
  it("sees what comes late, and ends on a page that never stops to change", async () => {
    const dom = new JSDOM("<!doctype html><main></main>", { pretendToBeVisual: true });
    const view = dom.window as unknown as Window & typeof globalThis;
    view.scrollTo = () => {};
    const main = view.document.querySelector("main")!;
    view.setTimeout(() => main.append("late"), 60);
    await settle(view, 2000, 100);
    expect(main.textContent).toBe("late");

    // A page with next to no text most likely still gets it from a server.
    main.textContent = "Loading";
    view.setTimeout(() => (main.textContent = "Cups"), 220);
    await settle(view, 2000, 100);
    expect(main.textContent).toBe("Cups");

    // Also when its data is in a script.
    view.document.body.innerHTML = `<div id="root">Loading</div><script type="application/json">${"x".repeat(600)}</script>`;
    const root = view.document.querySelector("#root")!;
    view.setTimeout(() => (root.textContent = "Mugs"), 220);
    await settle(view, 2000, 100);
    expect(root.textContent).toBe("Mugs");

    const timer = view.setInterval(() => main.append("."), 20);
    const start = Date.now();
    await settle(view, 400, 100);
    expect(Date.now() - start).toBeLessThan(1000);
    view.clearInterval(timer);
  });
});

describe("pages of hand-made and older websites", () => {
  const post = (path: string, title: string) => `<article><h3><a href="${path}">${title}</a></h3><p>A few words.</p></article>`;
  const page = (body: string, title = "Contact | Old Pots") => capture(`<html><head><title>${title}</title></head><body>${body}</body></html>`);

  it("finds the date and the kind of a post", () => {
    const old = capture(`<html><body class="single-post"><main><article class="hentry"><h1 class="entry-title">Kiln</h1>
      <time class="entry-date published" datetime="2021-05-01T10:00:00+00:00">May 1</time><p>Words.</p></article></main></body></html>`);
    expect(old.extraction.publishedISO).toBe("2021-05-01T10:00:00+00:00");
    const blogger = capture(`<html><head><title>Old Pots: Kiln</title></head><body><div class="post hentry" itemscope itemtype="http://schema.org/BlogPosting">
      <h3 class="post-title">Kiln</h3><div class="post-body">${LONG}</div><abbr class="published" title="2012-03-04T05:06:00-08:00">5:06</abbr>
      <a rel="tag" href="/search/label/Clay">Clay</a></div></body></html>`);
    expect(blogger.extraction.publishedISO).toBe("2012-03-04T05:06:00-08:00");
    expect([blogger.kind, blogger.tags]).toEqual(["post", ["Clay"]]);
  });

  it("knows a list from a page that has a few cards", () => {
    expect(page(`<main>${post("/a", "A")}${post("/b", "B")}</main>`).kind).toBe("list");
    expect(page(`<main><article><h1>Kiln</h1>${LONG.repeat(3)}</article>${post("/a", "A")}${post("/b", "B")}</main>`).kind).toBe(null);
    expect(page(`<main><h1>Welcome</h1>${LONG.repeat(3)}${post("/classes", "Classes")}${post("/shop", "Shop")}</main>`).kind).toBe(null);
  });

  it("keeps every part of a page without a main part", () => {
    const home = page(`<header class="masthead"><h1>Clay for all</h1><p>Visit our studio by the harbor. We are open on Saturdays, and you need no experience.</p></header>
      <nav><a href="/a">Menu A</a></nav><section><h2>Hours</h2><p>Saturday, 10 to 4</p></section><article><h2>News</h2><p>A new kiln.</p></article>
      <footer>Copyright</footer>`, "Clay for all | Old Pots");
    expect(home.extraction.title).toBe("Clay for all");
    for (const text of ["Visit our studio", "Saturday, 10 to 4", "A new kiln."]) expect(home.extraction.markdown).toContain(text);
    expect(home.extraction.markdown).not.toMatch(/Menu A|Copyright/);
    const long = page(`<div id="c">${LONG.repeat(8)}<div><h3>Classes</h3><p>Monday</p></div><iframe src="https://www.google.com/maps/embed?pb=1"></iframe></div>`);
    expect(long.extraction.markdown).toContain("Monday");
    expect(long.extraction.markdown).toContain("google.com/maps");
  });

  it("keeps parts whose names only look like a part of the frame", () => {
    const text = (body: string) => page(`<main>${body}</main>`).extraction.markdown;
    expect(text(`<section id="cookie-classes"><p>Bake with us.</p></section>`)).toBe("Bake with us.");
    expect(text(`<h2 id="consent-forms">Consent forms</h2><p>Bring one.</p>`)).toContain("Consent forms");
    expect(text(`<div class="menu"><h2>Lunch</h2><p>${"Soup with bread and a salad from the garden. ".repeat(3)}</p></div>`)).toContain("Soup");
    expect(text(`<div class="cookie-banner">We use cookies.</div><p>Hello.</p>`)).toBe("Hello.");
    expect(page(`<div class="content no-sidebar"><p>Call us.</p></div>`).extraction.markdown).toBe("Call us.");
    expect(page(`<form id="aspnetForm"><h2>Prices</h2><table><tr><td>Cup</td><td>5</td></tr></table></form>`).extraction.markdown).toContain("Cup");
  });

  it("keeps what Markdown has no form for", () => {
    const text = (body: string) => page(`<main><p>We have cups.</p>${body}</main>`).extraction.markdown;
    expect(text(`<button class="accordion">Do you ship?</button><div class="panel"><p>Yes.</p></div>`)).toContain("### Do you ship?\n\nYes.");
    expect(text(`<blockquote><p>Great cups.</p><footer>Maria Lopez</footer></blockquote>`)).toContain("Maria Lopez");
    expect(text(`<video controls><source src="/tour.mp4"></video><audio src="/talk.mp3" title="Our talk"></audio><object data="/menu.pdf"></object>`))
      .toContain("[tour.mp4](https://old.example/tour.mp4)\n\n[Our talk](https://old.example/talk.mp3)\n\n[menu.pdf](https://old.example/menu.pdf)");
    expect(text(`<div style="display:none"><iframe title="Map" src="https://maps.example/x"></iframe></div>`)).toContain("[Map](https://maps.example/x)");
  });

  it("isn't locked by a small sign-in at the top", () => {
    const login = `<form><input name="user"><input type="password"></form>`;
    expect(page(`<header>${login}</header><main><p>12 Main St.</p></main>`).isLocked).toBe(false);
    expect(page(`<div>${login}</div><div>${LONG.repeat(2)}</div>`).isLocked).toBe(false);
    expect(page(`<main><p>Enter the password.</p>${login}</main>`).isLocked).toBe(true);
  });

  it("finds the title, and not the name of the site", () => {
    const { extraction } = page(`<div id="header"><h1>Old Pots</h1></div><div id="menu"><a href="/a">Menu A</a></div>
      <div id="content"><h2>Contact</h2><p>Call us.</p></div><div id="footer">Copyright</div>`);
    expect(extraction.title).toBe("Contact");
    expect(extraction.markdown).toBe("## Contact\n\nCall us.");
    expect(page(`<h1>Clay - a short history</h1><main><p>Words.</p></main>`, "Clay - a short history - Old Pots").extraction.title).toBe("Clay - a short history");
  });

  it("finds the title after the name of the site too", () => {
    const title = (body: string, window: string) => page(body, window).extraction.title;
    const kiln = `<main><h1>Kiln</h1><p>Words.</p></main>`;
    for (const window of ["Old Pots | Kiln", "Old Pots: Kiln", "Kiln | Old Pots", "Our Kiln"]) expect(title(kiln, window)).toBe("Kiln");
    for (const window of ["Old Pots | Kiln", "Kiln | Old Pots"]) {
      expect(title(`<div id="header"><h1>Old Pots</h1></div><div><h1>Kiln</h1><p>Words.</p></div>`, window)).toBe("Kiln");
    }
  });

  it("takes the date of the post, and not the one of a change or of a class", () => {
    const date = (body: string) => page(body).extraction.publishedISO;
    expect(date(`<article><time class="updated" datetime="2024-09-09"></time><time class="published" datetime="2021-05-01"></time></article>`)).toBe("2021-05-01");
    expect(date(`<time datetime="2030-01-01">Next class</time><article><time itemprop="datePublished" datetime="2021-05-01"></time></article>`)).toBe("2021-05-01");
    expect(date(`<article><time class="updated" datetime="2024-09-09"></time></article>`)).toBe("2024-09-09");
  });

  it("doesn't count a script as text", () => {
    const script = `<script>window.data = "${"x".repeat(600)}";</script>`;
    expect(page(`${post("/a", "A")}${post("/b", "B")}${post("/c", "C")}${script}`).kind).toBe("list");
    const many = page(`${script}<div class="promo"><a href="/x">Buy</a></div><div>${LONG.repeat(8)}</div>`);
    expect(many.extraction.markdown).not.toContain("window.data");
  });

  it("keeps short words in the main part", () => {
    const text = (body: string) => page(`<main>${body}</main>`).extraction.markdown;
    expect(text(`<header><h1>Contact</h1><p>Call 555-1234 to book a class.</p></header><p>Hi.</p>`)).toContain("555-1234");
    expect(text(`<h1>Lunch</h1><div class="menu"><h2>Soups</h2><p>Tomato soup 5, onion soup 6</p></div>`)).toContain("## Soups\n\nTomato soup 5");
    expect(text(`<div class="menu"><h2>Menu</h2><a href="/a">About us</a></div><p>Hi.</p>`)).toBe("Hi.");
    expect(text(`<div class="nav"><a href="tel:5551234">555-1234</a></div><p>Hi.</p>`)).toContain("555-1234");
  });

  it("finds all links of a menu, and the labels of a form", () => {
    const link = (name: string) => `<li><a href="/${name}">${name}</a></li>`;
    const split = page(`<header><nav><ul>${link("a")}${link("b")}${link("c")}</ul><a href="/">Logo</a><ul>${link("d")}${link("e")}</ul></nav></header>`);
    expect(split.menu.map((entry) => entry.label)).toEqual(["a", "b", "c", "d", "e"]);
    const wide = page(`<nav><ul><li><a href="/shop">Shop</a><div><ul>${link("a")}</ul><ul>${link("b")}</ul></div></li>${link("c")}</ul></nav>`);
    expect(wide.menu[0]!.links.map((entry) => entry.label)).toEqual(["a", "b"]);
    const { forms } = page(`<form><label>Topic <select><option value="1">Cups</option></select></label>
      <label><input type="radio" name="time" value="am">Morning</label><label><input type="radio" name="time" value="pm">Evening</label></form>`);
    expect(forms[0]!.fields.map((field) => [field.label, field.options])).toEqual([["Topic", ["Cups"]], ["time", ["Morning", "Evening"]]]);
  });
});
