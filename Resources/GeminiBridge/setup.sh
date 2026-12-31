#!/usr/bin/env bash
set -euo pipefail
umask 077
cd "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PYTHON_BIN="${PYTHON_BIN:-/opt/homebrew/bin/python3.14}"
[[ -x "$PYTHON_BIN" ]] || PYTHON_BIN="$(command -v python3)"
"$PYTHON_BIN" -c 'import sys; assert sys.version_info >= (3,10), "Python 3.10+ required"'
[[ -d .venv ]] || "$PYTHON_BIN" -m venv .venv
.venv/bin/python -m pip install -r requirements.txt
.venv/bin/python -m playwright install chromium
mkdir -p "$HOME/GeminiWorkspace"
.venv/bin/python -c 'from bridge_paths import ensure_state_dir; ensure_state_dir()'
.venv/bin/python - <<'PY'
import os, pathlib, secrets, stat
from bridge_paths import state_dir
p = pathlib.Path('.env')
if p.exists() or p.is_symlink():
    st = p.lstat()
    if not stat.S_ISREG(st.st_mode) or st.st_uid != os.getuid() or st.st_nlink != 1:
        raise SystemExit('Unsafe .env path')
    p.chmod(0o600)
    print('Existing .env preserved')
else:
    lines = pathlib.Path('.env.example').read_text().splitlines()
    values = {'MCP_AUTH_TOKEN': secrets.token_urlsafe(48), 'OAUTH_OWNER_PASSWORD': secrets.token_urlsafe(48), 'AGY_BIN':str(pathlib.Path.home()/'.local/bin/agy')}
    fd = os.open(p, os.O_WRONLY|os.O_CREAT|os.O_EXCL|os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd,'w') as f:
        for line in lines:
            key=line.partition('=')[0]
            f.write((key+'='+values[key] if key in values else line)+'\n')
    print('Generated independent credentials in .env (0600); not displayed.')
PY
printf '%s\n' 'Setup complete. Run .venv/bin/python test_server.py before ./start.sh.'
