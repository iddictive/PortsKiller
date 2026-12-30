<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/editorial-hero-dark.webp">
    <source media="(prefers-color-scheme: light)" srcset="assets/editorial-hero-light.webp">
    <img src="assets/editorial-hero-dark.webp" alt="PortsKiller — Kill stuck ports, tame runaway AI agents, and track Mac memory and cloud bills in one menu bar app" width="900">
  </picture>
</p>

<p align="center">
  <a href="https://github.com/iddictive/PortsKiller/releases/latest">Download for macOS</a> ·
  <a href="https://www.youtube.com/watch?v=qHrb1v862C4">4K Film</a> ·
  <a href="#quick-start">Quick start</a> ·
  <a href="#spending">Spending</a> ·
  <a href="#build-from-source">Build from source</a> ·
  <a href="CHANGELOG.md">Changelog</a> ·
  <a href="#русский">Русский</a>
</p>

<p align="center">
  <a href="https://github.com/iddictive/PortsKiller/releases/latest"><img src="https://img.shields.io/github/v/release/iddictive/PortsKiller?label=Release&style=flat-square" alt="Latest release"></a>
  <a href="#quick-start"><img src="https://img.shields.io/badge/macOS-13%2B%20Apple%20Silicon-black?style=flat-square" alt="macOS 13+ Apple Silicon"></a>
</p>

<p align="center">
  <a href="https://www.youtube.com/watch?v=qHrb1v862C4">
    <img src="assets/hero-loop-en.webp" alt="PortsKiller animated 3D preview showing a stuck port 3000 dev server cleanly freed from the Mac stack" width="900">
  </a>
</p>

<p align="center">
  <sub>Watch full 4K60 film with sound on YouTube: <a href="https://www.youtube.com/watch?v=qHrb1v862C4">English</a> · <a href="https://www.youtube.com/watch?v=YwbK9ANoWa4">Русский</a></sub>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/bento-en-dark.webp">
    <source media="(prefers-color-scheme: light)" srcset="assets/bento-en-light.webp">
    <img src="assets/bento-en-dark.webp" alt="PortsKiller highlights: free stuck ports, inspect AI agent trees, track 20 AI and cloud billing APIs locally, native macOS menu bar speed" width="900">
  </picture>
</p>

<a id="quick-start"></a>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/popover-spread-dark.webp">
    <source media="(prefers-color-scheme: light)" srcset="assets/popover-spread-light.webp">
    <img src="assets/popover-spread-dark.webp" alt="Start in ten seconds: install to Applications, left-click for the live menu bar popover, right-click for direct tab navigation" width="900">
  </picture>
</p>

<p align="center">
  <a href="https://github.com/iddictive/PortsKiller/releases/latest"><strong>Download latest DMG for macOS</strong></a> · <sub>Apple silicon, macOS 13 or later. Drag to Applications; ad-hoc signed, so macOS may ask to confirm first launch.</sub>
</p>

## Local servers, zero terminal guesswork

**Dev (`⌘1`)** lifts active development servers to the top, while **Ports (`⌘3`)** maps every open TCP listener with real macOS app icons, sortable memory and CPU columns, localhost links, and one-click restart or confirmed stop. **Agents (`⌘2`)** isolates local Codex, Claude Code, and Antigravity commands without ever reading chats, **Workspace (`⌘5`)** shows local Git state and on-demand GitHub Actions via `gh`, and **Saved projects (`⌘,`)** launches detected `package.json` scripts with live logs.

<p align="center">
  <img src="assets/portskiller-dev.png" alt="PortsKiller Dev tab showing running local servers, listening ports, RAM heat, and live sidebar resource meters" width="900">
</p>

## Process trees, not flat PIDs

**Activity (`⌘4`)** groups related processes into expandable **Tree / Flat** views with rolled-up RAM and CPU that never double count. Click any port or workspace chip to jump straight to its owner, catch high swap or runaway memory signals early, and review a verified stop preview that keeps protected apps safe before stopping a tree.

