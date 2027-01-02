<script setup>
import { onUnmounted, ref } from "vue";
import { withBase } from "vitepress/client";

// A handy-tool landing for Zync: warm, rounded and direct. The hero shows the
// actual product shape (a browser tab looking at the real GNOME desktop), and
// every claim below maps to what this checkout implements today.
const facts = [
  "HTTPS :7731",
  "Linux GNOME Wayland",
  "macOS experimental",
  "OpenH264 / VideoToolbox",
  "PAM / OpenDirectory",
  "no client install",
];

const features = [
  {
    icon: "binary",
    title: "One small binary",
    body: "Linux uses GNOME portals and PipeWire, OpenH264 CPU H.264 by default, optional hardware VA-API/NVENC, VP9/VP8 via libvpx, PAM login, systemd service and tray. The experimental macOS backend uses ScreenCaptureKit, asynchronous VideoToolbox H.264, CGEvent input, OpenDirectory login and a menu-bar app. No GPL codec libraries are linked. Build with Zig 0.17.0.",
  },
  {
    icon: "browser",
    title: "Browser only on the client",
    body: "Frames travel over WebSocket as H.264 (OpenH264 or hardware on Linux, VideoToolbox on macOS) or optional VP9/VP8, and decode with WebCodecs. An experimental JPEG tile mode is there on Linux when built with libturbojpeg. No app, plugin or emulator on the client.",
  },
  {
    icon: "lock",
    title: "Your LAN, your password",
    body: "zync listens on port 7731 and checks your Linux account password through PAM, or your macOS account password through OpenDirectory. HTTPS uses a mkcert certificate; nothing leaves your network.",
  },
  {
    icon: "cursor",
    title: "Real keyboard, mouse and clipboard",
    body: "Type, click, drag, right-click and scroll the remote desktop. Linux uses the RemoteDesktop portal; macOS uses CGEvent. Ctrl+Alt+Shift releases input so your browser gets its keys back. Paste to remote / Copy from remote sync plain-text clipboard (32 KiB).",
  },
];

const steps = [
  {
    id: "cert",
    number: "01",
    title: "Make the HTTPS certificate",
    note: "Run on the Linux or macOS host, once. Copy rootCA.pem from mkcert -CAROOT to each client and trust it.",
    command: "mkcert -install && mkcert -cert-file ~/.config/zync/zync.pem -key-file ~/.config/zync/zync-key.pem 192.168.1.50 localhost 127.0.0.1",
    code: `mkdir -p ~/.config/zync
mkcert -install
mkcert \\
  -cert-file ~/.config/zync/zync.pem \\
  -key-file ~/.config/zync/zync-key.pem \\
  192.168.1.50 localhost 127.0.0.1`,
  },
  {
    id: "build",
    number: "02",
    title: "Build and start it",
    note: "Linux: install the desktop libraries, build with Zig 0.17.0, then run zync inside your GNOME Wayland session, or build a Debian package with scripts/build-deb.sh. macOS (experimental): install Xcode Command Line Tools and OpenSSL, run zig build, or build a local test DMG with scripts/build-macos-dmg.sh. Official macOS binary distribution waits for Apple Developer signing/notarization.",
    command: "zig build -Doptimize=ReleaseFast && ./zig-out/bin/zync",
    code: `sudo apt-get install -y \\
  libpipewire-0.3-dev libspa-0.2-dev \\
  libpam0g-dev libssl-dev libvpx-dev libopenh264-dev \\
  libva-dev libturbojpeg0-dev

zig build -Doptimize=ReleaseFast
./zig-out/bin/zync

# macOS (experimental):
# brew install openssl@3 && zig build
# ./scripts/build-macos-dmg.sh   # local ad-hoc test DMG`,
  },
  {
    id: "open",
    number: "03",
    title: "Open the tab",
    note: "Use any browser on the LAN. Sign in with your Linux password (PAM) or macOS account password (OpenDirectory), click the desktop to use it, and press Ctrl+Alt+Shift to release input.",
    command: "https://192.168.1.50:7731",
    code: `https://192.168.1.50:7731

# sign in with your Linux or macOS account password
# click the desktop; Ctrl+Alt+Shift releases input`,
  },
];

