<p align="center">
  <img src="assets/app-icon.png" alt="PortsKiller app icon" width="84">
</p>

<h1 align="center">PortsKiller</h1>

<p align="center">Kill stuck ports, tame runaway AI agents, and watch your Mac’s memory and cloud bills from one native menu bar app.</p>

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

<table>
  <tr>
    <td width="50%" valign="top">
      <strong>Kill stuck ports, not your flow</strong><br>
      Spot the exact server holding <code>:3000</code>, open its folder, restart it, or stop it cleanly without touching <code>lsof</code>.
    </td>
    <td width="50%" valign="top">
      <strong>See every AI agent tree</strong><br>
      Trace Codex, Claude Code, and Antigravity child processes and open ports separately from read-only runtimes.
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <strong>Track 20 AI &amp; cloud bills privately</strong><br>
      Watch monthly burn, daily pace, and budgets locally with read-only billing APIs and macOS Keychain storage.
    </td>
    <td width="50%" valign="top">
      <strong>Native macOS menu bar speed</strong><br>
      Glance at live CPU, RAM, and Swap meters, sort apps by memory, and quit or stop trees in one click.
    </td>
  </tr>
</table>

<a id="quick-start"></a>

## Start in ten seconds

<table>
  <tr>
    <td width="340" align="center" valign="middle">
      <img src="assets/portskiller-popover.png" alt="PortsKiller menu bar popover with CPU, RAM, and Swap meters and running processes sorted by memory" width="310">
    </td>
    <td valign="middle">
      <p><strong>1. Install.</strong> Download the DMG from <a href="https://github.com/iddictive/PortsKiller/releases/latest">GitHub Releases</a>, drag <strong>PortsKiller</strong> to <strong>Applications</strong>, and open it.</p>
      <p><strong>2. Left-click the menu bar icon</strong> for the live popover: CPU, RAM, and Swap micro-meters, memory-sorted <strong>Apps</strong> and <strong>Processes</strong>, expandable child trees, normal <strong>Quit</strong>, and confirmed <strong>Stop</strong>.</p>
      <p><strong>3. Right-click (or Control-click)</strong> for direct access to every tab (<code>⌘1</code>–<code>⌘6</code>), <strong>Repeat Prompts</strong>, <strong>Settings</strong>, or <strong>Quit</strong>.</p>
      <p><sub>Apple silicon · macOS 13+ · Ad-hoc signed, not notarized (macOS may ask to confirm first launch).</sub></p>
    </td>
  </tr>
</table>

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

<table>
  <tr>
    <td width="50%" valign="top">
      <strong>Порты и серверы без терминала</strong><br>
      Вкладки <strong>Dev</strong> и <strong>Ports</strong> показывают локальные серверы и все TCP-порты с иконками macOS, сортировкой по RAM и перезапуском в один клик.
    </td>
    <td width="50%" valign="top">
      <strong>Агенты и живое дерево памяти</strong><br>
      <strong>Agents</strong> отслеживает Codex, Claude Code и Antigravity без чтения чатов; <strong>Activity</strong> строит дерево процессов без двойного подсчёта памяти.
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <strong>Расходы по 20 AI и облачным API</strong><br>
      <strong>Spending</strong> считает burn, прогноз и бюджет по 20 read-only API, отчётам Google Cloud CSV/BigQuery, FOCUS CSV и подпискам с хранением ключей в Keychain.
    </td>
    <td width="50%" valign="top">
      <strong>Мгновенная панель в меню-баре</strong><br>
      Левый клик открывает шкалы CPU, RAM и Swap, сортировку по памяти и мягкий <strong>Quit</strong> / подтверждённый <strong>Stop</strong>; правый клик — все вкладки (<code>⌘1</code>–<code>⌘6</code>) и <strong>Workspace</strong>.
    </td>
  </tr>
</table>

<p align="center">
  <a href="https://github.com/iddictive/PortsKiller/releases/latest"><strong>Скачать DMG для macOS</strong></a> · <sub>Apple silicon · macOS 13+ · перенесите в Applications (при первом запуске macOS может запросить подтверждение).</sub>
</p>
