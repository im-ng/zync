<script setup>
import { withBase } from "vitepress/client";
</script>

<template>
  <footer class="site-foot">
    <div class="container foot-grid">
      <span class="foot-brand">Zync<span class="dot">.</span></span>
      <span class="foot-meta">im-ng · Apache 2.0 · Zig 0.17.0</span>
      <span class="foot-links">
        <a href="https://github.com/im-ng/zync" target="_blank" rel="noopener">repo</a>
        <a :href="withBase('/changelog.html')">changelog</a>
      </span>
    </div>
  </footer>
</template>
