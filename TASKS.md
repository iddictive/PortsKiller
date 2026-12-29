# PortsKiller tasks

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

Owner request: opt-in PortsKiller
mode, pick a field with one click, rotate a configured pool every random
5–30 minutes, stop with Escape. Use visible local automation, not a hidden
background item. Never change focus, overwrite an existing draft, or send into
a different window or field. Acceptance: exact-field send and Escape before the
next tick in an unlocked GUI, plus a focus-change/no-write scenario.

Local source checkpoint `5d2cfa3`: Swift 6 typecheck and linked executable
passed, and the separate ad-hoc-signed preview bundle passed signature
verification. This shell saw zero displays; actual AX selection, sending
on Return and Escape in another app still need an unlocked receiving test.
The installed app and public release were not replaced.

Owner requested installation.
Installed signed local build `2026112701` in Applications and verified the
running app from that path. Retained the previous bundle for rollback. Prompt
repetition was not armed and the public release did not change.

Owner retry: selecting the
ChatGPT message field turns the mode off. Keep selection open through
unrecognized clicks and resolve the real editable field inside AX wrappers.
Require concrete focus and emptiness before any write or Return; verify the
actual ChatGPT composer with no automatic send to the user's chat.

Follow-up local build `2026112702` is installed and running. Capture now
stays armed after an unsupported click and can resolve a focused field inside
an accessibility wrapper. The native GUI probe confirmed an AX wrapper is
possible; successful selection and send in the user's exact ChatGPT field
have not yet been observed. No live chat message was sent for verification.

Owner follow-up: provide dozens of ready-to-edit
continuation messages and gradual, interruptible input. Do not send a partial
message if Escape is pressed, the user edits the field, or the target changes.

Local build `2026112703` is installed and running: 36 distinct editable
defaults, gradual chunked input with prefix/focus revalidation, and no Return
after cancellation or divergence. Compilation, signature and installed process
verified. Did not auto-send a message into the user's ChatGPT session.

Owner report: Activity and Repeat
Prompts should switch like normal separate macOS windows. Keep a single native
lifecycle owner, preserve the most recently used window on app reopen, and
settle the transient status popover before focusing the requested window.

Installed build `2026112704`. Native macOS Window-menu smoke opened Activity
and Repeat Prompts, confirmed one window of each type, and verified normal app
reopen returned to Repeat Prompts and then to Activity after switching. Did not
arm prompt repetition or test any external window manager.

Owner actual status-item feedback:
left-click must restore the most recent open utility window (including Repeat
Prompts when Activity closed), or show the chooser if none are open. Right-click
opens the chooser. Verify through the status item, not only the Window menu.

Build `2026112708` installed and running. Verified with a mouse click on
the actual menu-bar item: cold click opens the system chooser, choosing
Repeat Prompts does not create Activity, and after explicitly opening and
closing Activity, clicking the item restores Repeat Prompts over another
foreground app. No prompt was armed or sent during the window test.

Owner sleep/lock report: preserve
the selected field across a temporary display/system sleep or inactive session
and cancel in-flight input. Recheck the same unlocked, foreground, empty
field before resuming the normal interval. Never input into the lock screen.

Installed build `2026112709`; ad-hoc-signed local executable verified and
running. Bound workspace sleep/wake and inactive/active notifications plus a
secure-input/console check to prompt cancellation and resume. On this Mac
CoreGraphics reports `kCGSSessionOnConsoleKey`. Current in-flight lock test
is still open: do not lock the live user session remotely or arm an
unidentified ChatGPT conversation.
