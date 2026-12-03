const list = document.getElementById("list");
const md = document.getElementById("md");
const body = document.getElementById("body");
const fileEl = document.getElementById("file");
const meta = document.getElementById("meta");
const dl = document.getElementById("dl");
const REPO = "https://github.com/OpenVibes/notessync-ai/blob/main/";
const RAW = "https://raw.githubusercontent.com/OpenVibes/notessync-ai/main/";

let variants = [];
let current = 0;
let view = "rendered";
let theme = "light";
const cache = new Map();
let mermaid = null;

async function getMermaid() {
  if (!mermaid) {
    mermaid = (await import("https://cdn.jsdelivr.net/npm/mermaid@11.6.0/dist/mermaid.esm.min.mjs")).default;
  }
  mermaid.initialize({ startOnLoad: false, theme: theme === "dark" ? "dark" : "default", securityLevel: "strict" });
  return mermaid;
}

// Paths in the READMEs are relative to the repo root. Images we ship on the site; everything else goes to GitHub.
function fixUrl(url, isImage) {
  if (!url || /^([a-z]+:|#|\/\/)/i.test(url)) return url;
  const clean = url.replace(/^\.\//, "");
  const m = clean.match(/^docs\/images\/(.+)$/);
  if (m) return "images/" + m[1];
  if (isImage) return RAW + clean;
  if (clean.startsWith("../../")) return "https://github.com/OpenVibes/notessync-ai/" + clean.slice(6);
  return REPO + clean;
}

function render(text) {
  const html = marked.parse(text, { gfm: true });
  const clean = DOMPurify.sanitize(html, { ADD_TAGS: ["details", "summary"], ADD_ATTR: ["align", "open", "target"] });
  const tpl = document.createElement("template");
  tpl.innerHTML = clean;
  tpl.content.querySelectorAll("img").forEach(img => img.setAttribute("src", fixUrl(img.getAttribute("src"), true)));
  tpl.content.querySelectorAll("source[srcset]").forEach(s => s.setAttribute("srcset", fixUrl(s.getAttribute("srcset"), true)));
  tpl.content.querySelectorAll("a[href]").forEach(a => {
    a.setAttribute("href", fixUrl(a.getAttribute("href"), false));
    if (!a.getAttribute("href").startsWith("#")) a.setAttribute("rel", "noopener");
  });
  const blocks = [];
  tpl.content.querySelectorAll("pre > code.language-mermaid").forEach(code => {
    const div = document.createElement("div");
    div.className = "mermaid";
    div.textContent = code.textContent;
    code.parentElement.replaceWith(div);
    blocks.push(div);
  });
  return { frag: tpl.content, hasMermaid: blocks.length > 0 };
}

async function load(i) {
  const v = variants[i];
  if (!cache.has(v.file)) {
    const r = await fetch("readmes/" + v.file, { cache: "no-cache" });
    cache.set(v.file, r.ok ? await r.text() : null);
  }
  return cache.get(v.file);
}

async function show(i, focus = false) {
  current = i;
  [...list.children].forEach((b, j) => {
    b.setAttribute("aria-pressed", String(j === i));
    if (j === i && focus) b.focus();
  });
  const v = variants[i];
  fileEl.textContent = v.file;
  dl.href = "readmes/" + v.file;
  history.replaceState(null, "", "#" + v.file.replace(/\.md$/, ""));
  const text = await load(i);
  if (current !== i) return;
  if (text == null) {
    md.className = "markdown-body";
    md.textContent = "This version isn't here yet.";
    meta.textContent = "";
    return;
  }
  const words = text.split(/\s+/).filter(Boolean).length;
  meta.textContent = `${text.split("\n").length} lines, about ${words.toLocaleString()} words, ${Math.max(1, Math.round(words / 230))} min read`;
  if (view === "raw") {
    md.className = "";
    md.innerHTML = "";
    const pre = document.createElement("pre");
    pre.className = "raw";
    pre.textContent = text;
    md.appendChild(pre);
    return;
  }
  md.className = "markdown-body";
  const { frag, hasMermaid } = render(text);
  md.replaceChildren(frag);
  if (hasMermaid) {
    try { await (await getMermaid()).run({ nodes: md.querySelectorAll(".mermaid") }); }
    catch (e) { console.warn("mermaid", e); }
  }
}

function setTheme(t) {
  theme = t;
  document.getElementById("gh-light").disabled = t === "dark";
  document.getElementById("gh-dark").disabled = t !== "dark";
  body.classList.toggle("dark", t === "dark");
  document.querySelectorAll("[data-theme]").forEach(b => b.setAttribute("aria-pressed", String(b.dataset.theme === t)));
  show(current);
}

document.querySelectorAll("[data-view]").forEach(b => b.addEventListener("click", () => {
  view = b.dataset.view;
  document.querySelectorAll("[data-view]").forEach(x => x.setAttribute("aria-pressed", String(x === b)));
  show(current);
}));
document.querySelectorAll("[data-theme]").forEach(b => b.addEventListener("click", () => setTheme(b.dataset.theme)));

list.addEventListener("keydown", e => {
  if (!["ArrowDown", "ArrowUp", "ArrowLeft", "ArrowRight"].includes(e.key)) return;
  e.preventDefault();
  const d = e.key === "ArrowDown" || e.key === "ArrowRight" ? 1 : -1;
  show((current + d + variants.length) % variants.length, true);
});

(async () => {
  variants = await (await fetch("readmes/index.json", { cache: "no-cache" })).json();
  variants.forEach((v, i) => {
    const b = document.createElement("button");
    b.type = "button";
    b.innerHTML = `<b></b><span></span>`;
    b.querySelector("b").textContent = v.name;
    b.querySelector("span").textContent = v.style;
    b.addEventListener("click", () => show(i));
    list.appendChild(b);
  });
  const start = variants.findIndex(v => "#" + v.file.replace(/\.md$/, "") === location.hash);
  show(start >= 0 ? start : 0);
})();
