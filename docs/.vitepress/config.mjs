import { defineConfig } from "vitepress";
import { writeFileSync } from "node:fs";
import { join } from "node:path";
import { withMermaid } from "vitepress-plugin-mermaid";

// Docs are served from the subdomain root by default. For a legacy GitHub
// Pages project URL (/<repo>/), set DOCS_BASE to that path explicitly.
function normalizeBase(value) {
  const trimmed = String(value || "").trim();
  if (!trimmed || trimmed === "/") return "/";
  return `/${trimmed.replace(/^\/+|\/+$/g, "")}/`;
}
const base = normalizeBase(process.env.DOCS_BASE || "/");

// Canonical public origin. Default to the custom docs domain; override with
// DOCS_URL for previews or when serving from a legacy GitHub Pages project URL.
const siteUrl = (process.env.DOCS_URL || "https://zync.zerolabz.in/").replace(
  /\/?$/,
  "/",
);
const siteName = "Zync";
const siteDescription =
  "Zync is a lightweight local remote desktop server for Linux GNOME Wayland and macOS (experimental): one small Zig binary streams H.264 over HTTPS to any browser on your LAN.";
const defaultOgImage = {
  path: "og-image.png",
  alt: "Zync: a minimal remote desktop server in Zig for Linux and macOS",
};
const pageOgImages = {
  "macos.md": {
    path: "og-macos.png",
    alt: "Zync macOS support (experimental): ScreenCaptureKit capture, VideoToolbox H.264, CGEvent input, and OpenDirectory login in one small Zig binary.",
  },
};
const googleSiteVerification = process.env.GOOGLE_SITE_VERIFICATION;
const repoUrl = "https://github.com/im-ng/zync";

function canonicalUrl(page) {
  if (page === "index.md") return siteUrl;
  let path = page.replace(/\.md$/, "");
  if (path.endsWith("/index")) path = path.slice(0, -"index".length);
  return `${siteUrl}${path}.html`;
}

