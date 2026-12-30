<p align="center">
  <img src="assets/app-icon.png" alt="PortsKiller app icon" width="88">
</p>

<h1 align="center">PortsKiller</h1>

<p align="center">See every local dev server, runaway AI agent, open port, and cloud bill from one macOS menu bar app.</p>

<p align="center">
  <a href="https://github.com/iddictive/PortsKiller/releases/latest">Download for macOS</a> ·
  <a href="https://www.youtube.com/watch?v=qHrb1v862C4">4K Video</a> ·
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
    <img src="assets/promo-video-en.webp" alt="Watch the PortsKiller 4K60 product demo on YouTube" width="900">
  </a>
</p>

<p align="center">
  <sub>Watch the 4K60 product demo on YouTube: <a href="https://www.youtube.com/watch?v=qHrb1v862C4">English</a> · <a href="https://www.youtube.com/watch?v=YwbK9ANoWa4">Русский</a></sub>
</p>

<a id="quick-start"></a>

## Start in ten seconds

<table>
  <tr>
    <td width="340" align="center" valign="middle">
      <img src="assets/portskiller-popover.png" alt="PortsKiller menu bar popover with CPU, RAM, and Swap meters and running processes sorted by memory" width="310">
    </td>
    <td valign="middle">
      <p><strong>1. Install.</strong> Download the DMG from <a href="https://github.com/iddictive/PortsKiller/releases/latest">GitHub Releases</a>, drag <strong>PortsKiller</strong> to <strong>Applications</strong>, and open it.</p>
      <p><strong>2. Left-click the menu bar icon</strong> to open the live popover: CPU, RAM, and Swap micro-meters, memory-sorted <strong>Apps</strong> and <strong>Processes</strong>, expandable child trees, normal <strong>Quit</strong>, and confirmed <strong>Stop</strong>.</p>
      <p><strong>3. Right-click (or Control-click)</strong> for the native menu to jump straight to any tab (<code>⌘1</code>–<code>⌘6</code>), <strong>Repeat Prompts</strong>, <strong>Settings</strong>, or <strong>Quit</strong>.</p>
      <p><sub>Apple silicon · macOS 13 or later · Ad-hoc signed, not notarized (macOS may ask to confirm first launch).</sub></p>
    </td>
  </tr>
</table>

## Free stuck ports without touching the terminal

When `:3000` is blocked or a background dev server eats 2 GB of RAM, **Dev (`⌘1`)** surfaces local servers first and **Ports (`⌘3`)** lists every open TCP listener. Real macOS app icons, sortable `Port`, `CPU`, and `RAM` columns, localhost links, reveal-in-Finder, restart, and confirmed stop sit in one calm view alongside a live sidebar meter card.

<p align="center">
  <img src="assets/portskiller-dev.png" alt="PortsKiller Dev tab showing running local servers, listening ports, RAM heat, and live sidebar resource meters" width="900">
</p>

| Surface | What it does |
| --- | --- |
| **Agents (`⌘2`)** | Traces local commands spawned by Codex, Claude Code, and Antigravity separately from read-only runtimes and helper services, with expandable child processes and port badges. Never reads chats or cloud tasks. |
| **Workspace (`⌘5`)** | Inspects any saved project or local Git folder for branch status, recent commits, linked ports and agents, and on-demand GitHub Actions or deployments via your `gh` CLI login without modifying your repo. |
| **Saved projects (`⌘,`)** | Detects `package.json` scripts and lockfiles (`npm`, `pnpm`, `yarn`, `bun`), starts or restarts servers with live logs, configures the menu bar readout, and checks signed GitHub updates on request. |

## See what actually eats your Mac’s memory

**Activity (`⌘4`)** replaces flat PID lists with a live parent-to-child process graph (**Tree / Flat**) that rolls up RAM and CPU without double counting. Click any port or workspace chip to jump straight to its owner, spot attention signals for high swap pressure, runaway memory growth, orphan listeners, or duplicate dev servers, and review a verified stop preview that keeps protected apps safe before stopping a tree.

