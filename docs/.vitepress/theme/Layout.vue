<script setup>
import { onMounted, onUnmounted, watch } from "vue";
import { useRoute, useData } from "vitepress";
import DefaultTheme from "vitepress/theme";
import SiteFooter from "./components/SiteFooter.vue";

const { Layout } = DefaultTheme;
const route = useRoute();
const { site } = useData();

// Mermaid diagrams render asynchronously, so a delegated document click
// handler works regardless of when the SVG appears or how often it changes.
let zoomKeydownHandler = null;
let zoomReturnFocus = null;

function closeDiagramZoom() {
  document.querySelector(".z-mermaid-zoom")?.remove();
  document.body.style.overflow = "";
  if (zoomKeydownHandler) {
    document.removeEventListener("keydown", zoomKeydownHandler);
    zoomKeydownHandler = null;
  }
  if (zoomReturnFocus && typeof zoomReturnFocus.focus === "function") {
    zoomReturnFocus.focus();
  }
  zoomReturnFocus = null;
}

function openDiagramZoom(svg, trigger) {
  closeDiagramZoom();
  const overlay = document.createElement("div");
  overlay.className = "z-mermaid-zoom";
  overlay.setAttribute("role", "dialog");
  overlay.setAttribute("aria-modal", "true");
  overlay.setAttribute("aria-label", "Enlarged diagram");

  const close = document.createElement("button");
  close.className = "z-mermaid-zoom-close";
  close.type = "button";
  close.setAttribute("aria-label", "Close diagram");
  close.textContent = "×";

  const canvas = document.createElement("div");
  canvas.className = "z-mermaid-zoom-canvas";
  const clone = svg.cloneNode(true);
  clone.removeAttribute("width");
  clone.removeAttribute("height");
  clone.removeAttribute("style");
  canvas.appendChild(clone);

  close.addEventListener("click", closeDiagramZoom);
  overlay.addEventListener("click", (event) => {
    if (event.target === overlay || event.target === canvas) closeDiagramZoom();
  });

  overlay.appendChild(close);
  overlay.appendChild(canvas);
  document.body.appendChild(overlay);
  document.body.style.overflow = "hidden";
  zoomReturnFocus = trigger;
  close.focus();
  zoomKeydownHandler = (event) => {
    if (event.key === "Escape") closeDiagramZoom();
  };
  document.addEventListener("keydown", zoomKeydownHandler);
}

function onDiagramClick(event) {
  if (window.getSelection()?.toString()) return;
  const target = event.target;
  const host = target?.closest?.(".mermaid");
  if (!host) return;
  const svg = host.querySelector("svg");
  if (!svg) return;
  event.preventDefault();
  openDiagramZoom(svg, host);
}

// Home is where route.path equals the site base, so the wordmark dot blinks
// on the index page only, matching the zero-docs theme.
const isHome = () => route.path === site.value.base || route.path === site.value.base + "index.html";
const syncHome = () => {
  if (typeof document === "undefined") return;
  document.documentElement.classList.toggle("is-home", isHome());
};
syncHome();
watch(() => route.path, syncHome);

// Color the trailing dot of the "Zync" navbar wordmark, mirroring the
// zero-docs theme: the plain title text comes from config, and the dot is
// wrapped here so CSS can color it.
onMounted(() => {
  const el = document.querySelector(".VPNavBarTitle .title");
  const span = el && el.querySelector("span");
  if (span && span.textContent && span.textContent.endsWith(".") && !span.querySelector(".nav-dot")) {
    span.innerHTML = span.textContent.slice(0, -1) + '<span class="nav-dot">.</span>';
  }
  document.addEventListener("click", onDiagramClick);
});

onUnmounted(() => {
  document.removeEventListener("click", onDiagramClick);
  closeDiagramZoom();
});
</script>

<template>
  <Layout>
    <template #layout-bottom>
      <SiteFooter />
    </template>
  </Layout>
</template>