const copiedId = ref("");
let copyTimer;

async function copyText(id, value) {
  try {
    await navigator.clipboard.writeText(value);
  } catch {
    const area = document.createElement("textarea");
    area.value = value;
    area.style.position = "fixed";
    area.style.opacity = "0";
    document.body.appendChild(area);
    area.select();
    document.execCommand("copy");
    document.body.removeChild(area);
  }
  copiedId.value = id;
  clearTimeout(copyTimer);
  copyTimer = setTimeout(() => {
    copiedId.value = "";
  }, 1500);
}

const COMMANDS = new Set([
  "sudo", "apt-get", "mkcert", "mkdir", "zig", "zync", "curl",
]);

function escapeHtml(value) {
  return String(value)
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;");
}

// Small syntax tint for the setup snippets. Anything that is not a comment,
// string, number or known command stays plain text.
function highlight(code) {
  let out = "";
  let i = 0;
  while (i < code.length) {
    const ch = code[i];
    if (ch === "#") {
      let j = i;
      while (j < code.length && code[j] !== "\n") j += 1;
      out += `<span class="tok-comment">${escapeHtml(code.slice(i, j))}</span>`;
      i = j;
      continue;
    }
    if (ch === '"' || ch === "'") {
      let j = i + 1;
      while (j < code.length) {
        if (code[j] === "\\") {
          j += 2;
          continue;
        }
        if (code[j] === ch) {
          j += 1;
          break;
        }
        j += 1;
      }
      out += `<span class="tok-string">${escapeHtml(code.slice(i, j))}</span>`;
      i = j;
      continue;
    }
    if (/[0-9]/.test(ch)) {
      let j = i;
      while (j < code.length && /[0-9.]/.test(code[j])) j += 1;
      out += `<span class="tok-number">${escapeHtml(code.slice(i, j))}</span>`;
      i = j;
      continue;
    }
    if (/[A-Za-z_]/.test(ch)) {
      let j = i + 1;
      while (j < code.length && /[A-Za-z0-9_-]/.test(code[j])) j += 1;
      const word = code.slice(i, j);
      out += COMMANDS.has(word)
        ? `<span class="tok-function">${escapeHtml(word)}</span>`
        : escapeHtml(word);
      i = j;
      continue;
    }
    out += escapeHtml(ch);
    i += 1;
  }
  return out;
}

const flow = [
  {
    title: "Desktop host",
    detail: "Linux: GNOME ScreenCast/RemoteDesktop portals hand PipeWire the screen and receive input. macOS: ScreenCaptureKit captures the display and CGEvent injects input.",
    chips: ["PipeWire", "ScreenCaptureKit"],
  },
  {
    title: "zync :7731",
    detail: "Linux encodes as H.264 via OpenH264 by default, or direct VA-API/NVENC hardware, or optional VP9/VP8 via libvpx. macOS encodes asynchronously with VideoToolbox H.264. The fixed EncodedSlot ring keeps each browser queue fresh.",
    chips: ["OpenH264 / VideoToolbox", "VA-API / NVENC"],
  },
  {
    title: "Browser tab",
    detail: "The page opens over HTTPS, logs in with PAM (Linux) or OpenDirectory (macOS), and decodes frames with WebCodecs onto a canvas.",
    chips: ["WebSocket", "WebCodecs"],
  },
  {
    title: "Input returns",
    detail: "Keys, pointer motion, buttons and wheel go back over the WebSocket to the RemoteDesktop portal (Linux) or CGEvent (macOS). Linux uses a systemd user unit and tray; the experimental macOS app adds a menu-bar item.",
    chips: ["keymap", "systemd / menu bar"],
  },
];

