<p align="center">
  <img src="assets/app-icon.png" alt="" width="96">
</p>

<h1 align="center">PortsKiller</h1>

<p align="center">A macOS menu bar app for quitting running apps, seeing what Codex is running locally, and freeing up development ports.</p>

<p align="center">
  <a href="https://github.com/iddictive/PortsKiller/releases/latest">Download for macOS</a> ·
  <a href="#quick-start">Quick start</a> ·
  <a href="#build-from-source">Build from source</a> ·
  <a href="CHANGELOG.md">Changelog</a> ·
  <a href="#русский">Русский</a>
</p>

<p align="center">
  <img src="assets/portskiller-activity.png" alt="The PortsKiller process window on macOS" width="900">
</p>

## Quick start

1. Download the DMG from [GitHub Releases](https://github.com/iddictive/PortsKiller/releases/latest).
2. Drag PortsKiller to Applications and open it.
3. **Left-click** the menu bar icon to return to your most recent open window. If no window is open, choose **Activity** or **Repeat Prompts**. **Right-click** to find running apps and processes.

The release DMG is for Apple silicon on macOS 13 or later. The app is ad-hoc signed, not notarized. macOS may ask you to approve the first launch.

## Find what’s running

**Quick panel.** Right-click the menu bar icon and choose **Apps** or **Processes**. Apps has a name filter and sends a normal Quit request, so the app can still ask you to save. Processes has a name/PID filter, types, RAM, and a confirmed Stop for eligible commands.

**Agents.** See local commands PortsKiller can trace to Codex or Claude Code. Filter by command, project, provider, or PID, or click **RAM** to sort each group. Use the row’s actions to reveal a verified project folder, copy the PID, open Details without moving the list, or stop an eligible command group after confirmation. Desktop runtimes and helper services such as Computer Use and MCP appear separately and remain read-only. This view does not read chats or show cloud task status.

**Dev** shows likely development servers and **Ports** lists detected TCP listeners. Find what owns a port, open the localhost URL, reveal the project folder, or stop an eligible process. **Activity** shows resource-heavy local processes, simulators, and emulators even when they don’t listen on a port. For a quick resource check, the menu bar can show CPU or RAM.

## Run a project again

Open **Add Project**, pick a folder, and choose a launch command. For projects with a `package.json`, PortsKiller offers the available scripts and uses lockfiles to suggest npm, pnpm, yarn, or bun. Start or restart a saved project from the same window. Commands run with your installed tools, and PortsKiller shows stdout and stderr for processes it starts.

If PortsKiller can’t infer a restart command for an existing listener, open project setup from its row to add one. **Settings** is where you manage saved projects, menu bar metrics, and updates. Updates for the copy in Applications show release notes and ask before installing.

## Operations

Open the process window and choose **Operations** (`⌘5`). **Workspace** shows Git status, recent commits, a safe origin link, and the project’s local ports and agent processes from the app’s existing scans. Choose a saved project or a Git folder. Local inspection does not fetch, push, or modify your repository. Open **Ports** or **Agents** for their existing process controls.

**Spending** shows Google Cloud spend before and after credits and the largest services. Import an English Billing Reports CSV grouped by SKU to distinguish Gemini from other Vertex AI charges. The latest snapshot stays on this Mac; **Forget local snapshot** removes it.

With Google Cloud CLI installed, sign in with `gcloud auth login`, then use **Check Google sign-in**. If you already have a standard BigQuery billing export, enter its `project.dataset.table` under **Existing BigQuery export**. Reads are on demand and capped at 256 MiB per query; they may count toward BigQuery usage. The app does not provision resources, run background billing jobs, or save Google access tokens itself.

DigitalOcean and OpenAI costs refresh on request with billing credentials. DigitalOcean shows month-to-date usage; OpenAI needs an organization admin key and reports API costs for the current month (UTC). These amounts are not invoices. The app accepts a credential for one refresh without saving it. CLI-launched instances can alternatively read `DIGITALOCEAN_ACCESS_TOKEN` and `OPENAI_ADMIN_KEY` from their environment. It never sends tokens to another host or includes them in reports. For providers that supply FOCUS data, import a FOCUS-format CSV covering one billing period and currency to see billed and effective costs separately. This import is offline; it is not an automatic Cloudflare or Vercel connection. The tab also reads GitHub workflow/deployment status on request using the existing GitHub CLI sign-in.

## Build from source

Use macOS 13 or later, Xcode Command Line Tools, and Swift 6:

```bash
swift build
swift test
scripts/build-app.sh
open .build/PortsKiller.app --args --show-agents
```

The packaging script writes the app bundle and a versioned DMG to `.build/`. Set `PORTSKILLER_VERSION` to package a specific version locally. The [release workflow](.github/workflows/release.yml) packages and publishes the DMG on GitHub.

To inspect the same local scanner data without opening the window:

```bash
swift run PortsKiller --scan-agents
swift run PortsKiller --scan-once    # likely development listeners
swift run PortsKiller --scan-all     # all detected TCP listeners
swift run PortsKiller --scan-activity
swift run PortsKiller --system-stats
```

---

<a id="русский"></a>

## Русский

PortsKiller живёт в строке меню macOS. Правый клик открывает поиск по запущенным приложениям и кнопку **Quit**. Это обычное завершение: приложение может предложить сохранить изменения, принудительно его никто не закроет.

Левый клик возвращает в последнее открытое окно. Если окон нет, можно выбрать **Activity** или **Repeat Prompts**. Во вкладке **Agents** видно, какие команды Codex запустил на этом Mac. Список можно искать и сортировать по RAM, а в раскрытой строке посмотреть контекст, время запуска и PID. Рантаймы и служебные процессы вынесены отдельно, останавливать их через **Agents** нельзя. Содержимое чатов и состояние облачных задач здесь не отображаются.

**Dev** показывает вероятные серверы разработки, **Ports** — найденные TCP-порты, **Activity** — тяжёлые процессы, симуляторы и эмуляторы. Через **Add Project** можно сохранить папку и команду, чтобы запускать проект из того же окна и видеть его логи.

[Скачать DMG](https://github.com/iddictive/PortsKiller/releases/latest) · macOS 13 или новее. Перенесите приложение в Applications. При первом запуске macOS может запросить подтверждение.
