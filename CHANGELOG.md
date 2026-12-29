# Changelog

## 0.15.0

- Promoted **Spending** (`⌘6`) to its own top-level sidebar tab and streamlined **Workspace** (`⌘5`) into a dedicated Git, runtime, and delivery view without duplicate cloud/billing cards.
- Built a configurable FinOps dashboard with native infographics: Hero Burn & Pace strip with budget gauge, interactive Category Share donut chart, Daily Spend & Top Services bar charts (with Cloud Run and Gemini breakdowns), and expandable connected service rows.
- Added verified read-only Billing, Credit, Quota, and Usage API integrations for **20 developer & AI services** (OpenAI, Anthropic, OpenRouter, DeepSeek, xAI, fal.ai, ElevenLabs, Firecrawl, Tavily, Vercel FOCUS JSONL, Cloudflare, Railway GraphQL, DigitalOcean, Supabase, Neon, Resend, GitHub Billing, Cursor Team, PostHog US/EU, Stripe Fees), alongside Google Cloud CSV/BigQuery, FOCUS CSV, and customizable fixed monthly subscriptions (Cursor Pro, Claude Max, ChatGPT Pro, Vercel Pro, Supabase Pro, etc.) with macOS Keychain storage.
- Redesigned the quick popover system strip into a balanced 3-column CPU, RAM, and Swap micro-meter bar, normalized row CPU to the 0–100% host scale (preventing 4-digit wraps), sized the list cleanly to 6 rows, removed the non-native `×` header and footer sparkle buttons, and softened the search focus ring.

## 0.14.0

- Put **Dev** first (`⌘1`) as the default primary tab followed by **Agents** (`⌘2`), **Ports** (`⌘3`), **Activity** (`⌘4`), and **Operations** (`⌘5`).
- Moved the system resource monitor (CPU, RAM, and Swap) into a compact visual meter card in the main sidebar above **Settings**, with one-click jump to **Activity**.
- Simplified the menu bar indicator to a clean rounded terminal prompt (`>_`) and tabular metric with zero side dots or extra bars.
- Enriched the quick popover **Apps** tab with live rolled-up RAM, CPU activity, listening ports, expandable child processes, and default `RAM ↓` sorting.
- De-cluttered **Processes** in the quick popover and **Activity**: removed stacked warning banners and read-only padlock icons, hid macOS system daemons by default in the quick panel (still toggleable), and stabilized parent row RAM totals while expanded.
- Fixed non-Git folder clicks in **Agents** (revealing folders in Finder instead of opening an Operations Git error) and made agent command rows expand inline to show child processes and paths.

## 0.13.0

- Added a unified live process graph (`PPID`, process group, working directory, `.app` bundle, Git workspace, and listening ports) with non-double-counted rolled-up RAM and CPU.
- Replaced flat process lists in **Activity** and the quick menu bar popover with expandable parent-to-child trees, real macOS app icons, inline clickable port and workspace chips, and a **Tree / Flat** toggle.
- Added smart anomaly signals (high swap pressure, runaway or growing RAM, orphan port listeners, duplicate dev servers) and a verified cascade-stop preview that isolates protected children before sending `SIGTERM`.
- Added cross-tab navigation across **Activity**, **Agents**, **Dev**, **Ports**, and **Operations → Workspace**.
- Replaced the ambiguous white swap dot and red warning dot in the menu bar with a custom monochrome template glyph, crisp tabular readout, compact semantic pressure bar, and detailed tooltip.
- Improved classification of local helper daemons (such as `codex-hooks-rs` and bundled language servers) so they stop appearing as unknown listeners.
- Added `--scan-graph` and CLT-safe `--run-self-tests` CLI diagnostics.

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
