# Changelog

## 0.15.5 (local)

### Improved
- The signed PortsKiller background worker supervises its own Mac MCP child under the existing LaunchAgent. Closing the UI does not stop remote access; the worker uses the same private configuration. macOS protected resources still require user-approved system permissions.

## 0.15.4 (local)

### Improved
- Remote Access becomes a compact host-first control center with live client-to-tool activity, process controls, a setup flow, and app-owned storage.
- Turbo offers scoped command operations, capability switches, and bounded resource limits. Existing OAuth state remains intact during storage migration.

## 0.15.3 (local)

### Added
- Connectors (⌘7): standard MCP profiles, native status, local and public OAuth health, guided setup, start/stop/restart of a managed bridge, and a menu bar link indicator.
- Local configuration for workspace roots, command profile and Antigravity access; credentials and OAuth state stay with the existing bridge.

## 0.15.2

### Improved
- Simplified the **Spending** overview into one compact summary card (donut, budget progress, category filter, and daily spend chart) above a single clean list of connected services without duplicate sections or text clutter.
- Stripped prose, extra cards, and nested headers out of the **Spending** setup modals (**Services**, **Google**, **Plans**, provider setup, and budget) for faster scanning and one-click setup.

## 0.15.1

### Added
- Sign in to Google Cloud directly from **Spending → Google & CSV** using your local Google account, with automatic active-account detection and one-click BigQuery billing table discovery (`Auto-find table`, metadata-only with zero query cost).

### Improved
- Redesigned all **Spending** setup modals (**Live APIs**, **Google & CSV**, **Fixed Plans**, provider connection, and monthly budget) to match PortsKiller’s translucent glass window design with consistent inputs, switches, and clear button hierarchy.

## 0.15.0

### Added
- Dedicated **Spending** (`⌘6`) sidebar tab with monthly burn, daily pace, budget gauge, category breakdown chart, daily and per-service bar charts, and expandable provider rows.
- Read-only billing, credit, quota, and usage tracking for 20 developer and AI services (OpenAI, Anthropic, OpenRouter, DeepSeek, xAI, fal.ai, ElevenLabs, Firecrawl, Tavily, Vercel, Cloudflare, Railway, DigitalOcean, Supabase, Neon, Resend, GitHub Billing, Cursor Team, PostHog, and Stripe), alongside Google Cloud CSV/BigQuery imports, FOCUS CSV imports, and fixed monthly subscriptions stored in macOS Keychain.

### Improved
- **Workspace** (`⌘5`) now focuses on repository Git state, local runtime links, and GitHub delivery without billing clutter.
- Redesigned the menu bar popover with a three-column CPU, RAM, and Swap meter strip, clear 0–100% per-row CPU percentages, and a balanced six-row list.

## 0.14.0

### Added
- Compact CPU, RAM, and Swap meter card in the main sidebar above **Settings**, with one-click jump to **Activity**.
- Rolled-up RAM, CPU, listening ports, expandable child processes, and default RAM sorting in the menu bar **Apps** tab.

### Improved
- Promoted **Dev** (`⌘1`) to the default opening tab, followed by **Agents** (`⌘2`), **Ports** (`⌘3`), **Activity** (`⌘4`), and **Workspace** (`⌘5`).
- Simplified the menu bar item to a clean terminal icon and live tabular metric.
- Hid background macOS system daemons by default in the menu bar popover, with a toggle when you need to inspect them.

### Fixed
- Opening a non-Git folder from **Agents** now reveals it in Finder instead of showing a Git repository error.
- Agent command rows expand inline to show child processes and paths, and parent RAM totals stay stable while expanded.

## 0.13.0

### Added
- Expandable parent-to-child process trees in **Activity** and the menu bar popover, with real macOS app icons, clickable port and workspace chips, and a **Tree / Flat** switch.
- Attention signals for high swap pressure, runaway or growing RAM, orphan port listeners, and duplicate dev servers.
- Verified stop preview that separates stoppable child processes from protected apps before stopping a process tree.
- One-click navigation across **Activity**, **Agents**, **Dev**, **Ports**, and **Workspace**.

### Improved
- Rolled-up RAM and CPU totals across parent-child process trees without double counting.
- Clearer labels for local helper processes and background language servers so they no longer show up as unknown listeners.
- Replaced ambiguous menu bar status dots with a clean monochrome icon, tabular readout, and detailed hover summary.

## 0.6.0

- Moved the native window controls into the sidebar and removed the separate title strip.
- Search hints remain distinct from typed text. Clicking outside Search dismisses focus without erasing the query or swallowing the click.
- Status shows how long ago the app scanned. Pause keeps the last results visible; resume refreshes immediately.
- Agents and Dev share quick actions for eligible processes: reveal in Finder, copy, inspect, and stop. Claude Code, Claude Desktop, and Codex are distinguished in activity.
- Right-click the menu bar icon to search Apps or Processes, filter process types, and see RAM usage.

## 0.5.0

- Right-click the menu bar icon to search running apps and ask them to quit normally. Left-click opens the process window.
- Agents now groups local Codex commands separately from runtimes and services. Sort by RAM, expand rows for context, and copy individual or grouped process IDs.
- Stop eligible local command groups after confirmation. Codex runtimes and services such as Computer Use, hooks, and the artifact runtime remain read-only.
- Search across Agents, Dev, Ports, and Activity in the updated native process window.

## 0.2.0

- Resizable native windows preserve their size, with compact process cards, inline actions, and grouped preferences.
- Update checks include release notes and explicit errors, and verify the app identity and version before installation with rollback on failure.
- Processes without a known restart command offer project setup; session recovery is disabled behind a feature flag.

## 0.1.0

- Initial release with TCP listener inspection, saved projects, process controls, and system resource monitoring.
