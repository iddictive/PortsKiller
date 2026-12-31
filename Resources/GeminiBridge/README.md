# Gemini → Mac → Antigravity

Private, single-owner MCP bridge for Gemini Web. Streamable HTTP, pinned `mcp 1.30.0`, OAuth 2.1 DCR and PKCE S256, official Antigravity CLI and isolated Chromium. The bridge is not a raw-model proxy and never reads or forwards Antigravity credentials. See [Antigravity Terms, §6](https://antigravity.google/terms/) and [Gemini OAuth guide](https://developers.google.com/connected-apps/mcp/oauth).

## Installation and lifecycle

```sh
./setup.sh
.venv/bin/python test_server.py
./install-launchagent.sh
```

LaunchAgent `com.iddictive.gemini-mac-mcp` is restarted by launchd in the signed-in user's GUI session. It runs from this directory, listens on `127.0.0.1:8787` only, logs in `~/.gemini-remote` (0600), and uses its own venv. For manual local usage: `./start.sh` (stop LaunchAgent first to avoid port conflict). Check service status:

```sh
launchctl print gui/$(id -u)/com.iddictive.gemini-mac-mcp
lsof -nP -iTCP:8787 -sTCP:LISTEN
```

`.env` is created 0600 with independent generated owner password and static bearer; these aren't printed, committed or passed to subprocess environments. The default `ALLOWED_ROOTS` is `~/GeminiWorkspace`. PortsKiller → Gemini Bridge → Settings can change permitted directories, command profile and remote AGY availability through a local-only, owner-mode-0600 `~/.gemini-remote/runtime_settings.json` (no authentication secrets). Apply & Restart reloads the configuration via the original LaunchAgent; OAuth state is not recreated. Selecting a parent directory grants broad file visibility: review it before exposing it. Credential-like paths, links and private bridge state remain blocked; bridge code/documentation is read-only even if the parent repository directory is selected. Arbitrary credentials stored under innocent filenames cannot be reliably identified by path policy. Never expose sensitive mixed directories to an untrusted client.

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
- Chromium: `~/.gemini-remote/chromium-profile`, headless, exact owner-configured `BROWSER_ALLOWED_HOSTS`, downloads/redirects blocked, click opt-in (default off), no active Safari. No personal sign-ins in the isolated profile. DNS preflight is not a full OS network sandbox.
- Desktop screen and GUI controls disabled for Funnel; do not enable Accessibility/Screen Recording for the public bridge. Optional GUI is local-only. `peekaboo` unnecessary for current isolated Chromium workflow.
- Subprocess output drains incrementally with bounded capture, timeout and cancellation terminate process groups.

## Performance and disk

Keep cold, stateless `agy -p --output-format json` for one-off tasks. For a truly multi-step conversation, [official stream-json input](https://antigravity.google/docs/cli/headless/) keeps one process and reduces startup overhead; ACP offers asynchronous, session-aware lifecycle. Introduce a per-conversation worker (one cwd, one owner, one serialized queue, idle TTL, cancellation, cap on workers) only after measuring cold vs first and subsequent warm turns; never use persistent sessions as a raw inference endpoint. The deployed code intentionally keeps cold process isolation and avoids shared active conversation/server state. No claim yet about warm speedup.

APFS `cp -cR` can clone a selected project onto the same APFS volume without initially duplicating unchanged data. Clone workspace code/assets only when two writers conflict, no credentials or runtime caches. For JS, keep pnpm's shared content-addressed store and install from lockfile in each isolated checkout; do not symlink writable `node_modules` across concurrently edited projects. No backup copies were created by this installation.