<p align="center">
  <img src="assets/portskiller-activity.png" alt="PortsKiller Activity tab in Tree view showing expandable process groups, listening ports, and memory usage" width="900">
</p>

<a id="spending"></a>

## Track developer and AI spending locally

**Spending (`⌘6`)** tracks monthly burn, daily pace, budget progress, category share, and daily or per-service charts directly on your Mac. Refresh read-only billing, credit, quota, and usage APIs across 20 developer and AI services on demand, import Google Cloud SKU CSVs, query an existing BigQuery billing export (capped at 256 MiB via local `gcloud` and `bq` CLI), load offline FOCUS CSVs, and include fixed monthly subscriptions like Cursor Pro or Claude Max.

<p align="center">
  <img src="assets/portskiller-spending.png" alt="PortsKiller Spending tab with monthly burn, budget progress, category donut chart, and connected services" width="900">
</p>

<details>
<summary>Supported read-only API providers (20) &amp; credential privacy</summary>

| Category | Providers |
| --- | --- |
| AI & Models | OpenAI, Anthropic, OpenRouter, DeepSeek, xAI, fal.ai, ElevenLabs, Firecrawl, Tavily |
| Cloud & Hosting | Vercel (FOCUS JSONL), Cloudflare, Railway, DigitalOcean |
| Databases & Infra | Supabase, Neon, Resend |
| Dev Tools | GitHub Billing, Cursor Team, PostHog (US/EU), Stripe Fees |

API credentials stay in macOS Keychain, a one-shot input, or shell environment variables. Refresh runs only when you ask, tokens never leave your Mac except to the selected provider’s billing API, and local cached snapshots can be cleared at any time.

</details>

## Build from source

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

---

<a id="русский"></a>

## Русский

PortsKiller — нативное приложение в строке меню macOS, которое в одном окне показывает локальные dev-серверы, процессы AI-агентов, открытые порты, дерево памяти и расходы на облака и AI-API.

<p align="center">
  <a href="https://www.youtube.com/watch?v=YwbK9ANoWa4">
    <img src="assets/promo-video-ru.webp" alt="Смотреть видео-демо PortsKiller в 4K60 на YouTube" width="900">
  </a>
</p>

<p align="center">
  <sub>Видео-демо в 4K60 на YouTube: <a href="https://www.youtube.com/watch?v=YwbK9ANoWa4">Русский</a> · <a href="https://www.youtube.com/watch?v=qHrb1v862C4">English</a></sub>
</p>

| Раздел | Что решает |
| --- | --- |
| **Меню-бар** | Левый клик открывает быструю панель со шкалами CPU, RAM и Swap, сортировкой по памяти, раскрытием дочерних процессов, мягким **Quit** и подтверждённым **Stop**. Правый клик даёт быстрый переход к любой вкладке (`⌘1`–`⌘6`). |
| **Dev и Ports** | Поднимает локальные серверы разработки наверх и показывает все TCP-порты с реальными иконками macOS, сортировкой, открытием в браузере и перезапуском. |
| **Agents** | Отделяет локальные команды Codex, Claude Code и Antigravity от фоновых рантаймов и сервисов, не читает чаты и облачные задачи. |
| **Activity** | Строит живое дерево процессов (**Tree / Flat**) без двойного подсчёта памяти, подсвечивает аномалии и перед остановкой показывает список затрагиваемых процессов. |
| **Workspace** | Показывает статус Git, последние коммиты, связанные порты и статус GitHub Actions через локальный `gh` CLI без изменения репозитория. |
| **Spending** | Считает месячный расход, прогноз, бюджет и графики по 20 read-only API разработчика и AI-сервисов, отчётам Google Cloud CSV/BigQuery, FOCUS CSV и подпискам с хранением ключей в macOS Keychain. |

[Скачать DMG](https://github.com/iddictive/PortsKiller/releases/latest) · macOS 13 или новее для Apple silicon. Перенесите приложение в **Applications**; при первом запуске macOS может запросить подтверждение.
