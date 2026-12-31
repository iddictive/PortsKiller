"""Canonical owner-only state paths for the PortsKiller-distributed Mac MCP bridge."""
from __future__ import annotations

import os
import stat
from pathlib import Path

APP_SUPPORT = Path.home() / "Library" / "Application Support" / "PortsKiller"
INSTALL_DIR = APP_SUPPORT / "gemini-mac-mcp"
STATE_DIR = APP_SUPPORT / "MacMCPState"
LEGACY_STATE_DIR = Path.home() / ".gemini-remote"


def state_dir() -> Path:
    # The only supported override is the canonical app-owned path. In particular,
    # a local environment cannot relocate tokens into a remotely accessible root.
    override = os.getenv("GEMINI_STATE_DIR", "").strip()
    if override and Path(override).expanduser() != STATE_DIR:
        raise ValueError("GEMINI_STATE_DIR must be the PortsKiller MacMCPState directory.")
    return STATE_DIR


def ensure_state_dir() -> Path:
    path = state_dir()
    if APP_SUPPORT.is_symlink() or path.is_symlink():
        raise ValueError("PortsKiller state directory may not be symlinked.")
    if not APP_SUPPORT.exists():
        APP_SUPPORT.mkdir(mode=0o700, parents=True)
    path.mkdir(mode=0o700, exist_ok=True)
    fd = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        st = os.fstat(fd)
        if st.st_uid != os.getuid() or not stat.S_ISDIR(st.st_mode):
            raise ValueError("PortsKiller state directory is not owner-controlled.")
        os.fchmod(fd, 0o700)
    finally:
        os.close(fd)
    return path


def state_file(env_key: str, basename: str) -> Path:
    expected = state_dir() / basename
    value = os.getenv(env_key, "").strip()
    if value and Path(value).expanduser() != expected:
        raise ValueError(f"{env_key} must point to the canonical PortsKiller state file.")
    return expected
