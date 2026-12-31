<div align="center">

<img src="assets/app-icon.png" alt="" width="76" />

<br />

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/portskiller-wordmark-dark.svg" />
  <source media="(prefers-color-scheme: light)" srcset="assets/portskiller-wordmark-light.svg" />
  <img src="assets/portskiller-wordmark-dark.svg" alt="PortsKiller" width="212" />
</picture>

<p>Free stuck ports, tame AI agents, and track cloud bills from your Mac menu bar.</p>

<p>
  <a href="https://github.com/iddictive/PortsKiller/releases/latest"><strong>Download DMG</strong></a>&nbsp;&nbsp;·&nbsp;&nbsp;<a href="https://www.youtube.com/watch?v=qHrb1v862C4">4K Film</a>&nbsp;&nbsp;·&nbsp;&nbsp;<a href="#quick-start">Quick start</a>&nbsp;&nbsp;·&nbsp;&nbsp;<a href="CHANGELOG.md">Changelog</a>&nbsp;&nbsp;·&nbsp;&nbsp;<a href="#русский">Русский</a>
</p>

<br />

<a href="https://www.youtube.com/watch?v=qHrb1v862C4">
  <img src="assets/hero-loop-en.webp" alt="PortsKiller animated 3D preview showing a stuck port 3000 dev server cleanly freed from the Mac stack" width="900" />
</a>

<p>
  <sub><i>Watch full 4K60 film with sound: <a href="https://www.youtube.com/watch?v=qHrb1v862C4">English</a> · <a href="https://www.youtube.com/watch?v=YwbK9ANoWa4">Русский</a></i></sub>
</p>

</div>

<br />

**Kill stuck ports, not your flow.** Spot what owns `:3000`, jump to its folder, restart it, or stop it without `lsof`.

**See every AI agent tree.** Trace Codex, Claude Code, and Antigravity commands separately from read-only runtimes without reading chats.

**Track 20 AI and cloud bills locally.** Pull read-only usage on demand with budgets, charts, and macOS Keychain storage.

**Native menu bar speed.** Check CPU, RAM, and Swap at a glance, sort by memory, and quit or stop trees in one click.

<br />

<a id="quick-start"></a>

### Quick start