<p align="center">
  <img src="assets/portskiller-activity.png" alt="PortsKiller Activity tab in Tree view showing expandable process groups, listening ports, and memory usage" width="900">
</p>

<a id="spending"></a>

## Every AI and cloud bill, on your Mac

**Spending (`⌘6`)** turns scattered billing dashboards into one local view with monthly burn, daily pace, a budget progress bar, category share, and per-service charts. Pull read-only usage on demand from 20 developer and AI services, import Google Cloud SKU CSVs or an existing 256 MiB-capped BigQuery export via local `gcloud` CLI, load offline FOCUS CSVs, and track fixed subscriptions like Cursor Pro or Claude Max.

<p align="center">
  <img src="assets/portskiller-spending.png" alt="PortsKiller Spending tab with monthly burn, budget progress, category donut chart, and connected services" width="900">
</p>

<details>
<summary>Supported read-only billing APIs (20) &amp; credential privacy</summary>

| Category | Providers |
| --- | --- |
| AI & Models | OpenAI, Anthropic, OpenRouter, DeepSeek, xAI, fal.ai, ElevenLabs, Firecrawl, Tavily |
| Cloud & Hosting | Vercel (FOCUS JSONL), Cloudflare, Railway, DigitalOcean |
| Databases & Infra | Supabase, Neon, Resend |
| Dev Tools | GitHub Billing, Cursor Team, PostHog (US/EU), Stripe Fees |

API credentials stay in macOS Keychain, a one-shot input, or shell environment variables. Refresh runs only when you ask, tokens never leave your Mac except to the selected provider’s billing API, and cached snapshots can be cleared at any time.

</details>

<a id="build-from-source"></a>

<details>
<summary>Build from source &amp; standalone CLI scanners</summary>

Requires macOS 13 or later, Xcode Command Line Tools, and Swift 6:

```bash
swift build
swift test
scripts/build-app.sh
open .build/PortsKiller.app --args --show-agents
```

`scripts/build-app.sh` writes `.build/PortsKiller.app` and a versioned DMG in `.build/`. Set `PORTSKILLER_VERSION` to package a specific version locally.

Inspect the same live scanners directly from the terminal without opening a window:

```bash
swift run PortsKiller --scan-once      # likely development listeners
swift run PortsKiller --scan-all       # all detected TCP listeners
swift run PortsKiller --scan-agents    # local agent commands and runtimes
swift run PortsKiller --scan-activity  # resource-heavy apps and processes
swift run PortsKiller --scan-graph     # unified process tree and anomalies
swift run PortsKiller --system-stats   # CPU, RAM, and swap snapshot
swift run PortsKiller --run-self-tests # standalone CLI verification suite
```

</details>

---

<a id="русский"></a>

## Русский

Убивайте зависшие порты, следите за процессами AI-агентов и контролируйте память и расходы на облака из одного нативного приложения в строке меню macOS.

<p align="center">
  <a href="https://www.youtube.com/watch?v=YwbK9ANoWa4">
    <img src="assets/hero-loop-ru.webp" alt="Анимированное 3D-демо PortsKiller: освобождение занятого порта 3000 и возврат памяти" width="900">
  </a>
</p>

<p align="center">
  <sub>Полное 4K60-видео со звуком на YouTube: <a href="https://www.youtube.com/watch?v=YwbK9ANoWa4">Русский</a> · <a href="https://www.youtube.com/watch?v=qHrb1v862C4">English</a></sub>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/bento-ru-dark.webp">
    <source media="(prefers-color-scheme: light)" srcset="assets/bento-ru-light.webp">
    <img src="assets/bento-ru-dark.webp" alt="Ключевые возможности PortsKiller: порты без терминала, агенты и дерево RAM, расходы по 20 AI и облачным API, мгновенная панель в меню-баре" width="900">
  </picture>
</p>

<p align="center">
  <a href="https://github.com/iddictive/PortsKiller/releases/latest"><strong>Скачать DMG для macOS</strong></a> · <sub>Apple silicon, macOS 13 или новее. Перенесите в Applications (при первом запуске macOS может запросить подтверждение).</sub>
</p>