const worksNow = [
  "Linux: live GNOME Wayland desktop as H.264 by default (plus optional VP9/VP8)",
  "macOS (experimental): ScreenCaptureKit capture, asynchronous VideoToolbox H.264, CGEvent input, OpenDirectory login and menu-bar app",
  "OpenH264 CPU by default on Linux; direct VA-API/NVENC hardware opt-in; VideoToolbox on macOS",
  "Keyboard, mouse motion, buttons, drag and wheel",
  "Explicit two-way text clipboard sync: Paste to remote / Copy from remote (32 KiB; wl-clipboard on Linux, NSPasteboard on macOS)",
  "Linux password login via PAM or macOS account login via OpenDirectory with session cookies",
  "HTTPS by default on port 7731; plain HTTP loopback-only",
  "Linux: tray icon, startup notification, systemd user unit and Debian package. macOS: local ad-hoc DMG builder and menu-bar app",
  "zync doctor on both platforms; Linux also has probe, auth check, systemd-unit and zync-spike diagnostics on macOS",
  "Ctrl+Alt+Shift releases input; blur releases held keys",
];

const keepInMind = [
  "Linux: GNOME on Wayland only — no X11 or other desktops. macOS: experimental native backend, source-build first",
  "No official macOS binary distribution until an Apple Developer Program account provides Developer ID signing and notarization; ad-hoc DMGs are for local testing only",
  "macOS requires Screen Recording and input-control permission (System & App Protection Override on macOS 27.3+); Secure Input can block synthetic keys",
  "Lock screen and login screen cannot be captured from a user session",
  "Clipboard is explicit manual text sync only (32 KiB; requires wl-clipboard on Linux); no audio, multi-monitor, metadata cursor overlay or adaptive bitrate",
  "LAN only: no cloud relay and no NAT traversal",
  "Linux VA-API needs libva-dev, NVENC needs the NVIDIA runtime driver, and tile mode needs libturbojpeg; smooth 60 fps on GNOME 48.7 may need the bundled Mutter patch",
  "Trust the mkcert root CA once on every client device",
];

const docs = [
  {
    kicker: "setup",
    title: "Guide",
    body: "Certificate, build, first login and the limits to know.",
    href: "/guide.html",
  },
  {
    kicker: "macOS",
    title: "macOS",
    body: "Experimental native backend, permissions, local DMG, and diagnostics.",
    href: "/macos.html",
  },
  {
    kicker: "internals",
    title: "Architecture",
    body: "Threads, portals, GPU encoder, tray service and the encoded-frame ring.",
    href: "/architecture.html",
  },
  {
    kicker: "reference",
    title: "API",
    body: "Commands, flags, environment variables and endpoints.",
    href: "/api.html",
  },
  {
    kicker: "daily use",
    title: "Operations",
    body: "Run at login, verification checks and security rules.",
    href: "/operations.html",
  },
];

onUnmounted(() => {
  clearTimeout(copyTimer);
});
</script>

<template>
  <div class="zy-home">
    <section class="zy-hero zy-shell">
      <div class="zy-hero-copy">
        <p class="zy-pill">
          <span class="zy-live-dot" aria-hidden="true"></span>
          Linux + macOS · Zig 0.17.0 · Apache 2.0
        </p>
        <h1 class="zy-title">
          Your desktop,<br />
          <em>in any browser.</em>
        </h1>
        <p class="zy-lede">
          One small Zig binary turns a Linux GNOME Wayland machine — or a Mac with the
          experimental native backend — into a private remote desktop on the LAN. Open a tab,
          sign in with your Linux or macOS account password, and use the real desktop.
          <strong>Nothing to install on the client.</strong>
        </p>
        <div class="zy-ctas">
          <a class="zy-btn primary" :href="withBase('/guide.html')">
            Get started <span aria-hidden="true">→</span>
          </a>
          <a class="zy-btn secondary" :href="withBase('/start.html')">How it works</a>
          <a class="zy-btn ghost" href="https://github.com/im-ng/zync">GitHub</a>
        </div>
        <ul class="zy-facts" aria-label="At a glance">
          <li v-for="fact in facts" :key="fact">{{ fact }}</li>
        </ul>
      </div>

      <div class="zy-hero-art" aria-label="Zync open in a browser tab">
        <div class="zy-browser">
          <div class="zy-browser-bar">
            <span class="zy-traffic" aria-hidden="true"><i></i><i></i><i></i></span>
            <span class="zy-address">
              <svg viewBox="0 0 24 24" width="12" height="12" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round">
                <rect x="4" y="10" width="16" height="11" rx="2"></rect>
                <path d="M8 10V7a4 4 0 0 1 8 0v3"></path>
              </svg>
              192.168.1.50:7731
            </span>
            <span class="zy-connected"><i aria-hidden="true"></i> live</span>
          </div>
          <div class="zy-desktop">
            <div class="zy-gnome-bar">
              <span>Activities</span>
              <span class="zy-gnome-title">Zync — Desktop</span>
              <span>09:41</span>
            </div>
            <div class="zy-wallpaper">
              <div class="zy-term-window">
                <div class="zy-term-head">
                  <span class="zy-traffic small" aria-hidden="true"><i></i><i></i><i></i></span>
                  <span>zync — terminal</span>
                </div>
                <pre class="zy-term-code"><span class="c-prompt">$</span> ./zig-out/bin/zync
