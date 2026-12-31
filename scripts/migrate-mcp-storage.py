#!/usr/bin/env python3
"""Move an existing local Mac MCP installation into PortsKiller's private storage.

Only the known user-owned service is moved. Existing credentials and OAuth files
are never printed or duplicated on disk. Rollback uses the original directory
moves and in-memory source/config bytes if the new runtime cannot start.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import plistlib
import re
import stat
import subprocess
import tempfile
import time
import urllib.error
import urllib.request
from pathlib import Path

LABEL = "com.iddictive.gemini-mac-mcp"
MANIFEST = (
    "server.py", "oauth_proxy.py", "browser_helper.py", "scoped_edit_helper.py",
    "bridge_paths.py", "bridge_activity.py", "own_board.py", "own_client_policy.py", "own_project_registry.py", "own_checkout_evidence.py", "test_server.py", "test_bridge_activity.py", "test_own_board.py", "test_own_client_policy.py", "test_policy_integration.py", "test_own_project_registry.py", "requirements.txt",
    "setup.sh", "start.sh", "install-launchagent.sh", ".env.example", "README.md",
)

def safe_dir(path: Path, private: bool = True) -> None:
    info = path.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or path.resolve() != path:
        raise RuntimeError("Unverified local directory.")
    if private and info.st_mode & 0o077:
        raise RuntimeError("Directory must be private to the owner.")

def private_bytes(path: Path) -> bytes:
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, "rb") as file:
        s = os.fstat(file.fileno())
        if not stat.S_ISREG(s.st_mode) or s.st_uid != os.getuid() or s.st_nlink != 1 or s.st_mode & 0o077:
            raise RuntimeError("Unverified private file.")
        return file.read()

def atomic(path: Path, data: bytes, mode: int) -> None:
    if path.is_symlink():
        raise RuntimeError("Refusing symlink destination.")
    fd, tmp = tempfile.mkstemp(prefix=".ports-migrate-", dir=path.parent)
    try:
        os.fchmod(fd, mode)
        with os.fdopen(fd, "wb") as file:
            file.write(data)
            file.flush()
            os.fsync(file.fileno())
        os.replace(tmp, path)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)

def command(*args: str, timeout: int = 12) -> subprocess.CompletedProcess:
    return subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                          timeout=timeout, check=False, env={
                              "HOME": str(Path.home()),
                              "PATH": f"{Path.home()}/.local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin",
                              "LANG": "en_US.UTF-8",
                          })

def health() -> bool:
    req = urllib.request.Request("http://127.0.0.1:8787/mcp", data=b"{}", method="POST",
                                 headers={"Content-Type": "application/json"})
    try:
        urllib.request.urlopen(req, timeout=2).close()
        return False
    except urllib.error.HTTPError as ex:
        return ex.code == 401 and ex.headers.get("WWW-Authenticate", "").startswith('Bearer realm="gemini-mac-mcp"')
    except (OSError, urllib.error.URLError):
        return False

def wait_health() -> bool:
    for _ in range(20):
        if health():
            return True
        time.sleep(0.75)
    return False

def update_env(raw: bytes, state: Path) -> bytes:
    # Change only the two public filesystem path fields; preserve all other bytes.
    mapping = {
        b"OAUTH_STATE_PATH": state / "oauth_state.json",
        b"AUDIT_LOG_PATH": state / "audit.jsonl",
    }
    lines = raw.splitlines(keepends=True)
    counts = {k: 0 for k in mapping}
    out = []
    for line in lines:
        key = line.partition(b"=")[0]
        if key in mapping:
            counts[key] += 1
            ending = b"\r\n" if line.endswith(b"\r\n") else b"\n"
            out.append(key + b"=" + json.dumps(str(mapping[key])).encode() + ending)
        else:
            out.append(line)
    if any(n != 1 for n in counts.values()):
        raise RuntimeError("Expected exactly one state and audit path setting.")
    return b"".join(out)

def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--apply", action="store_true", help="Actually move the known owner service after preflight.")
    args = parser.parse_args()
    home = Path.home().resolve()
    base = home / "Library/Application Support/PortsKiller"
    dest = base / "gemini-mac-mcp"
    state = base / "MacMCPState"
    legacy_state = home / ".gemini-remote"
    plist = home / "Library/LaunchAgents" / (LABEL + ".plist")
    bundle = Path(__file__).resolve().parents[1] / "Resources/GeminiBridge"
    domain = "gui/" + str(os.getuid())
    target = domain + "/" + LABEL
    safe_dir(base, private=False)
    original_plist = private_bytes(plist)
    job = plistlib.loads(original_plist)
    origin = Path(job.get("WorkingDirectory", ""))
    if origin == dest and state.is_dir() and not legacy_state.exists():
        print("Already migrated.")
        return
    if origin.name != "gemini-mac-mcp" or home not in origin.parents or origin == dest:
        raise RuntimeError("Existing service is not the expected bridge.")
    safe_dir(origin)
    safe_dir(legacy_state)
    if dest.exists() or dest.is_symlink() or state.exists() or state.is_symlink():
        raise RuntimeError("Destination conflict; no move performed.")
    if origin.stat().st_dev != base.stat().st_dev or legacy_state.stat().st_dev != base.stat().st_dev:
        raise RuntimeError("Migration requires one volume; no credential copies.")
    if job.get("Label") != LABEL or job.get("ProgramArguments") != [
        str(origin / ".venv/bin/python"), str(origin / "server.py")
    ]:
        raise RuntimeError("LaunchAgent identity does not match.")
    old_env = private_bytes(origin / ".env")
    updated_env = update_env(old_env, state)
    # Compare only in process; never print hashes or credential bytes.
    old_oauth = hashlib.sha256(private_bytes(legacy_state / "oauth_state.json")).digest()
    current = command("/bin/launchctl", "list", LABEL)
    pid_match = re.search(rb'"PID"\s*=\s*(\d+);', current.stdout)
    if current.returncode != 0 or not pid_match or not health():
        raise RuntimeError("Existing bridge health cannot be verified before move.")
    old_pid = pid_match.group(1).decode()
    if command("/usr/bin/pgrep", "-P", old_pid).returncode == 0:
        raise RuntimeError("Bridge has active subprocesses; retry after completion.")
    updates = {}
    previous = {}
    for name in MANIFEST:
        src = bundle / name
        if not src.is_file() or src.is_symlink():
            raise RuntimeError("Reviewed source manifest not complete.")
        updates[name] = (src.read_bytes(), stat.S_IMODE(src.stat().st_mode))
        path = origin / name
        if path.exists():
            if not path.is_file() or path.is_symlink():
                raise RuntimeError("Unexpected source entry.")
            previous[name] = (path.read_bytes(), stat.S_IMODE(path.stat().st_mode))
    if not args.apply:
        print("Preflight passed: owner service, private state, same volume, no active child, curated manifest.")
        return

    stopped = moved_origin = moved_state = False
    try:
        if command("/bin/launchctl", "bootout", target).returncode:
            raise RuntimeError("Could not stop the old service.")
        stopped = True
        old_oauth = hashlib.sha256(private_bytes(legacy_state / "oauth_state.json")).digest()
        os.chmod(base, 0o700)
        os.rename(origin, dest)
        moved_origin = True
        os.rename(legacy_state, state)
        moved_state = True
        if hashlib.sha256(private_bytes(state / "oauth_state.json")).digest() != old_oauth:
            raise RuntimeError("OAuth state changed during move.")
        atomic(dest / ".env", updated_env, 0o600)
        for name, (data, mode) in updates.items():
            atomic(dest / name, data, mode)
        # Relocated venv's python symlink is still the interpreter; module
        # invocations do not rely on absolute shebangs in generated bin scripts.
        check = command(str(dest / ".venv/bin/python"), "-c",
                        "import sys, pathlib, mcp, playwright; assert pathlib.Path(sys.prefix).parent == pathlib.Path(sys.argv[1])",
                        str(dest))
        if check.returncode:
            raise RuntimeError("Relocated Python venv cannot be used.")
        install = command("/bin/bash", str(dest / "install-launchagent.sh"), timeout=30)
        if install.returncode or not wait_health():
            raise RuntimeError("New managed bridge failed its local authorization check.")
        print("Migration complete: private state moved, OAuth bytes verified before launch, MCP responds 401.")
    except Exception:
        # No on-disk copies of tokens. Restore the original directories and exact
        # source/config from memory if the new service cannot become healthy.
        command("/bin/launchctl", "bootout", target)
        if moved_origin:
            for name in MANIFEST:
                path = dest / name
                if name in previous:
                    atomic(path, *previous[name])
                elif path.is_file() and not path.is_symlink():
                    path.unlink()
            atomic(dest / ".env", old_env, 0o600)
        if moved_state:
            os.rename(state, legacy_state)
        if moved_origin:
            os.rename(dest, origin)
        if stopped:
            atomic(plist, original_plist, 0o600)
            command("/bin/launchctl", "bootstrap", domain, str(plist))
            command("/bin/launchctl", "kickstart", target)
        print("Migration failed; original location restored. Health:", "OK" if wait_health() else "not verified")
        raise SystemExit(1)

if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, subprocess.TimeoutExpired):
        # No exceptions with local paths, subprocess output or credentials.
        print("Migration preflight failed; no credentials printed. Check service and destination.")
        raise SystemExit(1)
