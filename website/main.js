(function () {
  "use strict";

  var root = document.documentElement;
  var dict = window.FOLDGIT_I18N || { en: {}, zh: {} };
  var darkQuery = window.matchMedia("(prefers-color-scheme: dark)");
  const motionQuery = window.matchMedia("(prefers-reduced-motion: reduce)");
  var reduceMotion = motionQuery.matches;
  const glassGroups = document.querySelectorAll("[data-glass-value]");
  const shotViews = document.querySelector(".stage-views");

  function store(key, value) {
    try { localStorage.setItem(key, value); } catch (e) {}
  }
  function clamp(v, lo, hi) { return Math.min(hi, Math.max(lo, v)); }
  const setStyle = (element, name, value) => {
    if (element.style.getPropertyValue(name) !== value) element.style.setProperty(name, value);
  };

  // ---------------------------------------------------------------- language
  var i18nNodes = Array.prototype.slice.call(document.querySelectorAll("[data-i18n]"));
  i18nNodes.forEach(function (el) { el.__zh = el.innerHTML; });
  var metaDescription = document.querySelector('meta[name="description"]');

  function lang() { return root.dataset.lang === "en" ? "en" : "zh"; }

  function applyLanguage() {
    var l = lang();
    var table = dict[l] || {};
    i18nNodes.forEach(function (el) {
      var key = el.getAttribute("data-i18n");
      const content = l === "zh" ? el.__zh : (table[key] || el.__zh);
      if (el.innerHTML !== content) el.innerHTML = content;
    });
    root.lang = l === "zh" ? "zh-CN" : "en";
    glassGroups.forEach((group) => group.setAttribute("aria-label", l === "zh" ? group.dataset.labelZh : group.dataset.labelEn));
    if (tocClose) tocClose.setAttribute("aria-label", l === "zh" ? tocClose.dataset.labelZh : tocClose.dataset.labelEn);
    labelThemeButton();
    if (table["meta.title"]) document.title = table["meta.title"];
    if (table["meta.description"] && metaDescription) metaDescription.setAttribute("content", table["meta.description"]);
    updateShot();
    scheduleMeasure();
  }

  // ---------------------------------------------------------------- glass segmented controls
  const selectGlassOption = (group, value) => {
    group.querySelectorAll(".glass-option").forEach((button) => {
      const selected = button.dataset.view === value;
      button.setAttribute("aria-checked", String(selected));
      button.tabIndex = selected ? 0 : -1;
      button.querySelector(".glass-option-highlight").toggleAttribute("data-glass-highlight", selected);
    });
    group.dataset.glassValue = value;
  };

  const bindGlassGroup = (group, select) => {
    const buttons = [...group.querySelectorAll(".glass-option")];
    buttons.forEach((button) => button.addEventListener("click", () => select(button.dataset.view)));
    group.addEventListener("keydown", (event) => {
      const directions = { ArrowLeft: -1, ArrowUp: -1, ArrowRight: 1, ArrowDown: 1 };
      const direction = directions[event.key];
      if (!direction || event.altKey || event.ctrlKey || event.metaKey) return;
      const option = event.target instanceof Element ? event.target.closest(".glass-option") : null;
      const current = option ? buttons.indexOf(option) : -1;
      if (current === -1) return;
      const next = buttons[(current + direction + buttons.length) % buttons.length];
      event.preventDefault();
      next.focus({ preventScroll: true });
      select(next.dataset.view);
    });
  };

  const releaseFilter = document.querySelector(".release-filter");
  if (releaseFilter) {
    const releases = [...document.querySelectorAll(".release-list .release")];
    const findLinkedRelease = () => releases.find((release) => location.hash === "#" + release.id);
    const filterReleases = (range) => {
      selectGlassOption(releaseFilter, range);
      releases.forEach((release, index) => { release.hidden = range === "latest" && index > 0; });
    };
    if (releases.length > 1) {
      const linked = findLinkedRelease();
      filterReleases(linked && linked !== releases[0] ? "all" : releaseFilter.dataset.glassValue);
      releaseFilter.hidden = false;
      bindGlassGroup(releaseFilter, filterReleases);
      window.addEventListener("hashchange", () => {
        const linked = findLinkedRelease();
        if (!linked?.hidden) return;
        filterReleases("all");
        linked.scrollIntoView();
      });
    }
  }

  // Chinese for any zh-* browser language, English for everything else.
  function browserLang() {
    var list = navigator.languages && navigator.languages.length ? navigator.languages : [navigator.language || ""];
    return String(list[0]).toLowerCase().indexOf("zh") === 0 ? "zh" : "en";
  }

  document.getElementById("lang-toggle").addEventListener("click", function () {
    root.dataset.lang = lang() === "zh" ? "en" : "zh";
    // Choosing the browser's own language again drops the override.
    store("foldgit.lang", root.dataset.lang === browserLang() ? "" : root.dataset.lang);
    applyLanguage();
  });

  const comparisonControls = document.getElementById("tool-comparison-controls");
  if (comparisonControls) {
    const table = document.getElementById("tool-comparison-matrix");
    const scrollArea = table.parentElement;
    const scrollHint = document.getElementById("tool-comparison-hint");
    const productOptions = document.getElementById("tool-comparison-products");
    const optionMark = document.getElementById("tool-comparison-option-mark").content.firstElementChild;
    const rows = [...table.rows];
    const selectableHeaders = table.tHead.rows[0].querySelectorAll("th[data-product]:not([data-reference])");
    const compactComparison = matchMedia("(max-width: 640px)").matches;
    const selectableColumns = [...selectableHeaders].map((header, index) => {
      const input = document.createElement("input");
      input.type = "checkbox";
      input.value = header.dataset.product;
      input.defaultChecked = compactComparison ? index === 0 : header.hasAttribute("data-default");
      input.className = "sr-only";
      const label = document.createElement("label");
      label.className = "btn-glass tool-comparison-option";
      const mark = optionMark.cloneNode(true);
      const name = document.createElement("span");
      name.textContent = header.textContent.trim();
      label.append(input, mark, name);
      productOptions.append(label);
      return { input, label, cells: rows.map((row) => row.cells[header.cellIndex]) };
    });
    const maxSelectedProducts = 4;
    const selectedInputs = new Set();

    const updateScrollHint = () => {
      scrollHint.hidden = scrollArea.scrollWidth <= scrollArea.clientWidth;
    };

    const updateComparison = () => {
      for (const { input } of selectableColumns) {
        if (input.checked) selectedInputs.add(input);
        else selectedInputs.delete(input);
      }

      while (selectedInputs.size > maxSelectedProducts) {
        const oldest = selectedInputs.values().next().value;
        oldest.checked = false;
        selectedInputs.delete(oldest);
      }

      for (const { input, label, cells } of selectableColumns) {
        label.classList.toggle("is-selected", input.checked);
        for (const cell of cells) cell.hidden = !input.checked;
      }

      setStyle(table, "--visible-products", String(selectedInputs.size + 1));
      scrollArea.scrollLeft = 0;
      updateScrollHint();
    };

    comparisonControls.addEventListener("change", updateComparison);
    table.dataset.comparisonReady = "";
    updateComparison();
    comparisonControls.hidden = false;
    if ("ResizeObserver" in window) new ResizeObserver(updateScrollHint).observe(scrollArea);

    const sizeInfo = table.querySelector(".tool-comparison-size-info");
    const sizeTip = sizeInfo?.querySelector("[popover]");
    if (typeof sizeTip?.showPopover === "function" && CSS.supports("position-area", "block-start span-inline-end")) {
      const sizeTrigger = sizeInfo.querySelector("button");
      let openedByHover = false;
      sizeInfo.addEventListener("pointerenter", (event) => {
        if (event.pointerType !== "mouse" || sizeTip.matches(":popover-open")) return;
        sizeTip.showPopover({ source: sizeTrigger });
        openedByHover = true;
      });
      sizeInfo.addEventListener("pointerleave", () => {
        if (openedByHover) sizeTip.hidePopover();
      });
      sizeTrigger.addEventListener("click", (event) => {
        if (!openedByHover) return;
        event.preventDefault();
        openedByHover = false;
      });
      sizeTip.addEventListener("beforetoggle", (event) => {
        if (event.newState === "closed") openedByHover = false;
      });
    }
  }

  // ---------------------------------------------------------------- appearance
  function scheme() {
    if (root.dataset.theme === "light" || root.dataset.theme === "dark") return root.dataset.theme;
    return darkQuery.matches ? "dark" : "light";
  }
  var favicons = document.querySelectorAll('link[rel="icon"]');

  function applyScheme() {
    var dark = scheme() === "dark";
    root.dataset.scheme = dark ? "dark" : "light";
    root.dataset.mode = mode();
    labelThemeButton();
    // The page toggle can differ from the system, so favicons follow the page rather than their media queries.
    Array.prototype.forEach.call(favicons, function (link) {
      link.removeAttribute("media");
      link.href = dark ? "assets/favicon-dark.png" : "assets/favicon.png";
    });
    updateShot();
  }
  var modeTitles = {
    zh: { auto: "外观：自动", light: "外观：浅色", dark: "外观：深色" },
    en: { auto: "Appearance: Automatic", light: "Appearance: Light", dark: "Appearance: Dark" }
  };
  var themeButton = document.getElementById("theme-toggle");

  function mode() { return root.dataset.theme === "light" || root.dataset.theme === "dark" ? root.dataset.theme : "auto"; }
  function labelThemeButton() {
    var title = modeTitles[lang()][mode()];
    themeButton.title = title;
    themeButton.setAttribute("aria-label", title);
  }

  themeButton.addEventListener("click", () => {
    const next = scheme() === "dark" ? "light" : "dark";
    const change = () => {
      if (next === (darkQuery.matches ? "dark" : "light")) delete root.dataset.theme;
      else root.dataset.theme = next;
      store("foldgit.theme", root.dataset.theme || "");
      applyScheme();
    };
    if (shotViews && !reduceMotion && document.startViewTransition) document.startViewTransition(change);
    else change();
  });
  if (darkQuery.addEventListener) darkQuery.addEventListener("change", applyScheme);

  // ---------------------------------------------------------------- screenshot
  const stage = document.getElementById("stage");
  const shotWindow = document.getElementById("shot-window");
  const shotDialog = document.getElementById("shot-dialog");
  const brewDialog = document.getElementById("brew-dialog");
  const shotBase = (view) => `assets/screenshots/${view}-${lang()}-${scheme()}`;
  const shotVersion = "?v=20261214-1";
  const loadShot = (view) => {
    const layer = stage.querySelector(`[data-perspective="${view}"]`);
    const base = shotBase(view);
    if (layer.dataset.source !== base) {
      layer.dataset.source = base;
      // Size the mobile image for the magnified detail so both layers reuse the same resource.
      const candidates = [
        base + "-960.webp" + shotVersion + " 960w",
        base + "-1280.webp" + shotVersion + " 1280w",
        base + ".webp" + shotVersion + " 1920w"
      ].join(", ");
      layer.querySelectorAll("img").forEach((image) => {
        image.sizes = "(max-width: 720px) 248vw, (max-width: 1488px) 80vw, 1190px";
        image.srcset = candidates;
        image.src = base + ".webp" + shotVersion;
      });
    }
    return layer.querySelector("img");
  };

  const updateShot = () => {
    if (!stage) return;
    const view = stage.dataset.view;
    loadShot(view);
    const labels = dict[lang()];
    if (labels["shot.zoom"]) {
      shotWindow.setAttribute("aria-label", labels["shot.zoom"] + " · " + labels["shot." + view + ".alt"]);
    }
    if (shotDialog.open) {
      shotDialog.querySelector("img").src = shotBase(view) + "@2x.webp" + shotVersion;
    }
  };

  if (stage) {
    const git = stage.querySelector('[data-perspective="commit"]');
    const source = stage.querySelector('[data-perspective="directory"]');
    const lens = shotWindow.querySelector(".shot-lens");
    lens.style.clipPath = "url(#shot-lens-clip)";
    const wave = shotWindow.querySelector(".shot-wave");
    const gitClip = wave.querySelector("#shot-git-clip path");
    const sourceClip = wave.querySelector("#shot-source-clip path");
    const rim = wave.querySelector(".wave-rim");
    const glass = wave.querySelector(".wave-glass");
    let phase = 0;
    let waveFrame = 0;
    let lastTime = 0;
    let selection = 0;

    // A shared Bézier boundary keeps the glass rim aligned with both screenshots.
    // The control points drift as the crest travels down the window.
    const drawWave = () => {
      const t = (1 - Math.cos(Math.PI * phase)) / 2;
      const strength = Math.sin(Math.PI * t);
      const x = 1000 * t;
      const bend = strength * (180 - 100 * t);
      const tail = strength * (80 + 110 * t);
      const middle = x + (t - 0.5) * 140 * strength;
      const top = x + 24 * strength;
      const bottom = x - 32 * strength;
      const curve = `M${top} 0 C${x + bend} 180 ${middle + 105 * strength} 340 ${middle} 500
        S${x - tail} 840 ${bottom} 1000`;
      sourceClip.setAttribute("d", `${curve} V1200 H-200 V-200 H${top} Z`);
      gitClip.setAttribute("d", `${curve} V1200 H1200 V-200 H${top} Z`);
      rim.setAttribute("d", curve);
      glass.setAttribute("d", `${curve} C${x - tail * 1.38} 840 ${middle - 140 * strength} 660 ${middle - 22 * strength} 500
        S${x + bend * 0.55} 180 ${top} 0 Z`);
      lens.firstElementChild.style.transformOrigin = `${t * 100}% 50%`;
      wave.style.opacity = String(Math.min(1, strength * 3));
    };

    const finishWave = () => {
      cancelAnimationFrame(waveFrame);
      waveFrame = 0;
      phase = stage.dataset.view === "directory" ? 1 : 0;
      shotWindow.classList.remove("is-switching");
      git.style.removeProperty("clip-path");
      source.style.removeProperty("clip-path");
      lens.replaceChildren();
      wave.style.opacity = "0";
    };

    const advanceWave = (time) => {
      const target = stage.dataset.view === "directory" ? 1 : 0;
      const delta = Math.max(0, time - lastTime) / 580;
      lastTime = time;
      phase = clamp(phase + (target ? delta : -delta), 0, 1);
      if (phase === target || reduceMotion || document.hidden) {
        finishWave();
        return;
      }
      drawWave();
      waveFrame = requestAnimationFrame(advanceWave);
    };

    const selectView = async (view) => {
      const request = ++selection;
      selectGlassOption(shotViews, view);
      if (view === stage.dataset.view) return;
      const image = loadShot(view);
      const base = shotBase(view);
      const loaded = await image.decode().then(() => true, () => false);
      if (request !== selection) return;
      if (!loaded || shotBase(view) !== base) {
        if (!loaded) delete image.parentElement.dataset.source;
        selectGlassOption(shotViews, stage.dataset.view);
        return;
      }
      stage.dataset.view = view;
      updateShot();
      if (reduceMotion || document.hidden || !CSS.supports("clip-path", "url(#shot-git-clip)")) {
        finishWave();
        return;
      }
      // When the user reverses mid-sweep, keep the current phase and invert the velocity.
      if (waveFrame) return;
      // Magnify only the narrow ribbon, reusing the already decoded responsive images.
      lens.replaceChildren(source.cloneNode(true));
      git.style.clipPath = "url(#shot-git-clip)";
      source.style.clipPath = "url(#shot-source-clip)";
      shotWindow.classList.add("is-switching");
      drawWave();
      lastTime = performance.now();
      waveFrame = requestAnimationFrame(advanceWave);
    };
    bindGlassGroup(shotViews, selectView);
    motionQuery.addEventListener("change", () => {
      if (motionQuery.matches) finishWave();
    });
    document.addEventListener("visibilitychange", () => {
      if (document.hidden) finishWave();
    });
    const sourceOption = shotViews.querySelector('[data-view="directory"]');
    sourceOption.addEventListener("pointerenter", () => loadShot("directory"));
    sourceOption.addEventListener("focus", () => loadShot("directory"));

    const brewOpen = document.getElementById("brew-open");
    brewOpen.setAttribute("aria-haspopup", "dialog");
    brewOpen.addEventListener("click", (event) => {
      if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
      event.preventDefault();
      brewDialog.showModal();
    });
    shotWindow.addEventListener("click", () => {
      const view = stage.dataset.view;
      const full = shotDialog.querySelector("img");
      full.alt = dict[lang()]["shot." + view + ".alt"];
      full.src = shotBase(view) + "@2x.webp" + shotVersion;
      document.getElementById("shot-caption").textContent = shotViews.querySelector(`[data-view="${view}"]`).textContent.trim();
      shotDialog.showModal();
      const scroller = shotDialog.querySelector(".shot-scroll");
      const left = view === "directory" ? scroller.scrollWidth * 0.31 : (scroller.scrollWidth - scroller.clientWidth) / 2;
      scroller.scrollTo({ top: 0, left });
    });
    [brewDialog, shotDialog].forEach((dialog) => {
      dialog.addEventListener("click", (event) => {
        if (event.target !== dialog) return;
        const rect = dialog.getBoundingClientRect();
        if (event.clientX < rect.left || event.clientX > rect.right ||
            event.clientY < rect.top || event.clientY > rect.bottom) dialog.close();
      });
    });

    // Measure the stationary parent to avoid feedback from the tilt itself.
    const finePointer = matchMedia("(hover: hover) and (pointer: fine) and (min-width: 861px)");
    shotWindow.addEventListener("pointermove", (event) => {
      if (reduceMotion || !finePointer.matches) return;
      const rect = stage.getBoundingClientRect();
      const x = (event.clientX - rect.left) / rect.width - 0.5;
      const y = (event.clientY - rect.top) / rect.height - 0.5;
      shotWindow.style.transform = `perspective(1600px) rotateX(${-y * 2}deg) rotateY(${x * 2}deg)`;
    });
    shotWindow.addEventListener("pointerleave", () => shotWindow.style.removeProperty("transform"));
    shotWindow.disabled = false;
    stage.classList.add("is-ready");
  }

  // ---------------------------------------------------------------- reveal
  // Keep content visible by default, including when JS or the observer fails.
  if ("IntersectionObserver" in window && !reduceMotion) {
    const observer = new IntersectionObserver((entries) => {
      entries.forEach((entry) => {
        if (!entry.isIntersecting) return;
        entry.target.classList.add("is-in");
        observer.unobserve(entry.target);
      });
    }, { rootMargin: "0px 0px 40px" });
    document.querySelectorAll("[data-reveal]").forEach((element) => observer.observe(element));
  }

  // ---------------------------------------------------------------- fold story
  const foldSection = document.getElementById("fold");
  const foldStage = document.getElementById("fold-stage");
  const canvas = document.getElementById("fs-canvas");
  const steps = [...document.querySelectorAll("#fold-steps li")];
  const rows = [...document.querySelectorAll("#fs-canvas .fs-row")];
  let foldStep = 0;

  // Loose positions for the scattered state, as fractions of the free canvas area.
  const scatter = {
    foldgit: [0.02, 0.0, -6], tide: [0.36, 0.13, 5], pebble: [0.06, 0.3, 3], harbor: [0.38, 0.45, -4],
    lumen: [0.0, 0.6, -3], kite: [0.33, 0.76, 6], moss: [0.08, 0.93, -5]
  };
  const indents = { foldgit: 22, tide: 22, "foldgit-wt": 44, pebble: 22, harbor: 22, lumen: 22, kite: 22, moss: 22, infrequent: 22 };

  const positionRow = (el, s) => {
    el.style.setProperty("--x", (s.x || 0) + "px");
    el.style.setProperty("--y", (s.y || 0) + "px");
    el.style.setProperty("--r", (s.r || 0) + "deg");
    el.style.setProperty("--s", s.s == null ? 1 : s.s);
    el.style.setProperty("--o", s.o == null ? 1 : s.o);
    el.style.setProperty("--fx", (s.fx || 0) + "deg");
    el.style.setProperty("--indent", (s.indent || 0) + "px");
    el.style.setProperty("--i", s.i || 0);
  };

  const layoutFold = (step) => {
    const width = canvas.clientWidth;
    const height = canvas.clientHeight;
    const pitch = Math.min(42, Math.floor(height / 10));
    setStyle(canvas, "--row-height", Math.min(38, pitch - 1) + "px");
    const order = ["studio", "foldgit", "foldgit-wt", "tide", "pebble", "oss", "harbor", "lumen"];
    if (step === 2) order.push("infrequent");
    else order.push("kite", "moss");
    const y = Object.fromEntries(order.map((id, n) => [id, n * pitch]));
    rows.forEach((el) => {
      const id = el.dataset.id;
      el.classList.toggle("is-selected", step >= 1 && id === "foldgit");
      if (step === 0) {
        const p = scatter[id];
        if (p) {
          positionRow(el, { x: p[0] * width, y: 10 + p[1] * (height - 66), r: p[2], i: Object.keys(scatter).indexOf(id) });
        } else {
          positionRow(el, { y: 0, o: 0, s: 0.92, fx: -70 });
        }
        return;
      }
      if (id in y) {
        positionRow(el, { y: y[id], indent: indents[id] || 0, i: order.indexOf(id) });
      } else if (id === "infrequent") {
        positionRow(el, { y: y.lumen + pitch, indent: 22, o: 0, fx: -90 });
      } else {
        // Infrequent repositories fold up into the disclosure row.
        positionRow(el, { y: y.infrequent, indent: 22, o: 0, fx: 80, s: 0.96, i: 2 });
      }
    });
  };

  const setFoldStep = (step) => {
    foldStep = step;
    foldStage.dataset.step = String(step);
    steps.forEach((li, n) => {
      li.classList.toggle("is-active", n === step);
      li.querySelector("button").setAttribute("aria-pressed", String(n === step));
    });
    layoutFold(step);
  };

  // ---------------------------------------------------------------- scroll-linked scenes
  const bands = document.querySelector(".bands");
  const nav = document.querySelector(".nav");
  const toc = document.querySelector(".toc-links");
  const tocAside = document.getElementById("manual-toc");
  const tocToggle = document.getElementById("toc-toggle");
  const tocClose = document.getElementById("toc-close");
  const tocBackdrop = document.getElementById("toc-backdrop");
  const tocAnchors = [...(toc?.querySelectorAll("a") ?? [])]
    .map((link) => ({ link, target: document.getElementById(link.hash.slice(1)) }))
    .filter(({ target }) => target);
  const desktopQuery = window.matchMedia("(min-width: 861px)");
  let geometry = null;
  let measureFrame = 0;
  let animationFrame = 0;
  let foldLayoutDirty = true;
  let activeTocLink = null;
  let tocOpen = false;

  const setTocOpen = (open, { restoreFocus = false } = {}) => {
    if (!tocAside || !tocToggle || !tocBackdrop) return;
    tocOpen = !desktopQuery.matches && Boolean(open);
    tocAside.classList.toggle("is-open", tocOpen);
    tocBackdrop.classList.toggle("is-open", tocOpen);
    document.body.classList.toggle("is-toc-open", tocOpen);
    tocAside.inert = !desktopQuery.matches && !tocOpen;
    tocToggle.setAttribute("aria-expanded", String(tocOpen));
    if (tocOpen) {
      activeTocLink?.scrollIntoView({ block: "nearest" });
      tocClose?.focus({ preventScroll: true });
    } else if (restoreFocus) {
      tocToggle.focus({ preventScroll: true });
    }
  };

  if (tocAside && tocToggle && tocBackdrop) {
    tocToggle.addEventListener("click", () => setTocOpen(!tocOpen));
    tocClose?.addEventListener("click", () => setTocOpen(false, { restoreFocus: true }));
    tocBackdrop.addEventListener("click", () => setTocOpen(false));
    toc?.addEventListener("click", (event) => {
      if (!desktopQuery.matches && event.target instanceof Element && event.target.closest("a")) {
        setTocOpen(false);
      }
    });
    document.addEventListener("keydown", (event) => {
      if (event.key === "Escape" && tocOpen) setTocOpen(false, { restoreFocus: true });
    });
  }

  const updateToc = (scrollY) => {
    const positions = geometry.tocPositions;
    if (!positions.length) return;
    const threshold = scrollY + Math.max(120, geometry.viewportHeight * 0.3);
    let current = positions[0].link;
    for (const { link, top } of positions) {
      if (top > threshold) break;
      current = link;
    }
    if (current === activeTocLink) return;
    let scrollDelta = 0;
    if ((desktopQuery.matches || tocOpen) && toc.scrollHeight > toc.clientHeight) {
      const box = toc.getBoundingClientRect();
      const row = current.getBoundingClientRect();
      if (row.top < box.top) scrollDelta = row.top - box.top;
      else if (row.bottom > box.bottom) scrollDelta = row.bottom - box.bottom;
    }
    activeTocLink?.removeAttribute("aria-current");
    activeTocLink = current;
    current.setAttribute("aria-current", "location");

    // Keep the active chapter in the sidebar without moving the document.
    if (scrollDelta) toc.scrollTop += scrollDelta;
  };

  steps.forEach((li, index) => {
    const button = li.querySelector("button");
    button.disabled = false;
    button.addEventListener("click", () => {
      if (geometry?.foldDistance > 0) {
        const progress = (index + 0.5) / steps.length;
        window.scrollTo({ top: geometry.foldTop + geometry.foldDistance * progress, behavior: "instant" });
      }
      setFoldStep(index);
    });
  });

  const measureGeometry = () => {
    measureFrame = 0;
    const scrollY = window.scrollY;
    const viewportHeight = window.innerHeight;
    const foldRect = foldSection && foldSection.getBoundingClientRect();
    geometry = {
      viewportHeight,
      maxScroll: Math.max(1, document.documentElement.scrollHeight - viewportHeight),
      foldTop: foldRect ? foldRect.top + scrollY : 0,
      foldHeight: foldRect ? foldRect.height : 0,
      foldDistance: foldRect && getComputedStyle(foldStage.parentElement).position === "sticky"
        ? Math.max(0, foldRect.height - viewportHeight) : 0,
      tocPositions: tocAnchors.map(({ link, target }) => ({ link, top: target.getBoundingClientRect().top + scrollY }))
    };
    foldLayoutDirty = true;
    kick();
  };
  const scheduleMeasure = () => {
    if (!measureFrame && !document.hidden) measureFrame = requestAnimationFrame(measureGeometry);
  };

  const frame = () => {
    animationFrame = 0;
    if (!geometry || document.hidden) return;
    const target = window.scrollY;
    updateToc(target);

    if (bands) {
      const parallax = !reduceMotion && desktopQuery.matches;
      const offset = -60 * target / geometry.maxScroll;
      setStyle(bands, "transform", parallax ? "translate3d(0, " + offset.toFixed(2) + "px, 0)" : "none");
    }
    if (nav) nav.classList.toggle("is-compact", target > 40);

    if (foldSection && target + geometry.viewportHeight > geometry.foldTop && target < geometry.foldTop + geometry.foldHeight) {
      if (geometry.foldDistance > 0) {
        const progress = clamp((target - geometry.foldTop) / geometry.foldDistance, 0, 1);
        const step = Math.min(steps.length - 1, Math.floor(progress * steps.length));
        if (step !== foldStep) setFoldStep(step);
        else if (foldLayoutDirty) layoutFold(step);
      } else if (foldLayoutDirty) layoutFold(foldStep);
      foldLayoutDirty = false;
    }
  };
  const kick = () => {
    if (!animationFrame && !document.hidden) animationFrame = requestAnimationFrame(frame);
  };
  window.addEventListener("scroll", kick, { passive: true });
  window.addEventListener("resize", scheduleMeasure, { passive: true });
  desktopQuery.addEventListener("change", () => {
    setTocOpen(false);
    kick();
  });
  motionQuery.addEventListener("change", () => {
    reduceMotion = motionQuery.matches;
    if (reduceMotion) shotWindow?.style.removeProperty("transform");
    scheduleMeasure();
  });
  document.addEventListener("visibilitychange", () => {
    if (document.hidden) {
      cancelAnimationFrame(animationFrame);
      cancelAnimationFrame(measureFrame);
      animationFrame = measureFrame = 0;
    } else {
      scheduleMeasure();
    }
  });
  if ("ResizeObserver" in window) {
    const resizeObserver = new ResizeObserver(scheduleMeasure);
    resizeObserver.observe(document.body);
    if (canvas) resizeObserver.observe(canvas);
  }
  if (document.fonts) document.fonts.ready.then(scheduleMeasure);

  // ---------------------------------------------------------------- start
  applyScheme();
  applyLanguage();
  setTocOpen(false);
  if (foldSection) {
    foldSection.classList.add("is-ready");
    setFoldStep(0);
  }
  scheduleMeasure();
})();
