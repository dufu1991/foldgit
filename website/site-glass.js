const preferences = [
  matchMedia("(max-width: 860px), (pointer: coarse)"),
  matchMedia("(prefers-reduced-motion: reduce)"),
  matchMedia("(forced-colors: active)")
];
const useGlass = () => preferences.every((preference) => !preference.matches);
const page = document.documentElement;

const buttons = [
  {
    selector: ".btn-glass, .tile-link, .m-section summary",
    props: { pull: false }
  },
  {
    selector: ".btn-primary",
    props: { material: "tinted", pull: false }
  }
];

const copyLabels = {
  zh: { idle: "复制命令", pending: "正在复制", success: "已复制", error: "重试复制" },
  en: { idle: "Copy command", pending: "Copying", success: "Copied", error: "Retry copy" }
};
const copyIcons = {
  idle: "copy",
  pending: "clock",
  success: "check",
  error: "rotate-ccw"
};
const labels = () => copyLabels[page.dataset.lang === "en" ? "en" : "zh"];

const addCopyAction = (command) => {
  const code = command.querySelector("code");
  if (!code) return null;
  const copy = () => navigator.clipboard.writeText(code.textContent.trim());
  const frame = document.createElement("div");
  frame.className = "command-frame";
  const actions = document.createElement("div");
  actions.className = "command-actions";
  const button = document.createElement("button");
  button.type = "button";
  button.className = "command-copy";
  const svgNamespace = "http://www.w3.org/2000/svg";
  const icon = document.createElementNS(svgNamespace, "svg");
  icon.setAttribute("class", "lucide-icon");
  icon.setAttribute("viewBox", "0 0 24 24");
  icon.setAttribute("aria-hidden", "true");
  const glyph = document.createElementNS(svgNamespace, "use");
  icon.append(glyph);
  const status = document.createElement("span");
  status.className = "sr-only";
  status.setAttribute("role", "status");

  let state = "idle";
  let reset = 0;
  const update = () => {
    const label = labels()[state];
    glyph.setAttribute("href", `assets/vendor/lucide.svg?v=5#${copyIcons[state]}`);
    button.setAttribute("aria-label", label);
    button.title = label;
    status.textContent = state === "idle" ? "" : label;
  };
  const showResult = (result) => {
    state = result;
    update();
    reset = window.setTimeout(() => {
      state = "idle";
      update();
    }, 1800);
  };
  button.addEventListener("click", () => {
    if (state === "pending") return;
    clearTimeout(reset);
    state = "pending";
    update();
    copy().then(() => showResult("success"), () => showResult("error"));
  });

  button.append(icon);
  actions.append(button, status);
  command.before(frame);
  frame.append(command, actions);
  update();
  return update;
};

const commandLabelUpdates = navigator.clipboard
  ? [...document.querySelectorAll("pre.cmd")].map(addCopyAction).filter(Boolean)
  : [];

const syncBackdropColors = () => {
  const bands = document.querySelector(".bands");
  if (!bands) return;
  const tokens = [...bands.querySelectorAll("stop")]
    .map((stop) => stop.style.stopColor.match(/^var\((--[\w-]+)\)$/)?.[1])
    .filter(Boolean);
  const update = () => {
    const theme = getComputedStyle(page);
    // Inline the gradient variables so the renderer's standalone SVG clone can still resolve them.
    tokens.forEach((token) => bands.style.setProperty(token, theme.getPropertyValue(token).trim()));
    bands.style.color = theme.getPropertyValue("--text").trim();
  };
  update();
  new MutationObserver(update).observe(page, { attributes: true, attributeFilter: ["data-scheme"] });
};

const mountGlass = ({ createElement, createPortal, createRoot, GlassCard, GlassLayer, GlassLens }) => {
  syncBackdropColors();
  const root = createRoot(document.createDocumentFragment());
  const layers = new Map();
  const mounted = new Set();
  const selectionWatcher = new MutationObserver(() => render());
  const register = (host, component) => {
    const key = "surface-" + layers.size;
    layers.set(host, () => createPortal(component(), host, key));
  };

  const buttonLayers = document.querySelector(".hero") ? [] : buttons;
  buttonLayers.forEach(({ selector, props }) => {
    document.querySelectorAll(selector).forEach((host) => {
      host.setAttribute("data-glass-host", "");
      register(host, () => createElement(GlassLayer, props));
    });
  });
  document.querySelectorAll("[data-glass-card]").forEach((host) => {
    // Keep the native card's text and controls out of its own backdrop image.
    host.setAttribute("data-glass-skip", "");
    register(host, () => createElement(GlassCard, { className: "frosted-card-layer", "aria-hidden": true }));
  });
  document.querySelectorAll("[data-glass-value]").forEach((host) => {
    host.setAttribute("data-glass-host", "");
    register(host, () => createElement(GlassLens, { value: host.dataset.glassValue }));
    selectionWatcher.observe(host, { attributes: true, attributeFilter: ["data-glass-value"] });
  });

  const render = () => {
    if (!useGlass()) {
      root.render(null);
      return;
    }

    root.render([...mounted].map((host) => layers.get(host)()));
  };

  // Lazy-mount each surface once as it nears the viewport so scroll doesn't thrash portals.
  const visibility = new IntersectionObserver((entries) => {
    let added = false;
    entries.forEach(({ target, isIntersecting }) => {
      if (!isIntersecting || mounted.has(target)) return;
      mounted.add(target);
      visibility.unobserve(target);
      added = true;
    });
    if (added) render();
  }, { rootMargin: "160px" });
  layers.forEach((_, host) => visibility.observe(host));
  preferences.forEach((preference) => preference.addEventListener("change", render));
  render();
};

new MutationObserver(() => commandLabelUpdates.forEach((update) => update()))
  .observe(page, { attributes: true, attributeFilter: ["data-lang"] });

if (window.WebGL2RenderingContext && window.IntersectionObserver && window.ResizeObserver && window.CSS?.supports?.("selector(:has(*))")) {
  let loading = false;
  const load = () => {
    if (loading || !useGlass()) return;
    loading = true;
    preferences.forEach((preference) => preference.removeEventListener("change", load));
    import("./assets/vendor/liquid-glass.js?v=54339a3-4").then(mountGlass, (error) => {
      console.warn("[site-glass] Failed to initialize liquid glass:", error);
    });
  };
  preferences.forEach((preference) => preference.addEventListener("change", load));
  if (window.requestIdleCallback) requestIdleCallback(load, { timeout: 1200 });
  else window.addEventListener("load", load, { once: true });
}
