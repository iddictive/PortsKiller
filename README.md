<p align="center">
  <img src="assets/app-icon.png" alt="PortsKiller app icon" width="96">
</p>

<h1 align="center">PortsKiller</h1>

<p align="center">macOS menu bar app for local dev servers, TCP ports, AI agent processes, process trees, and developer cloud/AI spending.</p>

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
  <img src="assets/portskiller-dev.png" alt="PortsKiller Dev tab showing running local servers, listening ports, RAM heat, and live sidebar resource meters" width="900">
</p>

## Quick start

1. Download the DMG from [GitHub Releases](https://github.com/iddictive/PortsKiller/releases/latest).
2. Drag **PortsKiller** to **Applications** and open it.
3. **Left-click** the menu bar icon to open the quick popover (**Apps** and **Processes**) with live CPU, RAM, and Swap meters, memory sorting, expandable trees, normal **Quit**, and confirmed **Stop**.
4. **Right-click** (or Control-click) the menu bar icon for the navigation menu to jump straight to any tab (`⌘1`–`⌘6`), **Repeat Prompts**, **Settings**, or **Quit**.

The release DMG targets Apple silicon on macOS 13 or later. Because the app is ad-hoc signed rather than notarized, macOS may ask you to confirm the first launch.

<p align="center">
  <img src="assets/portskiller-popover.png" alt="PortsKiller menu bar popover with CPU, RAM, and Swap meters and running processes sorted by memory" width="360">
</p>

## 4K product demo

<p align="center">
  <a href="https://www.youtube.com/watch?v=qHrb1v862C4">
    <img src="assets/promo-video-en.webp" alt="Watch the PortsKiller 4K60 product demo on YouTube" width="900">
  </a>
</p>

<p align="center">
  Watch in 4K60 on YouTube: <a href="https://www.youtube.com/watch?v=qHrb1v862C4">English</a> · <a href="https://www.youtube.com/watch?v=YwbK9ANoWa4">Русский</a>
</p>

## Monitor ports, agents, and process trees

**Dev (`⌘1`) and Ports (`⌘3`).** Dev surfaces local development servers first while Ports lists every detected TCP listener. Each row displays real macOS app icons alongside sortable `Port`, `CPU`, and `RAM` columns. You can open the localhost URL, reveal the project folder in Finder, restart a server, or stop it after confirmation.

**Agents (`⌘2`).** Traces local commands started by Codex, Claude Code, and Antigravity separately from read-only runtimes and helper services. Expand a row to inspect child processes, working folders, and listening ports, or stop an eligible command group after confirmation. Agents never reads chats or cloud task state.

**Activity (`⌘4`).** Builds a live parent-to-child process graph with **Tree / Flat** views, rolled-up RAM and CPU totals without double counting, and clickable port and workspace chips. Attention signals flag high swap pressure, runaway memory growth, orphan port listeners, and duplicate dev servers. Before stopping a process tree, a verified preview separates stoppable children from protected apps.

The menu bar displays a monochrome terminal glyph alongside live CPU or RAM, and a compact meter card in the main sidebar tracks CPU, RAM, and Swap above **Settings**.

<p align="center">
  <img src="assets/portskiller-activity.png" alt="PortsKiller Activity tab in Tree view showing expandable process groups, listening ports, and memory usage" width="900">
</p>

## Saved projects and workspaces

Open **Add Project** (or **Settings `⌘,`**), pick a folder, and choose a launch command. When a `package.json` is present, PortsKiller detects available scripts and your package manager lockfile, starts or restarts the server from the same window, and streams its live logs.

Open **Workspace (`⌘5`)** and pick any saved project or local Git folder to inspect branch status, recent commits, and linked local ports or agents. You can also refresh GitHub Actions and deployment status on request using your existing `gh` CLI login. Local inspection never fetches, pushes, or modifies your repository. Copies installed in **Applications** check GitHub Releases on request, show release notes, verify the bundle before replacing it, and ask before installing.

<a id="spending"></a>

## Track developer and AI spending

Open **Spending (`⌘6`)** for a local FinOps dashboard with monthly burn, daily pace, a budget progress bar, a category breakdown chart, and daily or per-service charts.

PortsKiller pulls read-only billing, credit, quota, and usage data on demand from 20 developer and AI services. You can also import Google Cloud Billing Reports CSVs grouped by SKU to separate Gemini from other Vertex AI charges, or query an existing BigQuery billing export on request (capped at 256 MiB per query via local `gcloud` and `bq` CLI sign-in). Offline FOCUS CSV imports and customizable fixed monthly subscriptions (such as Cursor Pro or Claude Max) round out the same view.

<details>
<summary>Supported read-only API providers (20)</summary>

| Category | Providers |
| --- | --- |
| AI & Models | OpenAI, Anthropic, OpenRouter, DeepSeek, xAI, fal.ai, ElevenLabs, Firecrawl, Tavily |
| Cloud & Hosting | Vercel (FOCUS JSONL), Cloudflare, Railway, DigitalOcean |
| Databases & Infra | Supabase, Neon, Resend |
| Dev Tools | GitHub Billing, Cursor Team, PostHog (US/EU), Stripe Fees |

</details>

API credentials stay in macOS Keychain, a one-shot input, or shell environment variables. Refresh runs only when you ask, tokens never leave your Mac except to the selected provider’s billing API, and cached snapshots can be cleared at any time.

<p align="center">
  <img src="assets/portskiller-spending.png" alt="PortsKiller Spending tab with monthly burn, budget progress, category donut chart, and connected services" width="900">
</p>

## Build from source

Requires macOS 13 or later, Xcode Command Line Tools, and Swift 6:

```bash
swift build
swift test
scripts/build-app.sh
open .build/PortsKiller.app --args --show-agents
```

`scripts/build-app.sh` writes `.build/PortsKiller.app` and a versioned DMG in `.build/`. Set `PORTSKILLER_VERSION` to package a specific version locally.

You can also inspect the same live scanners directly from the terminal without opening a window:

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

PortsKiller — нативное приложение в строке меню macOS для контроля локальных dev-серверов, TCP-портов, процессов AI-агентов, дерева процессов и расходов на облака и AI-API.

<p align="center">
  <a href="https://www.youtube.com/watch?v=YwbK9ANoWa4">
    <img src="assets/promo-video-ru.webp" alt="Смотреть видео-демо PortsKiller в 4K60 на YouTube" width="900">
  </a>
</p>

**Левый клик** по иконке в строке меню открывает быструю панель с вкладками **Apps** и **Processes**, шкалами нагрузки, сортировкой по памяти, раскрытием дочерних процессов, обычным завершением приложений (**Quit**) и подтверждённой остановкой (**Stop**). **Правый клик** открывает меню перехода к любой вкладке окна (`⌘1`–`⌘6`), **Repeat Prompts** и **Settings**.

Вкладки **Dev** и **Ports** показывают серверы разработки и все открытые TCP-порты с реальными иконками macOS-приложений, сортировкой, открытием в браузере и перезапуском. **Agents** отделяет локальные команды Codex, Claude Code и Antigravity от фоновых рантаймов и не читает чаты. **Activity** строит живое дерево процессов (**Tree / Flat**) без двойного подсчёта памяти, подсвечивает аномалии и перед остановкой показывает список затрагиваемых процессов.

**Workspace** показывает статус Git, последние коммиты, связанные порты и статус GitHub Actions через локальный `gh` CLI без изменения репозитория. **Spending** собирает месячный расход, прогноз, бюджет и графики по 20 read-only API разработчика и AI-сервисов, отчётам Google Cloud CSV/BigQuery, FOCUS CSV и фиксированным подпискам с хранением ключей в macOS Keychain.

[Скачать DMG](https://github.com/iddictive/PortsKiller/releases/latest) · macOS 13 или новее для Apple silicon. Перенесите приложение в **Applications**; при первом запуске macOS может запросить подтверждение.
