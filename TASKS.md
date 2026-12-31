# PortsKiller tasks

## Smart Process Manager & Menu Bar Overhaul

Upgrade PortsKiller from a flat process/port table into an intelligent native macOS process, dependency, and workspace manager — without adding visual clutter or opaque card-in-card slabs (`check_macos_ui_slop.py` 0 findings):

- **Real process ancestry & nesting (parent ↔ child ↔ workspace graph):**
  - Build a unified live process graph from `PPID`/process-group/cwd/bundle ownership so apps, editors, AI agents, helper pools, dev servers, and listening ports connect into real expandable trees (e.g., expanding an IDE or agent shows its language servers, MCP bridges, child dev servers, and exact listening ports indented cleanly underneath with rolled-up total RAM/CPU and per-child attribution).
  - Cross-link every entity: clicking a port jumps to its owning process/workspace; clicking a workspace surfaces its live dev servers, agents, listening ports, and Git state in one connected view; support safe cascade-stop (stop parent + verified child dev servers) and orphan/zombie listener cleanup with clear preview of what will stop.
  - Surface concise, actionable smart signals (runaway RAM growth, duplicate dev servers on the same project, orphan listeners holding ports, high swap pressure) instead of passive raw rows.
- **Solid native macOS menu bar presence (replace cryptic `[>_] 30% • 🔴` dots):**
  - Remove the ambiguous white swap dot (`●`) and red warning dot (`🔴`) in `MenuBarIcon`.
  - Design a crisp, dignified native macOS menu bar status item (custom template icon + clean metric or subtle compact dual-bar / semantic tint when memory/swap pressure or listener warnings occur, with clear hover tooltip & zero mystery dots).
  - Upgrade the LKM quick popover into a smart command center: expandable app/process groups with real macOS app icons (`NSWorkspace.shared.icon`), live RAM/CPU heat, port badges, quick safe-kill / reclaim-memory actions, and instant jump into the owning tab in the main window.
- **Delivery & verification:**
  - Respect all native macOS vibrancy glass rules (zero opaque grey slabs on translucent windows, max 1 card depth, clickable metric sorting defaulting to `RAM ↓`, `check_macos_ui_slop.py` 0 findings, `check_macos_runtime_safety.py` 0 findings).
  - Build signed Release `.app` via `scripts/build-app.sh`, install into `/Applications/PortsKiller.app`, verify live on real running Mac processes (menu bar item, LKM popover, expandable parent→child trees, cross-links), and push clean code-only commits to public `origin/main` (zero private paths, repo names, secrets, or bills).

## Operations: cloud costs and workspace status

Owner asked for one macOS app for ports, local work and cloud costs. Keep the public PortsKiller workspace and its existing verified process controls. Reproduce only read-only cloud and Git workflows without transferring private code or configuration. Offer Google spend before and after credits, scoped Gemini filtering, report provenance, local cache with no credentials, and a selected workspace’s actual Git state. No cloud resources are created and no query runs in the background.

### Project control center · 16 December

The customer opens **Operations → Workspace**, picks an already saved project or a Git folder, and answers: what changed, what runs on the Mac, who owns each port, and what shipped. **Spending** answers what each provider actually reported for its stated period, separately from limits, forecasts, credits, and invoice balances. Publish the verified package in the existing public repository; no private code, history, credentials, customer URLs, real bills, or default paid services.

- Repository: local branch/upstream/divergence, recent history, credential-free origin. Stage 2: diff/selection, explicit fetch and review-before-push; never silently reset, force-push, rebase, open PRs, redeploy, or delete another agent's checkout.
- Runtime: one owner for existing scanner, start/stop and logs; relate a workspace to known listeners and local agent commands. Stage 2: attributable task/log timeline, one-click open logs or hand off to normal Ports/Agents. Don't imply coverage of cloud agents or stop unverified process groups.
- Delivery: GitHub workflow/deployment status from CLI auth, on request. Then distinguish deployed commit, pending/running build, rejected deployment and unavailable permission per verified service. Provider priority: GitHub Pages/Actions, Cloud Run, Cloudflare, DigitalOcean; only add Vercel if a current linked project is found.
- Costs: Google Cloud report CSV or existing BigQuery Billing export (manual, capped query); OpenAI costs and DigitalOcean usage require billing-capable credentials and refresh only on request. Only aggregate compatible currency, source period and basis; do not report missing data as zero. Look next at Cloudflare billed usage, Vercel FOCUS export, Supabase invoices and other documented exports. Distinguish Gemini via linked Cloud Billing from an API key; no inference call to estimate spend.
- Entry credential flows use existing CLI identity or a one-shot token, not the repo/config/plaintext. Add native Keychain only when there is a stable signing identity and a clear disconnect/revoke path. Cache only the latest local report per provider where useful; no background polling, new services or permanent test stacks.
- First acceptance: flow for one saved local repo (open → Git/Ports/CI → back), one real Google auth and one billing fixture with credits, separate auth and missing-data states, then source/release verification. Check native workspace at minimum width before publishing. Keep unrelated private local commits out of public main.

## Make the quick process context useful

