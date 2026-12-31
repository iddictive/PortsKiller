#!/usr/bin/env bash
set -euo pipefail
umask 077
cd "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LABEL=com.iddictive.gemini-mac-mcp
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
mkdir -p "$HOME/Library/LaunchAgents" "$HOME/.gemini-remote"
chmod 700 "$HOME/.gemini-remote"
for logfile in "$HOME/.gemini-remote/launch.stdout.log" "$HOME/.gemini-remote/launch.stderr.log"; do
  [[ ! -L "$logfile" ]] || { echo 'Refusing symlink log'; exit 1; }
  touch "$logfile"; chmod 600 "$logfile"
done
.venv/bin/python - "$PLIST" "$LABEL" <<'PY'
import os, pathlib, plistlib, sys
p=pathlib.Path(sys.argv[1]); label=sys.argv[2]; cwd=pathlib.Path.cwd(); h=pathlib.Path.home()
if p.is_symlink(): raise SystemExit('Refusing symlink launch agent')
config={'Label':label,'ProgramArguments':[str(cwd/'.venv/bin/python'),str(cwd/'server.py')], 'WorkingDirectory':str(cwd), 'RunAtLoad':True,'KeepAlive':True,'ThrottleInterval':15,'ProcessType':'Background','Umask':0o077,'StandardOutPath':str(h/'.gemini-remote/launch.stdout.log'),'StandardErrorPath':str(h/'.gemini-remote/launch.stderr.log'),'EnvironmentVariables':{'PATH':f'{h}/.local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin','HOME':str(h)}}
with p.open('wb') as f: plistlib.dump(config,f)
p.chmod(0o600)
PY
plutil -lint "$PLIST"
DOMAIN="gui/$(id -u)"
if launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1; then launchctl bootout "$DOMAIN/$LABEL"; fi
launchctl bootstrap "$DOMAIN" "$PLIST"
launchctl enable "$DOMAIN/$LABEL"
launchctl kickstart "$DOMAIN/$LABEL"
printf 'LaunchAgent loaded: %s\n' "$LABEL"