<span class="c-ok">listening on https://0.0.0.0:7731</span>
portal session ready
video encoder: vaapi (gpu)
capture  1920x1080 · 60 fps
browser  connected · H.264
<span class="c-prompt">›</span> input active<span class="c-cursor">▋</span></pre>
              </div>
              <div class="zy-dock" aria-hidden="true">
                <span>fi</span><span>te</span><span>br</span><span class="on">zy</span>
              </div>
              <div class="zy-input-toast">
                <kbd>Ctrl</kbd><span>+</span><kbd>Alt</kbd><span>+</span><kbd>Shift</kbd>
                <span class="zy-toast-text">releases input</span>
              </div>
            </div>
          </div>
        </div>
        <span class="zy-sticker">no client app</span>
      </div>
    </section>

    <section class="zy-section zy-shell" aria-labelledby="why-title">
      <div class="zy-section-head">
        <p class="zy-eyebrow">why it's handy</p>
        <h2 id="why-title">A remote desktop that behaves like a small tool.</h2>
        <p class="zy-section-lede">
          Keep it on the desktop host, open a browser anywhere on the LAN, and get on with your
          work. No accounts, no cloud, and one client-side requirement: a browser.
        </p>
      </div>
      <div class="zy-card-grid">
        <article v-for="feature in features" :key="feature.title" class="zy-card">
          <span class="zy-icon" aria-hidden="true">
            <svg v-if="feature.icon === 'binary'" viewBox="0 0 24 24" width="20" height="20" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round">
              <rect x="4" y="4" width="16" height="16" rx="4"></rect>
              <path d="M9 9h6v6H9z"></path>
            </svg>
            <svg v-else-if="feature.icon === 'browser'" viewBox="0 0 24 24" width="20" height="20" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round">
              <rect x="3" y="5" width="18" height="14" rx="3"></rect>
              <path d="M3 9h18M7 7h.01M10 7h.01"></path>
            </svg>
            <svg v-else-if="feature.icon === 'lock'" viewBox="0 0 24 24" width="20" height="20" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round">
              <rect x="4" y="10" width="16" height="11" rx="2.5"></rect>
              <path d="M8 10V7a4 4 0 0 1 8 0v3"></path>
            </svg>
            <svg v-else viewBox="0 0 24 24" width="20" height="20" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round">
              <path d="M5 4l14 7-6 2-2 6z"></path>
            </svg>
          </span>
          <h3>{{ feature.title }}</h3>
          <p>{{ feature.body }}</p>
        </article>
      </div>
    </section>

    <section class="zy-section zy-shell" aria-labelledby="setup-title">
      <div class="zy-section-head">
        <p class="zy-eyebrow">quick setup</p>
        <h2 id="setup-title">Up and running in three steps.</h2>
        <p class="zy-section-lede">
          Replace <code>192.168.1.50</code> with the desktop's LAN address. Linux has a helper
          script at <code>scripts/install.sh</code> and Debian packaging at
          <code>scripts/build-deb.sh</code>; macOS has a local test DMG builder at
          <code>scripts/build-macos-dmg.sh</code>.
        </p>
      </div>
      <div class="zy-setup-grid">
        <article v-for="step in steps" :key="step.id" class="zy-step-card">
          <header class="zy-step-head">
            <span class="zy-step-num">{{ step.number }}</span>
            <h3>{{ step.title }}</h3>
            <button
              class="zy-copy"
              :class="{ copied: copiedId === step.id }"
              type="button"
              :aria-label="`Copy step ${step.number} command`"
              @click="copyText(step.id, step.command)"
            >
              <svg v-if="copiedId !== step.id" viewBox="0 0 24 24" width="14" height="14" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
                <rect x="9" y="9" width="13" height="13" rx="2" ry="2"></rect>
                <path d="M5 15H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v1"></path>
              </svg>
              <svg v-else viewBox="0 0 24 24" width="14" height="14" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
                <polyline points="20 6 9 17 4 12"></polyline>
              </svg>
            </button>
          </header>
          <pre class="zy-code"><code v-html="highlight(step.code)"></code></pre>
          <p class="zy-step-note">{{ step.note }}</p>
        </article>
      </div>
    </section>

    <section class="zy-section zy-shell" aria-labelledby="flow-title">
      <div class="zy-section-head">
        <p class="zy-eyebrow">under the hood</p>
        <h2 id="flow-title">One clean loop from desktop to tab and back.</h2>
        <p class="zy-section-lede">
          Linux keeps programs away from the screen and input devices, so Zync goes through the
          portals GNOME provides. macOS uses ScreenCaptureKit and CGEvent instead. Both move
          pixels and events through the same WebSocket protocol.
        </p>
      </div>
      <ol class="zy-flow">
        <li v-for="item in flow" :key="item.title" class="zy-flow-node">
          <h3>{{ item.title }}</h3>
          <p>{{ item.detail }}</p>
          <span class="zy-flow-chips">
            <span v-for="chip in item.chips" :key="chip">{{ chip }}</span>
          </span>
        </li>
      </ol>
      <div class="zy-strip">
        <span><b>Transport</b> H.264 over WSS</span>
        <span><b>TLS</b> OpenSSL + mkcert</span>
        <span><b>Login</b> PAM / OpenDirectory</span>
        <span><b>Service</b> systemd (Linux) / menu bar (macOS)</span>
      </div>
    </section>

    <section class="zy-section zy-shell" aria-labelledby="limits-title">
      <div class="zy-section-head">
        <p class="zy-eyebrow">clear to the actuals</p>
        <h2 id="limits-title">What works today, and what to keep in mind.</h2>
      </div>
      <div class="zy-limits-grid">
        <article class="zy-limit-card good">
          <h3><span class="zy-mark" aria-hidden="true">✓</span> Works today</h3>
          <ul>
            <li v-for="item in worksNow" :key="item">{{ item }}</li>
          </ul>
        </article>
        <article class="zy-limit-card note">
          <h3><span class="zy-mark" aria-hidden="true">!</span> Keep in mind</h3>
          <ul>
            <li v-for="item in keepInMind" :key="item">{{ item }}</li>
          </ul>
        </article>
      </div>
    </section>

    <section class="zy-section zy-docs-section zy-shell" aria-labelledby="docs-title">
      <div class="zy-section-head">
        <p class="zy-eyebrow">keep going</p>
        <h2 id="docs-title">Short docs, straight to the point.</h2>
      </div>
      <div class="zy-docs-grid">
        <a v-for="item in docs" :key="item.title" class="zy-doc-card" :href="withBase(item.href)">
          <span class="zy-doc-kicker">{{ item.kicker }}</span>
          <h3>{{ item.title }} <span aria-hidden="true">→</span></h3>
          <p>{{ item.body }}</p>
        </a>
      </div>
    </section>

    <section class="zy-closing zy-shell" aria-label="Get started">
      <div class="zy-closing-box">
        <div>
          <p class="zy-eyebrow">ready on the LAN</p>
          <h2>Build it. Run it. Open the tab.</h2>
          <p>One binary on the desktop. Nothing on the client. Apache 2.0 licensed.</p>
        </div>
        <div class="zy-closing-actions">
          <a class="zy-btn primary" :href="withBase('/guide.html')">Read the guide</a>
          <a class="zy-btn secondary" href="https://github.com/im-ng/zync">View on GitHub</a>
        </div>
      </div>
    </section>
  </div>
</template>
