#!/usr/bin/env bash
set -euo pipefail
umask 077
cd "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LABEL=com.iddictive.gemini-mac-mcp
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
mkdir -p "$HOME/Library/LaunchAgents"
.venv/bin/python - "$PLIST" "$LABEL" <<'PYTHON'
import os, pathlib, plistlib, sys, stat, tempfile, subprocess
from bridge_paths import ensure_state_dir
p=pathlib.Path(sys.argv[1]); label=sys.argv[2]; cwd=pathlib.Path.cwd(); h=pathlib.Path.home()
state=ensure_state_dir()
app_exe=pathlib.Path(os.environ.get('PORTSKILLER_APP_EXECUTABLE','/Applications/PortsKiller.app/Contents/MacOS/PortsKiller'))
bundle=app_exe.parents[2]
if (bundle.suffix != '.app' or app_exe != bundle/'Contents/MacOS/PortsKiller'
    or app_exe.resolve() != app_exe or not app_exe.is_file() or not os.access(app_exe,os.X_OK)):
    raise SystemExit('PortsKiller app executable required')
meta=plistlib.loads((bundle/'Contents/Info.plist').read_bytes())
try:
    version=tuple(int(part) for part in meta['CFBundleShortVersionString'].split('.'))
except (KeyError, ValueError):
    raise SystemExit('Unsupported PortsKiller app version')
if meta.get('CFBundleIdentifier')!='com.md.PortsKiller' or version < (0,15,5):
    raise SystemExit('PortsKiller 0.15.5 or later required')
if subprocess.run(['/usr/bin/codesign','--verify','--deep','--strict',str(bundle)],
                  stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,timeout=20).returncode:
    raise SystemExit('PortsKiller app signature verification failed')
probe=subprocess.run([str(app_exe),'--mcp-worker-capable'],capture_output=True,timeout=5)
if probe.returncode or probe.stdout.strip()!=b'1':
    raise SystemExit('App does not support the Mac MCP worker')
if p.is_symlink(): raise SystemExit('Refusing symlink launch agent')
for name in ('launch.stdout.log','launch.stderr.log'):
    fd=os.open(state/name, os.O_WRONLY|os.O_CREAT|os.O_APPEND|os.O_NOFOLLOW|os.O_NONBLOCK, 0o600)
    try:
        st=os.fstat(fd)
        if not stat.S_ISREG(st.st_mode) or st.st_uid != os.getuid() or st.st_nlink != 1:
            raise SystemExit('Refusing unsafe launch log')
        os.fchmod(fd,0o600)
    finally:
        os.close(fd)
config={'Label':label,'ProgramArguments':[str(app_exe),'--run-mcp-worker'],
        'WorkingDirectory':str(cwd),'RunAtLoad':True,'KeepAlive':True,'ThrottleInterval':15,
        'ProcessType':'Background','Umask':0o077,
        'AssociatedBundleIdentifiers':['com.md.PortsKiller'],
        'StandardOutPath':str(state/'launch.stdout.log'),'StandardErrorPath':str(state/'launch.stderr.log'),
        'EnvironmentVariables':{'PATH':f'{h}/.local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin',
                                'HOME':str(h),'GEMINI_STATE_DIR':str(state)}}
fd,temp=tempfile.mkstemp(prefix='.macmcp-launch-',dir=p.parent)
try:
    with os.fdopen(fd,'wb') as f:
        os.fchmod(f.fileno(),0o600)
        plistlib.dump(config,f)
    os.replace(temp,p)
finally:
    if os.path.exists(temp):
        os.unlink(temp)
PYTHON
plutil -lint "$PLIST"
DOMAIN="gui/$(id -u)"
if launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1; then
  launchctl bootout "$DOMAIN/$LABEL"
  for attempt in {1..20}; do
    if ! launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1; then break; fi
    sleep 0.25
  done
fi
launchctl enable "$DOMAIN/$LABEL"
for attempt in {1..5}; do
  if launchctl bootstrap "$DOMAIN" "$PLIST"; then break; fi
  if launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1; then break; fi
  if [[ "$attempt" == 5 ]]; then exit 1; fi
  sleep 0.5
done
launchctl kickstart "$DOMAIN/$LABEL"
printf 'LaunchAgent loaded: %s\n' "$LABEL"