export default withMermaid(
  defineConfig({
    title: "Zync.",
    titleTemplate: ":title | Zync",
    description: siteDescription,
    base,
    lang: "en-US",
    // Keep the generated site copy (start.md) as the only published hub page,
    // and do not render Markdown files under public/ as extra HTML pages.
    srcExclude: ["README.md", "public/**"],
    lastUpdated: true,
    sitemap: {
      hostname: siteUrl,
    },
    // roadmap.md is gitignored and may not exist in every checkout; links to
    // repository files like it are intentional outside the built site.
    ignoreDeadLinks: true,
    head: [
      ["link", { rel: "icon", href: `${base}zync.png`, type: "image/png" }],
      ["link", { rel: "apple-touch-icon", href: `${base}zync.png` }],
      ["link", { rel: "stylesheet", href: `${base}fonts/fonts.css` }],
      [
        "meta",
        {
          name: "robots",
          content:
            "index, follow, max-image-preview:large, max-snippet:-1, max-video-preview:-1",
        },
      ],
      ["meta", { name: "author", content: "im-ng" }],
      ["meta", { property: "og:site_name", content: siteName }],
      ["meta", { property: "og:locale", content: "en_US" }],
      ...(googleSiteVerification
        ? [
            [
              "meta",
              {
                name: "google-site-verification",
                content: googleSiteVerification,
              },
            ],
          ]
        : []),
    ],
    transformHead({ page, title, description }) {
      const canonical = canonicalUrl(page);
      const pageDescription = description || siteDescription;
      const ogType = page === "index.md" ? "website" : "article";
      const ogImage = pageOgImages[page] || defaultOgImage;
      const ogImageUrl = `${siteUrl}${ogImage.path}`;
      const jsonLd = {
        "@context": "https://schema.org",
        "@graph": [
          {
            "@type": "WebSite",
            "@id": `${siteUrl}#website`,
            url: siteUrl,
            name: siteName,
            description: siteDescription,
            inLanguage: "en-US",
            publisher: { "@id": `${siteUrl}#organization` },
          },
          {
            "@type": "Organization",
            "@id": `${siteUrl}#organization`,
            name: "im-ng",
            url: "https://github.com/im-ng",
            sameAs: [repoUrl],
          },
          {
            "@type": "SoftwareApplication",
            "@id": `${siteUrl}#software`,
            name: siteName,
            alternateName: "zync",
            description: siteDescription,
            applicationCategory: "UtilitiesApplication",
            operatingSystem: "Linux (GNOME Wayland), macOS (experimental)",
            softwareVersion: "0.2.0",
            url: siteUrl,
            codeRepository: repoUrl,
            license: "https://www.apache.org/licenses/LICENSE-2.0",
            offers: { "@type": "Offer", price: "0", priceCurrency: "USD" },
            featureList: [
              "GNOME Wayland screen capture through portals and PipeWire (Linux)",
              "Experimental native macOS backend with ScreenCaptureKit, VideoToolbox, CGEvent and OpenDirectory",
              "H.264 video over an HTTPS WebSocket",
              "OpenH264 CPU H.264 by default, plus direct VA-API or dynamically loaded NVENC (Linux), or VideoToolbox (macOS)",
              "Browser client using WebCodecs with no client install",
              "Explicit two-way text clipboard sync between viewer and desktop (32 KiB)",
              "PAM login on Linux, OpenDirectory login on macOS, and mkcert HTTPS",
            ],
          },
          {
            "@type": "WebPage",
            "@id": `${canonical}#webpage`,
            url: canonical,
            name: title,
            description: pageDescription,
            isPartOf: { "@id": `${siteUrl}#website` },
            about: { "@id": `${siteUrl}#software` },
            inLanguage: "en-US",
          },
        ],
      };

      return [
        ["link", { rel: "canonical", href: canonical }],
        ["meta", { property: "og:type", content: ogType }],
        ["meta", { property: "og:title", content: title }],
        ["meta", { property: "og:description", content: pageDescription }],
        ["meta", { property: "og:url", content: canonical }],
        ["meta", { name: "twitter:title", content: title }],
        ["meta", { name: "twitter:description", content: pageDescription }],
        ["meta", { name: "twitter:url", content: canonical }],
        ["meta", { property: "og:image", content: ogImageUrl }],
        ["meta", { property: "og:image:type", content: "image/png" }],
        ["meta", { property: "og:image:width", content: "1200" }],
        ["meta", { property: "og:image:height", content: "630" }],
        ["meta", { property: "og:image:alt", content: ogImage.alt }],
        ["meta", { name: "twitter:card", content: "summary_large_image" }],
        ["meta", { name: "twitter:image", content: ogImageUrl }],
        ["meta", { name: "twitter:image:alt", content: ogImage.alt }],
        [
          "script",
          { type: "application/ld+json" },
          JSON.stringify(jsonLd).replace(/</g, "\\u003c"),
        ],
      ];
    },
    markdown: {
      theme: { light: "catppuccin-latte", dark: "catppuccin-mocha" },
    },
    buildEnd(siteConfig) {
      // Keep the sitemap URL aligned with DOCS_URL/custom subdomains.
      writeFileSync(
        join(siteConfig.outDir, "robots.txt"),
        `User-agent: *\nAllow: /\n\nSitemap: ${siteUrl}sitemap.xml\n`,
      );
    },
    themeConfig: {
      nav: [
        { text: "Home", link: "/" },
        { text: "Start here", link: "/start" },
        { text: "Guide", link: "/guide" },
        { text: "API", link: "/api" },
        { text: "Experimental", link: "/experimental" },
        { text: "Architecture", link: "/architecture" },
        { text: "Operations", link: "/operations" },
        { text: "Roadmap", link: "/roadmap" },
      ],
      sidebar: [
        { text: "Home", link: "/" },
        { text: "Start here", link: "/start" },
        { text: "Guide", link: "/guide" },
        { text: "API", link: "/api" },
        { text: "Experimental", link: "/experimental" },
        {
          text: "In depth",
          items: [
            { text: "Architecture", link: "/architecture" },
            { text: "Decisions", link: "/decisions" },
            { text: "Limitations", link: "/limitations" },
            { text: "Third-party licenses", link: "/licenses" },
            { text: "Operations", link: "/operations" },
            { text: "Testing on VMs", link: "/testing-vms" },
            { text: "macOS", link: "/macos" },
            { text: "Examples", link: "/examples" },
            { text: "Roadmap", link: "/roadmap" },
            {
              text: "Release notes",
              items: [
                { text: "v0.2.0 — macOS support", link: "/release-notes/v0.2.0" },
                { text: "v0.1.0 — Linux", link: "/release-notes/v0.1.0" },
              ],
            },
            { text: "Changelog", link: "/changelog" },
          ],
        },
      ],
      socialLinks: [{ icon: "github", link: repoUrl }],
    },
  }),
);