Local `ea98397`: show a recognized runtime, verified Git project and verified
parent agent when available. Never turn a generic Node script into a Next.js
server from a loose argument match. Search still accepts PID and the
underlying identity checks still govern Stop. Compact the quick panel and
status-item padding without crowding the process labels.

Native offscreen scan recognized two real Next.js processes
and rendered the 328pt panel. Swift build passed; the Mac command-line tools
did not provide XCTest. **Current readback (12 Dec):** installed Mac app is
0.6.0 (build 2026112709); [public v0.10.0](https://github.com/iddictive/PortsKiller/releases/tag/v0.10.0)
has a published DMG and checksum. No update was installed during this check.
The [public tag comparison](https://github.com/iddictive/PortsKiller/compare/v0.6.0...v0.10.0)
changes only the changelog and repository cover, not app code. Check the
native interaction on the installed build first; the public DMG is a separate
packaging check, not proof of the installed binary or a prerequisite.
For the native acceptance gate, open the actual right-click menu and switch to
Processes with two similarly named Next.js servers in different Git projects:
one started under Codex and one from a normal terminal. Each row must show its
own project and PID; only the first may show Codex. Search by each project and
each exact PID, then leave the menu open through two four-second scans and
repeat the searches. Record time to first populated list and any lag while
typing during refresh. Stop only the disposable servers started for the check.
The Nov 26 shell session exposed no native screens, so this gate is still
open. Run the normal release tests on a host with XCTest; publishing is a
separate step.

## Correct the 0.5.0 workspace and menu bar regressions

Agents, Dev and Ports must expose safe actions in a stable trailing column.
Agent Details must leave the list in place. Make the workspace search prompt
readable, keep the header on the same material as the list, and avoid awkward
scroll-edge fading.

Find local Codex and Claude Code work without mistaking runtimes and services
for stoppable commands. Show verified repository folders, resource use, and
command identity. On menu-bar right-click, provide Apps and Processes with
separate searches, process categories, and confirmed close/stop for verified
targets; do not limit process search to heavy activity.

Local verification uses the current native views at minimum width and an
observed SIGTERM on a disposable child only. Verify the real right-click
popover once the user's GUI session is available; offscreen rendering does
not prove the interaction. A public release is separate.

Workspace chrome: keep the native close/minimize/zoom buttons over the navigation
rail and the title/search on the same full-height material. Check on a native
window capture that the first 28pt use the same backdrop as the content; this
seam is not visible in a SwiftUI-only screenshot. At minimum and ordinary width,
switch routes and scroll: the search stays anchored and its prompt fits.

Search: the empty prompt must be more subdued than input but readable on both
light and dark glass. A click outside releases focus without deleting the query
or consuming the clicked control's action. Check both workspace and quick search.

Footer: show time since the selected view's last completed scan. Pause freezes
automatic workspace scans, not the results or their age; manual refresh remains
available and resume refreshes immediately. The menu-bar system meter is separate.

## Repeat configured prompts into one selected field

Opt-in PortsKiller mode: pick an editable AX field with one click, rotate an editable prompt pool on a randomized 5–30 minute interval, and stop immediately on Escape. Never steal focus, overwrite an existing draft, send into a different window/field, or write while locked/asleep/in secure input. Keep Repeat Prompts and Activity as separate native macOS windows with clean sleep/wake cancellation and resume revalidation.

## Gemini Bridge control

- Keep the existing MCP LaunchAgent as the sole process supervisor. PortsKiller observes and controls it, without duplicating the service, moving the project, or reading/displaying credentials.
- Show a live state in the menu bar and Quick Apps, a dedicated workspace destination, launchd PID, local/public HTTPS checks and sanitized OAuth/activity metadata. Preserve OAuth state across restart; stop must affect only the bridge, never shared Tailscale.
- Verify native tab and menu route, exact installed bundle, no-token HTTP rejection, and the same approved clients after a controlled restart. Do not publish the local integration or machine-specific secrets.
- Connectors is user-independent: saved standard MCP URLs, status and copyable client instructions, managed Mac MCP as a preset, exact OAuth callback registration, and guided setup for a user's own Tailscale account/device. No literal machine domain, real OAuth secret or private path in distributable resources.
- The Tailscale account login, device authorization and public Funnel consent are explicit user actions. Each Mac needs its own running bridge; a saved remote MCP URL monitors its endpoint but does not imply control of that remote OS.

## PortsKiller-owned MCP storage and live activity

- Move the verified existing bridge and its private state into Application Support/PortsKiller without duplicating credentials. Background launchd service remains under one stable label associated with the app and launches its headless worker, which supervises the actual Python child; closing the control surface must not stop it. Persist connector profiles and access settings as atomic owner-only files, preserve existing projects and general preferences.
- Turbo adds bounded engineering commands, explicit file/command/browser/AGY capability switches and limits; it never enables unrestricted shell, system-destructive commands, unbounded output or public GUI.
- Show real authenticated client names (registered/self-reported identity), per-call activity, duration and history; no prompts, paths, parameters or credentials. Make status, activity, settings and setup a coherent native control center, not a long flat form.
- Acceptance: verify existing OAuth and HTTPS before/after the move, actual tool/telemetry probes, controlled capability denial, private file modes, live native Connectors on the installed build, no new persistent duplicate state or secret copies.
