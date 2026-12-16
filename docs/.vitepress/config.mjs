import { defineConfig } from "vitepress";
import { withMermaid } from "vitepress-plugin-mermaid";

// DOCS_BASE wins when hosting under a subpath. Otherwise derive the Pages
// subpath from GITHUB_REPOSITORY; plain local builds stay at "/".
const repoBase = process.env.GITHUB_REPOSITORY
  ? `/${process.env.GITHUB_REPOSITORY.split("/")[1]}/`
  : null;
const base = process.env.DOCS_BASE || repoBase || "/";

export default withMermaid(
  defineConfig({
    title: "Zync.",
    description: "A local remote desktop server on the web.",
    base,
    // roadmap.md is gitignored and may not exist in every checkout; links to
    // repository files like it are intentional outside the built site.
    ignoreDeadLinks: true,
    head: [
      ["link", { rel: "icon", href: `${base}favicon.svg` }],
      ["link", { rel: "stylesheet", href: `${base}fonts/fonts.css` }],
    ],
    markdown: {
      theme: { light: "catppuccin-latte", dark: "catppuccin-mocha" },
    },
    themeConfig: {
      nav: [
        { text: "Home", link: "/" },
        { text: "Start here", link: "/start" },
        { text: "Guide", link: "/guide" },
        { text: "API", link: "/api" },
        { text: "Architecture", link: "/architecture" },
        { text: "Operations", link: "/operations" },
        { text: "Roadmap", link: "/roadmap" },
      ],
      sidebar: [
        { text: "Home", link: "/" },
        { text: "Start here", link: "/start" },
        { text: "Guide", link: "/guide" },
        { text: "API", link: "/api" },
        {
          text: "In depth",
          items: [
            { text: "Architecture", link: "/architecture" },
            { text: "Decisions", link: "/decisions" },
            { text: "Limitations", link: "/limitations" },
            { text: "Operations", link: "/operations" },
            { text: "Testing on VMs", link: "/testing-vms" },
            { text: "macOS", link: "/macos" },
            { text: "Roadmap", link: "/roadmap" },
          ],
        },
      ],
      socialLinks: [
        { icon: "github", link: `https://github.com/im-ng/zync` },
      ],
    },
  }),
);
