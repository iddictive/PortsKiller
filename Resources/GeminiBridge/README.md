# Gemini → Mac → Antigravity

Private, single-owner MCP bridge for Gemini Web. Streamable HTTP, pinned `mcp 1.30.0`, OAuth 2.1 DCR and PKCE S256, official Antigravity CLI and isolated Chromium. The bridge is not a raw-model proxy and never reads or forwards Antigravity credentials. See [Antigravity Terms, §6](https://antigravity.google/terms/) and [Gemini OAuth guide](https://developers.google.com/connected-apps/mcp/oauth).

## Installation and lifecycle

```sh
./setup.sh
.venv/bin/python test_server.py
./install-launchagent.sh
```


PortsKiller owns the installation at `~/Library/Application Support/PortsKiller/gemini-mac-mcp` (including `.env` and its venv). All runtime state is stored separately in the owner-only `~/Library/Application Support/PortsKiller/MacMCPState` directory: OAuth state, audit/launch logs, runtime settings, bounded activity summary, Antigravity conversation registry and isolated Chromium profile. These are never bundled with source. Standalone source copies also use this canonical state directory; `GEMINI_STATE_DIR` cannot relocate private state elsewhere. An existing older installation must be migrated while its LaunchAgent is stopped; preserve `.env` and all state files, and update or clear legacy `OAUTH_STATE_PATH` / `AUDIT_LOG_PATH` overrides. Setup itself never reads, copies or resets a previous installation's credentials.

LaunchAgent `com.iddictive.gemini-mac-mcp` supervises the signed PortsKiller app in headless worker mode; the Mac MCP interpreter is its direct child. The service stays alive after the GUI closes and is restarted by launchd in the signed-in user's session. It runs from the installed bridge directory, listens on `127.0.0.1:8787` only, logs in `~/Library/Application Support/PortsKiller/MacMCPState` (0600), and uses its own venv. For manual local usage: `./start.sh` (stop LaunchAgent first to avoid port conflict). Check service status:

```sh
launchctl print gui/$(id -u)/com.iddictive.gemini-mac-mcp
lsof -nP -iTCP:8787 -sTCP:LISTEN
```

`.env` is created 0600 with independent generated owner password and static bearer; these aren't printed, committed or passed to subprocess environments. The default `ALLOWED_ROOTS` is `~/GeminiWorkspace`. PortsKiller → Gemini Bridge → Settings can change permitted directories, command profile, capability switches, resource limits, OAuth callbacks and remote AGY availability through a local-only, owner-mode-0600 `~/Library/Application Support/PortsKiller/MacMCPState/runtime_settings.json` (no authentication secrets). Apply & Restart reloads the configuration via the original LaunchAgent; OAuth state is not recreated. Selecting a parent directory grants broad file visibility: review it before exposing it. Credential-like paths, links and private bridge state remain blocked; bridge code/documentation is read-only even if the parent repository directory is selected. Arbitrary credentials stored under innocent filenames cannot be reliably identified by path policy. Never expose sensitive mixed directories to an untrusted client.

## Gemini and Funnel

After Tailscale login, obtain the node's DNS hostname from `tailscale status --json`. Set `PUBLIC_BASE_URL` exactly to `https://<node>.ts.net` and `MCP_ALLOWED_HOSTS` to the matching public hostname plus `127.0.0.1:8787,localhost:8787`. Keep `MCP_HOST=127.0.0.1`, `ENABLE_GUI=0`, `OAUTH_ALLOW_GEMINI_DCR=1`. Public DCR accepts documented Google six redirect families (production, sandbox, test; `/r/<id>` and `/a/<id>`); exact per-client URI match, no arbitrary redirects. An explicit `OAUTH_ALLOWED_REDIRECT_URIS` can be supplied for known callbacks. PortsKiller can also add exact custom HTTPS callbacks and fixed-port loopback HTTP callbacks in local runtime settings; no wildcard redirects. Other MCP clients use the same standard endpoint. Removing an explicit callback invalidates affected clients after restart. Static bearer is local-only. OAuth tokens are hashed on disk, with timestamps, audience and revocation/refresh rotation. Do not share the owner password; type it on the MCP's own HTTPS `/authorize` screen only. Google consumer connector behavior, particularly refresh rotation, must be verified with the real account.

```sh
launchctl kickstart -k gui/$(id -u)/com.iddictive.gemini-mac-mcp
tailscale funnel --bg 8787
tailscale funnel status
```

If Tailscale requires account-level Funnel capability, complete its official first-time enablement and review ACL permissions. Funnel is public Internet, not private Tailnet Serve. Disconnect by `tailscale funnel --https=443 off` (check `tailscale funnel --help` for installed syntax). Stop the local bridge with `launchctl bootout gui/$(id -u)/com.iddictive.gemini-mac-mcp`.

Open [Gemini custom connectors](https://gemini.google.com/customize/connectors), `+ Custom`, enter `https://<node>.ts.net/mcp`, and approve with your generated owner password. Use the owner password from `.env` locally, not the MCP static token. To retrieve it without printing to a terminal history or logs, copy only its value from the file using a trusted local editor; do not paste these credentials into chats. The OAuth page is the only place you enter the owner password.

## Boundaries

- `run_command`: Restricted profile supports `pwd`, `echo`, `sleep`, `ls`, `cat`, `head`, `tail`, `wc`. Workspace profile adds bounded `mkdir`, `touch`, `cp`, `mv` with scoped paths; no shell expansion, pipeline, arbitrary executable or interpreter. Use scoped `agy_run` for engineering tasks. This is intentional: a denylist cannot confine general shell execution.
- `batch_commands`: sequential commands, stop-on-error option, shared deadline and per-command output/exit status.
- `edit_file`: literal or regex replacement for explicit files; dry run by default displays bounded unified diffs.
- `search_files`: bounded filename and content search; regex uses ripgrep with safely opened input and a bounded isolated Python fallback; literal search uses Python.
- `move_to_trash`: regular files only, no overwrite or permanent deletion. Directories and cross-volume moves fail closed.
- `read_file`, `write_file`, `list_dir`: dedicated workspace, resolved paths, descriptor traversal, no symlink escapes or hardlinked reads, bounded output/write. Secret paths denied. Logs contain metadata rather than prompt or command contents.
- `agy_run` / `agy_resume`: official unmodified CLI, forced sandbox, per-session permission settings, no slash commands, isolated embedded CLI server, plan/accept-edits only, no auto-approve-all. Resume only bridge-created conversation IDs bound to their original workspace; registry persisted in the private bridge state directory, not a global conversation listing. `agy_usage` uses official CLI. `AGY_ENABLE_REMOTE=0` is safe default; enable only after user-authorized local acceptance, on a dedicated workspace. This is **not** an independent macOS security boundary for the entire official harness; a dedicated account or VM is recommended for hostile/untrusted requests. Do not share access with other users.
- Chromium: `~/Library/Application Support/PortsKiller/MacMCPState/chromium-profile`, headless, exact owner-configured `BROWSER_ALLOWED_HOSTS`, downloads/redirects blocked, click opt-in (default off), no active Safari. No personal sign-ins in the isolated profile. DNS preflight is not a full OS network sandbox.
- Desktop screen and GUI controls disabled for Funnel; do not enable Accessibility/Screen Recording for the public bridge. Optional GUI is local-only. `peekaboo` unnecessary for current isolated Chromium workflow.
- Subprocess output drains incrementally with bounded capture, timeout and cancellation terminate process groups.

## Performance and disk

Keep cold, stateless `agy -p --output-format json` for one-off tasks. For a truly multi-step conversation, [official stream-json input](https://antigravity.google/docs/cli/headless/) keeps one process and reduces startup overhead; ACP offers asynchronous, session-aware lifecycle. Introduce a per-conversation worker (one cwd, one owner, one serialized queue, idle TTL, cancellation, cap on workers) only after measuring cold vs first and subsequent warm turns; never use persistent sessions as a raw inference endpoint. The deployed code intentionally keeps cold process isolation and avoids shared active conversation/server state. No claim yet about warm speedup.

APFS `cp -cR` can clone a selected project onto the same APFS volume without initially duplicating unchanged data. Clone workspace code/assets only when two writers conflict, no credentials or runtime caches. For JS, keep pnpm's shared content-addressed store and install from lockfile in each isolated checkout; do not symlink writable `node_modules` across concurrently edited projects. No backup copies were created by this installation.

### Local command profiles and capabilities

The restricted profile provides literal scoped file inspection commands; workspace adds bounded mkdir/touch/cp/mv; Turbo additionally enables bounded regular-file stat, sha256, sort, uniq and diff. No profile runs an unrestricted shell, interpreter, arbitrary executable, network command or system-process kill. PortsKiller local configuration optionally defines exact booleans `file_read`, `file_write`, `trash`, `commands`, `browser` (existing default: enabled) and `agy_enabled`. Disabled read/write/commands also blocks AGY or equivalent command operations to avoid alternate access paths. Limits may be set within 1–600 seconds, 1 KiB–1 MB output, and 1 KiB–10 MB file read/write. All operations still obey scoped paths, isolation and aggregate budgets. Apply & Restart to activate changes.


## Per-client authorization (OWN)
OAuth authenticates a client; it does not authorize unrestricted computer access. A new client can discover tools, but resource calls are denied until the local owner grants the exact authenticated alias. Board membership is separately approved. The authenticated, direct loopback-only `/own/client-policy` endpoint exposes eligible aliases and current grants to the local owner. New clients support expiring metadata and scoped file permissions; command execution, AGY sessions, shared Chromium and native GUI remain denied until their independent scoped adapters are verified. The metadata view omits hostname, frontmost app, Git and project paths.

For an existing owner-approved deployment only, the optional private environment setting `OWN_LEGACY_CLIENT_ALIAS` preserves the previous non-GUI capability surface for one exact authenticated alias; it is unset on a fresh installation. Do not choose by client name and do not copy an alias into distributed source. Remove the setting and restart to retire that compatibility permission. Static owner credentials remain direct-loopback-only and must not be used through the public tunnel.

### Native desktop loopback OAuth

An owner may enable `allow_native_loopback_callbacks` in private runtime settings (or `OAUTH_ALLOW_NATIVE_LOOPBACK_CALLBACKS=1` for a legacy configuration). It accepts only literal loopback callbacks compatible with Codex desktop: an explicit port at `http://127.0.0.1`, exact `/callback` or a bounded opaque callback ID. The full registered URI remains exact at authorization and exchange; PKCE S256, state, owner authentication and per-client policy remain required. The option is off by default, cannot register external HTTP hosts, and does not confer any resource access. The web ChatGPT redirect remains a separate exact HTTPS allowlist entry.
