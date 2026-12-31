#!/usr/bin/env python3
"""Apply reviewed bundled bridge source to the already installed private runtime.

Owner-requested local update only. Preserve .env, venv and OAuth state; no secret
copies, no persistent backups, no newer worker or foreign process killed.
"""
from __future__ import annotations
import argparse
import hashlib
import importlib.util
import json
import os
import plistlib
import stat
import subprocess
import time
from pathlib import Path

# Reuse the migration module's source allowlist, no-follow and health helpers.
spec = importlib.util.spec_from_file_location("bridge_migration", Path(__file__).with_name("migrate-mcp-storage.py"))
migration = importlib.util.module_from_spec(spec)
spec.loader.exec_module(migration)

def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--apply", action="store_true")
    args = parser.parse_args()
    base = Path.home().resolve() / "Library/Application Support/PortsKiller"
    live = base / "gemini-mac-mcp"
    state = base / "MacMCPState"
    source = Path(__file__).resolve().parents[1] / "Resources/GeminiBridge"
    plist = Path.home().resolve() / "Library/LaunchAgents" / (migration.LABEL + ".plist")
    target = f"gui/{os.getuid()}/{migration.LABEL}"
    domain = f"gui/{os.getuid()}"
    expected_worker = "/Applications/PortsKiller.app/Contents/MacOS/PortsKiller"
    for folder in (base, live, state):
        migration.safe_dir(folder)
    job = plistlib.loads(migration.private_bytes(plist))
    if job.get("Label") != migration.LABEL or job.get("ProgramArguments") != [expected_worker, "--run-mcp-worker"]:
        raise RuntimeError("Unexpected LaunchAgent.")
    if migration.command("/usr/bin/codesign", "--verify", "--deep", "--strict", "/Applications/PortsKiller.app").returncode:
        raise RuntimeError("Installed worker is not verifiable.")
    loaded = migration.command("/bin/launchctl", "list", migration.LABEL)
    import re
    match = re.search(rb'"PID"\s*=\s*(\d+);', loaded.stdout)
    if loaded.returncode or not match or not migration.health():
        raise RuntimeError("Existing worker is not healthy.")
    worker_pid = match.group(1).decode()
    proc = migration.command("/bin/ps", "-p", worker_pid, "-o", "uid=", "-o", "command=")
    if proc.stdout.decode().strip() != f"{os.getuid()} {expected_worker} --run-mcp-worker":
        # ps column spacing can vary
        fields = proc.stdout.decode().strip().split(maxsplit=1)
        if fields != [str(os.getuid()), expected_worker + " --run-mcp-worker"]:
            raise RuntimeError("Unexpected worker process.")
    child = migration.command("/usr/bin/pgrep", "-P", worker_pid)
    if len(child.stdout.split()) != 1:
        raise RuntimeError("Expected one server child.")
    pid = child.stdout.decode().strip()
    actual = migration.command("/bin/ps", "-p", pid, "-o", "uid=", "-o", "command=").stdout.decode().strip().split(maxsplit=1)
    expected_suffix = " " + str(live / "server.py")
    if len(actual) != 2 or actual[0] != str(os.getuid()) or not actual[1].endswith(expected_suffix):
        raise RuntimeError("Unexpected server child.")
    executable = actual[1][:-len(expected_suffix)]
    interpreter = (live / ".venv/bin/python").resolve()
    # Framework Python resolves the command's executable to Python.app on macOS.
    framework_interpreter = (interpreter.parent.parent / "Resources/Python.app/Contents/MacOS/Python").resolve()
    if Path(executable).resolve() not in {interpreter, framework_interpreter}:
        raise RuntimeError("Unexpected server interpreter.")
    listening = migration.command("/usr/sbin/lsof", "-nP", "-a", "-p", pid, "-iTCP:8787", "-sTCP:LISTEN", "-Fn")
    if listening.returncode or b"n127.0.0.1:8787" not in listening.stdout.splitlines():
        raise RuntimeError("Expected verified loopback listener.")
    if migration.command("/usr/bin/pgrep", "-P", pid).returncode == 0:
        raise RuntimeError("Server has active subprocesses.")
    activity = json.loads(migration.private_bytes(state / "bridge_activity.json"))
    if activity.get("active"):
        raise RuntimeError("Server has active calls.")
    updates = {}
    previous = {}
    for name in migration.MANIFEST:
        src = source / name
        if not src.is_file() or src.is_symlink():
            raise RuntimeError("Source manifest incomplete.")
        dest = live / name
        if dest.is_symlink() or (dest.exists() and not dest.is_file()):
            raise RuntimeError("Unexpected installed source entry.")
        incoming = src.read_bytes()
        if dest.is_file() and dest.read_bytes() == incoming:
            continue
        updates[name] = (incoming, stat.S_IMODE(src.stat().st_mode))
        if dest.is_file():
            previous[name] = (dest.read_bytes(), stat.S_IMODE(dest.stat().st_mode))
    if not updates:
        print("Runtime sources already current.")
        return
    # Tests are deliberately against the reviewed candidate, never live state.
    for filename in ("test_server.py", "test_bridge_activity.py", "test_own_board.py", "test_own_client_policy.py", "test_policy_integration.py", "test_own_project_registry.py"):
        result = migration.command(str(live / ".venv/bin/python"), str(source / filename), timeout=180)
        if result.returncode:
            raise RuntimeError("Candidate self-tests failed.")
    if not args.apply:
        print(f"Preflight passed: {len(updates)} changed reviewed files; tests pass; idle worker.")
        return
    # Check idle again after tests, immediately before stopping it.
    if json.loads(migration.private_bytes(state / "bridge_activity.json")).get("active") or migration.command("/usr/bin/pgrep", "-P", pid).returncode == 0:
        raise RuntimeError("Worker became busy; update deferred.")
    if migration.command("/bin/launchctl", "bootout", target).returncode:
        raise RuntimeError("Could not suspend verified worker.")
    phase = "wait for previous server exit"
    try:
        for _ in range(50):
            if migration.command("/bin/kill", "-0", pid).returncode != 0:
                break
            time.sleep(.1)
        else:
            raise RuntimeError("Worker child did not stop.")
        phase = "read OAuth integrity"
        oauth_hash = hashlib.sha256(migration.private_bytes(state / "oauth_state.json")).digest()
        phase = "install reviewed source"
        for name, (data, mode) in updates.items():
            migration.atomic(live / name, data, mode)
        phase = "verify OAuth unchanged"
        if hashlib.sha256(migration.private_bytes(state / "oauth_state.json")).digest() != oauth_hash:
            raise RuntimeError("OAuth changed while stopped.")
        phase = "restart managed worker"
        if migration.command("/bin/launchctl", "bootstrap", domain, str(plist)).returncode or not migration.wait_health():
            raise RuntimeError("Updated worker failed local health.")
        print(f"Updated {len(updates)} reviewed runtime sources, OAuth state preserved, local MCP 401 verified.")
    except Exception:
        migration.command("/bin/launchctl", "bootout", target)
        for name in updates:
            if name in previous:
                migration.atomic(live / name, *previous[name])
            elif (live / name).is_file() and not (live / name).is_symlink():
                (live / name).unlink()
        migration.command("/bin/launchctl", "bootstrap", domain, str(plist))
        print("Update failed at", phase + "; restored source in memory; local health:", "OK" if migration.wait_health() else "not verified")
        raise SystemExit(1)

if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, subprocess.TimeoutExpired, ValueError):
        print("Runtime update preflight or verification failed; no secret data printed.")
        raise SystemExit(1)