1. Download the DMG from [GitHub Releases](https://github.com/iddictive/PortsKiller/releases/latest), drag **PortsKiller** to **Applications**, and open it.
2. **Left-click** the menu bar icon for live CPU, RAM, and Swap meters, memory-sorted **Apps** and **Processes**, normal **Quit**, and confirmed **Stop**.
3. **Right-click** (or Control-click) to jump directly to any tab (`⌘1`–`⌘7`), **Repeat Prompts**, **Settings**, or **Quit**.

<sub>macOS 13 or later · Apple silicon · Ad-hoc signed, not notarized (macOS may ask to confirm first launch).</sub>

<br />

### Local servers and menu bar

**Dev (`⌘1`)** and **Ports (`⌘3`)** surface active servers and TCP listeners with real macOS app icons, sortable memory and CPU, localhost links, and safe restarts, alongside **Agents (`⌘2`)**, **Workspace (`⌘5`)**, and **Saved projects (`⌘,`)**.

<p align="center">
  <img src="assets/portskiller-overview.png" alt="PortsKiller Dev window alongside the live menu bar popover showing running servers, listening ports, and CPU, RAM, and Swap meters" width="900" />
</p>

<br />

### Process trees, not flat PIDs

**Activity (`⌘4`)** turns flat PID lists into expandable **Tree / Flat** groups with rolled-up RAM and CPU, clickable port and workspace chips, runaway memory signals, and a safe stop preview that isolates protected apps.

<p align="center">
  <img src="assets/portskiller-activity.png" alt="PortsKiller Activity tab in Tree view showing expandable process groups, listening ports, and memory usage" width="900" />
</p>

<br />

<a id="spending"></a>

### Track developer and AI spend

**Spending (`⌘6`)** tracks monthly burn, daily pace, budget progress, and category share across 20 read-only developer and AI APIs, Google Cloud CSV or BigQuery exports (256 MiB cap via local `gcloud`), offline FOCUS CSVs, and fixed plans.

<p align="center">
  <img src="assets/portskiller-spending.png" alt="PortsKiller Spending tab with monthly burn, budget progress, category donut chart, and connected services" width="900" />
</p>

<br />

### Remote access to this Mac

**Remote Access (`⌘7`)** shares this Mac’s own MCP endpoint with authorized Gemini, Codex or custom clients. It shows local and public health, the live client-to-tool graph and scoped runtime permissions (including Turbo), supports exact OAuth callbacks, and guides a new Mac through Tailscale authorization, bridge setup, and client connection. The managed bridge runs as a child of a headless PortsKiller worker and its private state lives in PortsKiller’s Application Support directory. macOS system permissions are separate from MCP authorization. The user signs in to their own accounts; OAuth tokens and bridge secrets stay local. The endpoint is for access to this Mac; the graph shows observed authenticated requests, not assumed agent identity.

### Reference

<details>
<summary>Supported read-only billing APIs (20) &amp; credential privacy</summary>

| Category | Providers |
| --- | --- |
| AI & Models | OpenAI, Anthropic, OpenRouter, DeepSeek, xAI, fal.ai, ElevenLabs, Firecrawl, Tavily |
| Cloud & Hosting | Vercel (FOCUS JSONL), Cloudflare, Railway, DigitalOcean |
| Databases & Infra | Supabase, Neon, Resend |
| Dev Tools | GitHub Billing, Cursor Team, PostHog (US/EU), Stripe Fees |

API keys stay in macOS Keychain, one-shot inputs, or shell environment variables. Refresh runs only on request, tokens go only to the selected provider’s billing API, and cached snapshots can be cleared at any time.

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

Inspect the same live scanners from the terminal without opening a window:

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

<br />

---

<br />

<a id="русский"></a>

### Русский

Освобождайте занятые порты, контролируйте процессы AI-агентов и следите за памятью и облачными счетами из строки меню macOS.

<div align="center">

<a href="https://www.youtube.com/watch?v=YwbK9ANoWa4">
  <img src="assets/hero-loop-ru.webp" alt="Анимированное 3D-демо PortsKiller: освобождение занятого порта 3000 и возврат памяти" width="900" />
</a>

<p>
  <sub><i>Полное 4K60-видео со звуком: <a href="https://www.youtube.com/watch?v=YwbK9ANoWa4">Русский</a> · <a href="https://www.youtube.com/watch?v=qHrb1v862C4">English</a></i></sub>
</p>

</div>

<br />

**Порты и серверы без терминала.** **Dev** и **Ports** показывают локальные серверы с иконками macOS, сортировкой по RAM и перезапуском.

**Агенты и живое дерево памяти.** **Agents** отслеживает Codex, Claude Code и Antigravity без чтения чатов; **Activity** строит дерево процессов без дублей RAM.

**Расходы по 20 AI и облачным API.** **Spending** считает burn, прогноз и бюджет по 20 read-only API, Google Cloud CSV/BigQuery, FOCUS CSV и подпискам с ключами в Keychain.

**Мгновенная панель в меню-баре.** Левый клик — шкалы CPU, RAM и Swap и мягкий **Quit** или **Stop**; правый клик — все вкладки (`⌘1`–`⌘6`) и **Workspace**.

<br />

<p align="center">
  <a href="https://github.com/iddictive/PortsKiller/releases/latest"><strong>Скачать DMG для macOS</strong></a>&nbsp;&nbsp;·&nbsp;&nbsp;<sub>Apple silicon · macOS 13+ · перенесите в Applications (при первом запуске macOS может запросить подтверждение).</sub>
</p>
