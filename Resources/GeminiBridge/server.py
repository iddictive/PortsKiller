#!/usr/bin/env python3
"""Secure local-only MCP remote-control server for macOS (Streamable HTTP on /mcp)
with built-in OAuth 2.1 (PKCE + DCR), Antigravity CLI (agy) wrappers, and isolated browser support.
"""

from __future__ import annotations

import asyncio
import base64
import io
import json
import logging
import os
import platform
import re
import shutil
import shlex
import secrets
from contextlib import contextmanager
from contextvars import ContextVar
import stat
import fnmatch
import difflib
import hashlib
import threading
from urllib.parse import urlsplit
import signal
import subprocess
import sys
import tempfile
import time
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Literal

from dotenv import load_dotenv
from mcp.server.fastmcp import FastMCP, Context
from mcp.server.transport_security import TransportSecuritySettings
from starlette.datastructures import Headers
from starlette.requests import Request
from starlette.responses import JSONResponse
from starlette.types import ASGIApp, Receive, Scope, Send

from own_checkout_evidence import LocalCheckoutVerifier
from oauth_proxy import OAUTH_PATHS, OAuth21Store, handle_oauth_request, _is_valid_redirect_uri
from bridge_paths import INSTALL_DIR, STATE_DIR, LEGACY_STATE_DIR, state_dir, ensure_state_dir, state_file
from bridge_activity import BridgeActivity, authenticated_identity, eligible_oauth_clients, client_alias
from own_board import OWNBoard, OWNHostIdentity, BoardPrincipal, BoardError
from own_client_policy import OWNClientPolicy, ClientPrincipal, PolicyError, ALIAS as OAUTH_ALIAS

try:
    import psutil  # type: ignore
except ImportError:
    psutil = None

try:
    from PIL import Image  # type: ignore
except ImportError:
    Image = None

PROJECT_DIR = Path(__file__).resolve().parent

# Fixed compatibility surface: the one preexisting, locally approved alias may
# retain only these pre-policy tools. Future/native GUI tools are never implied.
LEGACY_COMPAT_TOOLS = frozenset({
    "agy_run","agy_resume","agy_usage","agy_conversations","run_isolated_browser",
    "run_command","batch_commands","edit_file","search_files","move_to_trash",
    "read_file","write_file","list_dir","system_status",
})
SCOPED_FILE_TOOLS = frozenset({"read_file","write_file","edit_file","search_files","list_dir","move_to_trash"})
BOARD_ACCESS_TOOLS = frozenset({"board_list","board_manage"})
ENFORCED_CLIENT_CAPABILITIES = frozenset({"metadata","file_read","file_write","trash"})
# Set at the real authenticated FastMCP dispatch, reset after each call.
# File operations never use a host-root fallback if request context is missing.
_REQUEST_FILE_ROOTS: ContextVar[tuple[Path,...] | None] = ContextVar("own_request_file_roots",default=None)
_REQUEST_LIMITED_METADATA: ContextVar[bool] = ContextVar("own_request_limited_metadata",default=True)


def _file_request_roots() -> list[Path]:
    roots = _REQUEST_FILE_ROOTS.get()
    if not roots:
        raise PermissionError("No authorized file roots for this request.")
    return list(roots)


def _host_client_caps(config: dict[str,Any]) -> set[str]:
    configured=_validated_capabilities(config.get("capabilities"))
    result={key for key in ("file_read","file_write") if configured[key]}
    if configured["trash"] and configured["file_write"]:
        result.add("trash")
    if configured["commands"]:
        result.add("metadata")
    return result


def _legacy_alias(config: dict[str,Any]) -> str | None:
    # Explicit owner-local migration only. No fallback to the first approved
    # client or a client-name match, and no implicit new client grant.
    value=config.get("own_legacy_client_alias")
    if value in (None,""):
        return None
    if not isinstance(value,str) or not OAUTH_ALIAS.fullmatch(value):
        raise ValueError("OWN_LEGACY_CLIENT_ALIAS must be one exact approved client alias.")
    return value


WEAK_TOKEN_VALUES = {
    "changeme",
    "change-me",
    "replace_me",
    "your_token_here",
    "your-token-here",
    "secret",
    "password",
    "token",
    "admin",
    "test",
    "123456",
}

SECRET_KEY_RE = re.compile(
    r"(token|secret|password|passwd|api[_-]?key|authorization|bearer|credential)",
    re.IGNORECASE,
)
BEARER_VALUE_RE = re.compile(r"(Bearer\s+)[A-Za-z0-9._\-+/=]+", re.IGNORECASE)
CONVERSATION_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{2,127}$")
ALLOWED_AGY_MODES = {"accept-edits", "plan"}


def _env_int(name: str, default: int, minimum: int = 1, maximum: int = 10_000_000) -> int:
    raw = os.getenv(name, "").strip()
    if not raw:
        return default
    try:
        val = int(raw)
    except ValueError:
        return default
    return max(minimum, min(maximum, val))


def _env_bool(name: str, default: bool = False) -> bool:
    raw = os.getenv(name, "").strip().lower()
    if not raw:
        return default
    return raw in {"1", "true", "yes", "on"}


def validate_auth_token(token: str | None) -> str:
    """Fail closed if MCP_AUTH_TOKEN is missing, short, placeholder, or low entropy."""
    if not token:
        raise ValueError("MCP_AUTH_TOKEN is missing. Run ./setup.sh or set it in .env.")
    cleaned = token.strip()
    if len(cleaned) < 32:
        raise ValueError(
            f"MCP_AUTH_TOKEN is too short ({len(cleaned)} chars; minimum is 32)."
        )
    if cleaned.lower() in WEAK_TOKEN_VALUES:
        raise ValueError("MCP_AUTH_TOKEN uses a disallowed placeholder value.")
    if len(set(cleaned)) < 8:
        raise ValueError("MCP_AUTH_TOKEN has insufficient character diversity.")
    return cleaned


RUNTIME_SETTINGS = STATE_DIR / "runtime_settings.json"
COMMAND_PROFILES = {"restricted", "workspace", "turbo"}
CAPABILITY_KEYS = {"file_read", "file_write", "trash", "commands", "browser"}
LIMIT_RANGES = {"max_command_timeout": (1,600), "max_output_bytes": (1024,1_000_000),
                "max_file_read_bytes": (1024,10_000_000)}


def _validated_capabilities(value):
    if value is None:
        return {key: True for key in CAPABILITY_KEYS}
    if not isinstance(value, dict) or set(value) != CAPABILITY_KEYS or any(type(v) is not bool for v in value.values()):
        raise ValueError("Capabilities must contain exact boolean file_read,file_write,trash,commands,browser keys.")
    return value.copy()

PRIVATE_NAMES = {".git", ".env", ".ssh", ".gemini-remote", ".antigravity", ".gemini",
                 ".npmrc", ".netrc", ".aws", ".gnupg", ".config", ".local", ".venv",
                 ".git-credentials", "credentials", "secrets", "tokens", "node_modules", "macmcpstate"}
BRIDGE_READABLE = {"README.md", "requirements.txt", "server.py", "browser_helper.py",
                   "oauth_proxy.py", "test_server.py", "setup.sh", "start.sh", "scoped_edit_helper.py", "bridge_paths.py", "bridge_activity.py", "install-launchagent.sh"}
MUTATION_LOCK = threading.RLock()


def _read_runtime_settings() -> dict[str, Any]:
    if not RUNTIME_SETTINGS.exists() and not RUNTIME_SETTINGS.is_symlink():
        return {}
    fd = os.open(RUNTIME_SETTINGS, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, "rb") as f:
        st = os.fstat(f.fileno())
        if (not stat.S_ISREG(st.st_mode) or st.st_uid != os.getuid() or st.st_nlink != 1
                or stat.S_IMODE(st.st_mode) != 0o600):
            raise ValueError("Unsafe runtime_settings.json; requires owner, regular file, mode 600.")
        raw = f.read(16385)
    if len(raw) > 16384:
        raise ValueError("Runtime settings exceed size budget.")
    try:
        obj = json.loads(raw)
    except (ValueError, UnicodeError) as exc:
        raise ValueError("Invalid runtime_settings.json.") from exc
    required = {"allowed_roots", "command_profile", "agy_enabled"}
    optional = {"oauth_redirect_uris","allow_native_loopback_callbacks","allow_device_authorization","capabilities",*LIMIT_RANGES.keys()}
    if not isinstance(obj, dict) or not required <= set(obj) or set(obj) - required - optional:
        raise ValueError("Invalid runtime settings keys.")
    if "capabilities" in obj:
        if obj["capabilities"] is None:
            raise ValueError("Capabilities cannot be null.")
        _validated_capabilities(obj["capabilities"])
    for limit,(low,high) in LIMIT_RANGES.items():
        if limit in obj and (type(obj[limit]) is not int or not low <= obj[limit] <= high):
            raise ValueError(f"Invalid {limit}.")
    for key in ("allow_native_loopback_callbacks","allow_device_authorization"):
        if key in obj and type(obj[key]) is not bool:
            raise ValueError(f"{key} must be boolean.")
    if "oauth_redirect_uris" in obj:
        redirects = obj["oauth_redirect_uris"]
        if not isinstance(redirects, list) or len(redirects) > 32 or any(not _is_valid_redirect_uri(uri) or "?" in uri for uri in redirects):
            raise ValueError("Runtime OAuth callbacks must be exact valid HTTPS or loopback HTTP URLs.")
    if not isinstance(obj["allowed_roots"], list) or not obj["allowed_roots"] or len(obj["allowed_roots"]) > 32:
        raise ValueError("Runtime allowed_roots must be a nonempty list of paths.")
    if any(not isinstance(v, str) or not Path(v).is_absolute() for v in obj["allowed_roots"]):
        raise ValueError("Runtime allowed_roots must contain absolute paths.")
    if obj["command_profile"] not in COMMAND_PROFILES or type(obj["agy_enabled"]) is not bool:
        raise ValueError("Invalid command_profile or agy_enabled.")
    return obj


def _within_casefold(path: Path, parent: Path) -> bool:
    parts = tuple(p.casefold() for p in path.parts)
    base = tuple(p.casefold() for p in parent.parts)
    return parts[:len(base)] == base


def _is_private_name(name: str) -> bool:
    n = name.casefold()
    return (n in PRIVATE_NAMES or n.startswith((".env.", ".env-", "credentials.", "credentials-",
            "secrets.", "secrets-", "token.", "tokens.", "oauth_state", "id_rsa", "id_ed25519",
            "service-account", "service_account", "private_key", "private-key"))
            or n.endswith((".pem", ".key", ".p12", ".pfx", ".kdbx", ".keystore", ".mobileprovision")))


def _parse_allowed_roots(settings: dict[str, Any] | None = None) -> list[Path]:
    values = (settings or {}).get("allowed_roots")
    if values is None:
        values = [v.strip() for v in os.getenv("ALLOWED_ROOTS", "").split(",") if v.strip()]
    if not values:
        raise ValueError("ALLOWED_ROOTS must name existing directories.")
    roots = []
    sensitive = [Path.home() / name for name in (".gemini-remote", ".ssh", ".config", "Library",
                 ".gemini", ".antigravity", ".local", ".aws", ".gnupg", ".Trash")]
    for item in values:
        raw = Path(item).expanduser()
        root = raw.resolve()
        if raw.is_symlink() or not root.is_dir() or root == Path.home().resolve() or root == Path("/"):
            raise ValueError("ALLOWED_ROOTS must be existing dedicated directories.")
        if not _within_casefold(root, Path.home().resolve()) or root == Path.home().resolve():
            raise ValueError("ALLOWED_ROOTS must be strictly inside the user's home.")
        for forbidden in sensitive:
            forbidden = forbidden.resolve()
            if _within_casefold(root, forbidden) or _within_casefold(forbidden, root):
                raise ValueError("ALLOWED_ROOTS overlaps private state.")
        if _within_casefold(root, PROJECT_DIR) and tuple(p.casefold() for p in root.parts) != tuple(p.casefold() for p in PROJECT_DIR.parts):
            raise ValueError("Only the bridge directory itself may be allowed, read-only.")
        if root not in roots:
            roots.append(root)
    return roots


def _parse_allowed_hosts() -> list[str]:
    raw = os.getenv("MCP_ALLOWED_HOSTS", "").strip()
    if not raw:
        return ["127.0.0.1:*", "localhost:*"]
    hosts = [h.strip().lower() for h in raw.split(",") if h.strip()]
    if any("*" in h and h not in {"127.0.0.1:*", "localhost:*"} for h in hosts):
        raise ValueError("Wildcard public hosts forbidden.")
    return hosts


def _build_config() -> dict[str, Any]:
    env_path = PROJECT_DIR / ".env"
    if env_path.exists() or env_path.is_symlink():
        st = env_path.lstat()
        if not stat.S_ISREG(st.st_mode) or st.st_uid != os.getuid() or st.st_nlink != 1 or stat.S_IMODE(st.st_mode) != 0o600:
            raise ValueError("Bridge .env must be an owner-only regular file (0600).")
        load_dotenv(env_path)
    ensure_state_dir()
    token = validate_auth_token(os.getenv("MCP_AUTH_TOKEN"))
    audit_path = state_file("AUDIT_LOG_PATH", "audit.jsonl")
    oauth_state_path = state_file("OAUTH_STATE_PATH", "oauth_state.json")
    owner_password = validate_auth_token(os.getenv("OAUTH_OWNER_PASSWORD"))
    if owner_password == token:
        raise ValueError("OAuth owner secret must differ from MCP token.")
    host = os.getenv("MCP_HOST", "127.0.0.1").strip()
    if host != "127.0.0.1":
        raise ValueError("MCP_HOST must be 127.0.0.1.")
    port = _env_int("MCP_PORT", 8787, minimum=1, maximum=65535)
    public_url = os.getenv("PUBLIC_BASE_URL", "").strip() or f"http://127.0.0.1:{port}"
    pu = urlsplit(public_url)
    if not pu.hostname or pu.username or pu.password or pu.query or pu.fragment or pu.path not in {"", "/"}:
        raise ValueError("PUBLIC_BASE_URL must be an origin.")
    if pu.scheme != "https" and public_url != f"http://127.0.0.1:{port}":
        raise ValueError("PUBLIC_BASE_URL must be HTTPS for remote use.")
    if pu.scheme == "https" and _env_bool("ENABLE_GUI", False):
        raise ValueError("Desktop GUI tools are local-only; leave ENABLE_GUI=0 for Funnel.")
    hosts = _parse_allowed_hosts()
    if not any(fnmatch.fnmatchcase(pu.netloc.lower(), h) for h in hosts):
        raise ValueError("PUBLIC_BASE_URL host must appear in MCP_ALLOWED_HOSTS.")
    runtime = _read_runtime_settings()
    roots = _parse_allowed_roots(runtime)
    command_profile = runtime.get("command_profile", os.getenv("COMMAND_PROFILE", "restricted"))
    if command_profile not in COMMAND_PROFILES:
        raise ValueError("Invalid COMMAND_PROFILE.")
    for private in (audit_path, oauth_state_path):
        private = private.resolve()
        if any(private == root or root in private.parents for root in roots):
            raise ValueError("Bridge log/state must be outside ALLOWED_ROOTS.")
    return {
        "auth_token": token,
        "oauth_enabled": _env_bool("ENABLE_OAUTH", True),
        "oauth_owner_password": owner_password,
        "oauth_state_path": oauth_state_path,
        "public_base_url": public_url.rstrip("/"),
        "own_legacy_client_alias": _legacy_alias({"own_legacy_client_alias":os.getenv("OWN_LEGACY_CLIENT_ALIAS","").strip()}),
        "allow_native_loopback_callbacks": runtime.get("allow_native_loopback_callbacks", _env_bool("OAUTH_ALLOW_NATIVE_LOOPBACK_CALLBACKS", False)),
        "allow_device_authorization": runtime.get("allow_device_authorization",False),
        "oauth_allowed_redirect_uris": list(dict.fromkeys(
            [v.strip() for v in os.getenv("OAUTH_ALLOWED_REDIRECT_URIS", "").split(",") if v.strip()]
            + runtime.get("oauth_redirect_uris", [])
        )),
        "host": host,
        "port": port,
        "allowed_roots": roots,
        "allowed_hosts": hosts,
        "max_output_bytes": runtime.get("max_output_bytes", _env_int("MAX_OUTPUT_BYTES", 65536, minimum=1024, maximum=1_000_000)),
        "max_file_read_bytes": runtime.get("max_file_read_bytes", _env_int(
            "MAX_FILE_READ_BYTES", 262144, minimum=1024, maximum=10_000_000
        )),
        "max_command_timeout": runtime.get("max_command_timeout", _env_int("MAX_COMMAND_TIMEOUT", 120, minimum=1, maximum=600)),
        "enable_gui": _env_bool("ENABLE_GUI", False),
        "stateless_http": _env_bool("MCP_STATELESS", True),
        "healthz_public": _env_bool("HEALTHZ_PUBLIC", False),
        "audit_log_path": audit_path,
        "git_status_cwd": os.getenv("GIT_STATUS_CWD", "").strip(),
        "agy_bin": os.getenv("AGY_BIN", "agy").strip() or "agy",
        "browser_allowed_hosts": [v.strip() for v in os.getenv("BROWSER_ALLOWED_HOSTS", "example.com").split(",") if v.strip()],
        "browser_allow_click": _env_bool("BROWSER_ALLOW_CLICK", False),
        "agy_enable_remote": runtime.get("agy_enabled", _env_bool("AGY_ENABLE_REMOTE", False)),
        "agy_enabled": runtime.get("agy_enabled", True),
        "command_profile": command_profile,
        "capabilities": _validated_capabilities(runtime.get("capabilities")),
        "require_explicit_agy_cwd": True,
    }


def _redact_string(value: str, active_token: str) -> str:
    result = value
    if active_token:
        result = result.replace(active_token, "[REDACTED]")
    result = BEARER_VALUE_RE.sub(r"\1[REDACTED]", result)
    if len(result) > 240:
        return result[:240] + "...<truncated>"
    return result


def _summarize_args(args: dict[str, Any], active_token: str) -> dict[str, Any]:
    summary: dict[str, Any] = {}
    for k, v in args.items():
        if SECRET_KEY_RE.search(k):
            summary[k] = "[REDACTED]"
        elif isinstance(v, str):
            summary[k] = _redact_string(v, active_token)
        elif isinstance(v, (int, float, bool)) or v is None:
            summary[k] = v
        else:
            summary[k] = _redact_string(str(v), active_token)
    return summary


def _append_audit_log(
    audit_path: Path,
    active_token: str,
    tool: str,
    args: dict[str, Any],
    exit_code: int,
    duration_ms: float,
    ok: bool,
    error: str | None = None,
) -> None:
    try:
        audit_path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        entry: dict[str, Any] = {
            "ts": datetime.now(timezone.utc).isoformat(),
            "tool": tool,
            "args": {key: (len(value) if isinstance(value, str) else None) for key, value in args.items()},
            "exit_code": exit_code,
            "duration_ms": round(duration_ms, 2),
            "ok": ok,
        }
        if error:
            entry["error"] = "tool failed"
        line = json.dumps(entry, ensure_ascii=False) + "\n"
        fd = os.open(
            str(audit_path),
            os.O_WRONLY | os.O_CREAT | os.O_APPEND | os.O_NOFOLLOW,
            0o600,
        )
        try:
            os.fchmod(fd, 0o600)
            os.write(fd, line.encode("utf-8"))
        finally:
            os.close(fd)
    except OSError:
        pass


def _resolve_allowed_path(raw_path: str, allowed_roots: list[Path], *, write: bool = False) -> Path:
    if not raw_path or "\x00" in raw_path:
        raise ValueError("Invalid path.")
    candidate = Path(raw_path).expanduser()
    if not candidate.is_absolute():
        candidate = allowed_roots[0] / candidate
    if ".." in candidate.parts:
        raise PermissionError("Parent traversal is not allowed.")
    # No resolve() that follows a link. All consumers subsequently walk via held dirfds.
    candidate = Path(os.path.abspath(candidate))
    root = next((root for root in allowed_roots if candidate == root or root in candidate.parents), None)
    if root is None:
        raise PermissionError("Path outside ALLOWED_ROOTS.")
    if any(_is_private_name(part) for part in candidate.relative_to(root).parts):
        raise PermissionError("Private or credential path is not accessible.")
    if any(_is_private_name(part) for part in root.parts):
        raise PermissionError("Private root is not accessible.")
    if _within_casefold(candidate, PROJECT_DIR):
        if write:
            raise PermissionError("Bridge installation is read-only.")
        if len(candidate.parts) != len(PROJECT_DIR.parts) and (len(candidate.parts) != len(PROJECT_DIR.parts)+1 or candidate.name.casefold() not in {v.casefold() for v in BRIDGE_READABLE}):
            raise PermissionError("Only named bridge documentation and source files are readable.")
    if write and _within_casefold(PROJECT_DIR, candidate):
        raise PermissionError("Cannot modify an ancestor of the bridge.")
    # Reject existing symlink components even for AGY cwd or stat callers.
    current = root
    for part in candidate.relative_to(root).parts:
        current = current / part
        if current.is_symlink():
            raise PermissionError("Symlinks are not accessible.")
    return candidate


def _writable_target(raw_path: str, roots: list[Path]) -> Path:
    target = _resolve_allowed_path(raw_path, roots, write=True)
    if target in roots:
        raise PermissionError("An allowed root itself is not writable or movable.")
    return target


def _has_unquoted_shell_syntax(command: str) -> bool:
    quote = None
    escaped = False
    for ch in command:
        if escaped:
            escaped = False
            continue
        if ch == "\\" and quote != "'":
            escaped = True
            continue
        if quote:
            if ch == quote:
                quote = None
            continue
        if ch in {"'", '"'}:
            quote = ch
        elif ch in ";|&<>$`(){}\n\r":
            return True
    return False


def _checked_existing(parent: int, name: str, *, allow_missing: bool = False):
    try:
        st = os.stat(name, dir_fd=parent, follow_symlinks=False)
    except FileNotFoundError:
        if allow_missing:
            return None
        raise
    if not stat.S_ISREG(st.st_mode) or st.st_nlink != 1:
        raise PermissionError("Only regular non-hardlinked files may be modified.")
    return st


def _atomic_write(target: Path, roots: list[Path], data: bytes, *, expected=None, create_only=False):
    with _open_directory(target.parent, roots, create=True) as parent:
        old = _checked_existing(parent, target.name, allow_missing=True)
        if create_only and old:
            raise FileExistsError("Destination already exists.")
        if expected is not None and (old is None or (old.st_dev, old.st_ino, old.st_mtime_ns, old.st_size) != expected):
            raise PermissionError("Source changed since preparation.")
        temp = ".gemini_mcp_" + secrets.token_hex(12)
        fd = os.open(temp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=parent)
        try:
            with os.fdopen(fd, "wb") as f:
                f.write(data)
                if old is not None:
                    os.fchmod(f.fileno(), stat.S_IMODE(old.st_mode) & 0o777)
            if create_only:
                # Atomic no-overwrite; source temp unlink returns resulting inode to one link.
                os.link(temp, target.name, src_dir_fd=parent, dst_dir_fd=parent, follow_symlinks=False)
            else:
                latest = _checked_existing(parent, target.name, allow_missing=True)
                if (old is None) != (latest is None) or (old and latest and (old.st_dev, old.st_ino, old.st_mtime_ns) != (latest.st_dev, latest.st_ino, latest.st_mtime_ns)):
                    raise PermissionError("Destination changed during preparation.")
                os.replace(temp, target.name, src_dir_fd=parent, dst_dir_fd=parent)
        finally:
            try:
                os.unlink(temp, dir_fd=parent)
            except FileNotFoundError:
                pass


def _entry_allowed(parent: Path, name: str, roots: list[Path]) -> bool:
    try:
        _resolve_allowed_path(str(parent / name), roots)
        return True
    except (OSError, ValueError, PermissionError):
        return False


@contextmanager
def _open_directory(target: Path, roots: list[Path], create: bool = False):
    """Traverse within a resolved root using directory descriptors; never follow path races."""
    root = next((r for r in roots if target == r or r in target.parents), None)
    if root is None:
        raise PermissionError("Directory outside allowed roots.")
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    # Open every root ancestor by descriptor too; an intervening symlink
    # change after the policy's canonical-root check cannot redirect authority.
    fd = os.open("/",flags)
    try:
        for component in root.parts[1:]:
            child = os.open(component,flags,dir_fd=fd)
            os.close(fd)
            fd = child
        for part in target.relative_to(root).parts:
            try:
                child = os.open(part, flags, dir_fd=fd)
            except FileNotFoundError:
                if not create:
                    raise
                try:
                    os.mkdir(part, mode=0o700, dir_fd=fd)
                except FileExistsError:
                    pass
                child = os.open(part, flags, dir_fd=fd)
            os.close(fd)
            fd = child
        yield fd
    finally:
        os.close(fd)


@contextmanager
def _open_regular(target: Path, roots: list[Path]):
    with _open_directory(target.parent, roots) as parent:
        fd = os.open(target.name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=parent)
        with os.fdopen(fd, "rb") as f:
            st = os.fstat(f.fileno())
            if not stat.S_ISREG(st.st_mode) or st.st_nlink != 1:
                raise PermissionError("Only regular, non-hardlinked files may be read.")
            yield f, st


def _truncate_bytes(data: bytes, max_bytes: int) -> tuple[str, bool]:
    if len(data) <= max_bytes:
        return data.decode("utf-8", errors="replace"), False
    sliced = data[:max_bytes]
    return sliced.decode("utf-8", errors="replace") + "\n...[truncated]", True


def _child_env() -> dict[str, str]:
    # Keep CLI's standard HOME/PATH for official login only; no bridge/environment credentials.
    keys = ("HOME", "PATH", "USER", "LOGNAME", "LANG", "LC_ALL", "LC_CTYPE", "TMPDIR",
            "TERM", "SHELL", "XDG_CONFIG_HOME", "PLAYWRIGHT_BROWSERS_PATH")
    return {key: os.environ[key] for key in keys if key in os.environ}


async def _run_argv(
    argv: list[str], cwd: Path, timeout_sec: int, max_output_bytes: int
) -> dict[str, Any]:
    proc = await asyncio.create_subprocess_exec(
        *argv, cwd=str(cwd), env=_child_env(), stdin=asyncio.subprocess.DEVNULL,
        stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE, start_new_session=True,
    )
    async def drain(reader):
        kept = bytearray()
        total = 0
        while True:
            chunk = await reader.read(8192)
            if not chunk:
                break
            total += len(chunk)
            if len(kept) < max_output_bytes:
                kept.extend(chunk[:max_output_bytes-len(kept)])
        msg = kept.decode("utf-8", errors="replace")
        truncated = total > len(kept)
        return msg + ("\n...[truncated]" if truncated else ""), truncated
    tasks = [asyncio.create_task(drain(proc.stdout)), asyncio.create_task(drain(proc.stderr)),
             asyncio.create_task(proc.wait())]
    try:
        out, err, code = await asyncio.wait_for(asyncio.gather(*tasks), timeout=timeout_sec)
        return {"ok": code == 0, "timed_out": False, "exit_code": code,
                "stdout": out[0], "stderr": err[0], "truncated": out[1] or err[1]}
    except asyncio.TimeoutError:
        return {"ok": False, "timed_out": True, "exit_code": 124, "stdout": "", "stderr": "",
                "truncated": False}
    finally:
        if proc.returncode is None or any(not t.done() or t.cancelled() for t in tasks):
            try:
                os.killpg(proc.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            except OSError:
                if proc.returncode is None:
                    proc.kill()
        for task in tasks:
            if not task.done():
                task.cancel()
        try:
            await asyncio.wait_for(proc.wait(), 2)
        except asyncio.TimeoutError:
            pass


def _try_parse_json(raw: str) -> Any | None:
    text = raw.strip()
    if not text:
        return None
    try:
        return json.loads(text)
    except Exception:
        return None


class BearerAndOAuthMiddleware:
    """Pure ASGI middleware handling OAuth 2.1 routes + constant-time Bearer auth."""

    def __init__(
        self,
        app: ASGIApp,
        oauth_store: OAuth21Store,
        oauth_enabled: bool = True,
        healthz_public: bool = False,
        allowed_hosts: list[str] | None = None,
        public_base_url: str = "",
        activity: BridgeActivity | None = None,
        board: OWNBoard | None = None,
        host_identity: OWNHostIdentity | None = None,
        board_audit_path: Path | None = None,
        client_policy: OWNClientPolicy | None = None,
        policy_config: dict[str,Any] | None = None,
    ) -> None:
        self.app = app
        self.oauth_store = oauth_store
        self.oauth_enabled = oauth_enabled
        self._healthz_public = healthz_public
        self._allowed_hosts = allowed_hosts or ["127.0.0.1:*", "localhost:*"]
        self._public_base_url = public_base_url
        self.activity = activity
        self.board = board
        self.host_identity = host_identity
        self.board_audit_path = board_audit_path
        self.client_policy = client_policy
        self.policy_config = policy_config or {}

    async def __call__(self, scope: Scope, receive: Receive, send: Send) -> None:
        if scope["type"] != "http":
            await self.app(scope, receive, send)
            return

        path = scope.get("path", "")
        headers = Headers(scope=scope)
        host = headers.get("host", "").lower()
        origin = headers.get("origin")
        allowed_origin = origin is None or origin == self._public_base_url or (
            origin == f"http://{host}" and host.startswith(("127.0.0.1:", "localhost:")))
        if not any(fnmatch.fnmatchcase(host, h) for h in self._allowed_hosts) or not allowed_origin:
            # Diagnostics deliberately contain path (no query), host and Origin only.
            logging.getLogger("gemini-mac-mcp").warning("HTTP origin/host rejected: %s", json.dumps({"path":path[:100],"method":scope.get("method"),"host":host[:253],"origin":str(origin)[:253]}))
            await send({"type": "http.response.start", "status": 421, "headers": []})
            await send({"type": "http.response.body", "body": b"Misdirected request"})
            return
        if self._healthz_public and path == "/healthz":
            body = b'{"status":"ok"}'
            await send(
                {
                    "type": "http.response.start",
                    "status": 200,
                    "headers": [(b"content-type", b"application/json")],
                }
            )
            await send({"type": "http.response.body", "body": body})
            return

        if self.oauth_enabled and path in OAUTH_PATHS:
            request = Request(scope, receive)
            response = await handle_oauth_request(self.oauth_store, request)
            await response(scope, receive, send)
            return

        headers = Headers(scope=scope)
        auth_header = headers.get("authorization", "")
        parts = auth_header.split(None, 1)
        if len(parts) != 2 or parts[0].lower() != "bearer":
            base = self.oauth_store.base_url(headers, scope.get("scheme", "http"))
            await self._send_401(send, "Missing or malformed Bearer token", base)
            return

        provided = parts[1].strip().encode("utf-8")
        client_host = (scope.get("client") or ("", 0))[0]
        local_host = host == "127.0.0.1" or host == "localhost" or host.startswith(("127.0.0.1:", "localhost:"))
        allow_static = (local_host and client_host in {"127.0.0.1","::1"}
                        and scope.get("scheme") == "http"
                        and not any(headers.get(key) is not None for key in
                                    ("forwarded","x-forwarded-for","x-forwarded-host","x-forwarded-proto")))
        if not self.oauth_store.is_valid_bearer(provided, allow_static=allow_static):
            base = self.oauth_store.base_url(headers, scope.get("scheme", "http"))
            await self._send_401(send, "Invalid or expired Bearer token", base)
            return

        # Request-local identity is attached only AFTER existing Bearer auth.
        # FastMCP's request context carries this actual ASGI request, not a
        # session-global client name or caller-supplied principal.
        principal = self._board_principal(provided, allow_static)
        scope = dict(scope)
        scope["own_board_principal"] = principal
        if path == "/own/board":
            await self._owner_board(scope, receive, send, principal)
        elif path == "/own/client-policy":
            await self._owner_client_policy(scope,receive,send,principal)
        elif path == "/own/device-authorization":
            await self._owner_device_authorization(scope,receive,send,principal)
        elif path == "/mcp" and self.activity is not None:
            await self.activity.observe(self.app, scope, receive, send, self.oauth_store, provided)
        else:
            await self.app(scope, receive, send)

    def _board_principal(self, provided: bytes, allow_static: bool) -> BoardPrincipal | None:
        static_key = self.oauth_store._static_token_bytes
        identity = authenticated_identity(self.oauth_store, provided, static_key)
        if identity is None:
            return None
        alias, _, kind = identity
        owner = kind == "local" and allow_static
        if kind == "local" and not owner:
            return None
        record = self.oauth_store.access_tokens.get(hashlib.sha256(provided).hexdigest(), {})
        raw_cid = record.get("client_id", "") if isinstance(record,dict) else ""
        try:
            forbidden = (provided.decode("utf-8"),static_key.decode("utf-8"),
                         self.oauth_store._owner_secret_bytes.decode("utf-8"),
                         raw_cid if isinstance(raw_cid,str) else "")
        except UnicodeError:
            return None
        return BoardPrincipal("owner" if owner else alias, owner, forbidden)

    async def _owner_device_authorization(self,scope:Scope,receive:Receive,send:Send,principal:BoardPrincipal|None) -> None:
        """Direct loopback owner only. Never grants tool or Board permissions."""
        status=200
        store=self.oauth_store
        enabled=self.oauth_enabled and store._allow_device_authorization
        body={"ok":False,"code":"denied"}
        try:
            if principal is None or not principal.owner:
                status=403
            elif scope.get("method")=="GET":
                body={"ok":True,"enabled":enabled,"pairing_open_until":store.device_pairing_until if enabled else None,
                      "requests":store.owner_device_requests() if enabled else []}
            elif scope.get("method")=="POST":
                if not enabled:
                    status=403
                else:
                    req=Request(scope,receive)
                    if req.headers.get("content-type","").split(";")[0].strip().lower()!="application/json":
                        raise ValueError("JSON required")
                    raw=bytearray()
                    async for chunk in req.stream():
                        if len(raw)+len(chunk)>4096: raise ValueError("Body limit")
                        raw.extend(chunk)
                    def unique_object(pairs):
                        if len({k for k,v in pairs})!=len(pairs): raise ValueError("duplicate key")
                        return dict(pairs)
                    payload=json.loads(raw,object_pairs_hook=unique_object)
                    if not isinstance(payload,dict) or not all(isinstance(v,str) for v in payload.values()):
                        raise ValueError("Invalid payload")
                    action=payload.get("action")
                    if action in ("open_pairing","close_pairing") and set(payload)=={"action"}:
                        accepted=store.owner_set_device_pairing(action=="open_pairing")
                    elif action in ("approve","deny") and set(payload)=={"action","request_id","user_code","expected_status"}:
                        accepted=store.owner_decide_device(payload["request_id"],payload["user_code"],payload["expected_status"],action)
                    else:
                        raise ValueError("Invalid action")
                    if not accepted:
                        status=409;body={"ok":False,"code":"conflict"}
                    else:
                        body={"ok":True,"enabled":enabled,"pairing_open_until":store.device_pairing_until,
                              "requests":store.owner_device_requests()}
            else:
                status=405;body={"ok":False,"code":"invalid_request"}
        except (ValueError,UnicodeError,RecursionError):
            status=400;body={"ok":False,"code":"invalid_request"}
        except Exception:
            status=503;body={"ok":False,"code":"unavailable"}
        await JSONResponse(body,status_code=status,headers={"Cache-Control":"no-store"})(scope,receive,send)

    async def _owner_client_policy(self,scope:Scope,receive:Receive,send:Send,principal:BoardPrincipal|None) -> None:
        """Direct local owner only. No remote policy changes or credential output."""
        started=time.monotonic()
        status=200
        audit_name="client_policy"
        try:
            if principal is None or not principal.owner:
                raise PolicyError("denied")
            if self.client_policy is None:
                raise PolicyError("invalid_storage")
            owner=ClientPrincipal("owner",True)
            candidates=eligible_oauth_clients(self.oauth_store,self.oauth_store._static_token_bytes)
            eligible={c["alias"] for c in candidates}
            legacy=_legacy_alias(self.policy_config)
            host_roots=self.policy_config.get("allowed_roots",[])
            supported=ENFORCED_CLIENT_CAPABILITIES & _host_client_caps(self.policy_config)
            method=scope.get("method")
            board_state=self.board.list(principal) if self.board is not None else None
            if method=="GET":
                state=self.client_policy.snapshot(owner)
            elif method=="POST":
                req=Request(scope,receive)
                if req.headers.get("content-type","").split(";")[0].strip().lower() != "application/json":
                    raise PolicyError("invalid_request")
                raw=bytearray()
                async for chunk in req.stream():
                    if len(raw)+len(chunk)>32768:
                        raise PolicyError("invalid_request")
                    raw.extend(chunk)
                try:
                    data=json.loads(raw)
                except (ValueError,UnicodeError,RecursionError):
                    raise PolicyError("invalid_request") from None
                if not isinstance(data,dict) or not isinstance(data.get("action"),str):
                    raise PolicyError("invalid_request")
                action=data["action"]
                alias=data.get("alias")
                if alias==legacy and legacy is not None and action in {"set", "revoke"}:
                    raise PolicyError("legacy_local_config")
                if action in {"disconnect", "board_access"}:
                    fields={"action","alias","expected_revision","board_revision"}
                    if action=="board_access": fields.add("enabled")
                    if set(data)!=fields or not isinstance(alias,str) or not OAUTH_ALIAS.fullmatch(alias) or board_state is None:
                        raise PolicyError("invalid_request")
                    state=self.client_policy.snapshot(owner)
                    if type(data["expected_revision"]) is not int or data["expected_revision"]!=state["revision"] or type(data["board_revision"]) is not int or data["board_revision"]!=board_state["revision"]:
                        raise PolicyError("conflict")
                    members=board_state.get("client_aliases",[])
                    if action=="board_access":
                        audit_name="client_board_access"
                        enabled=data["enabled"]
                        if type(enabled) is not bool or (enabled and (alias not in eligible or not board_state.get("enabled"))):
                            raise PolicyError("denied")
                        board_state=self.board.manage(principal,{"action":"invite" if enabled else "remove_invite","expected_revision":board_state["revision"],"client_alias":alias},eligible)
                    else:
                        audit_name="client_disconnect"
                        # Revoke the real OAuth identity FIRST. Even if secondary cleanup
                        # fails, no future request can use the disconnected identity.
                        matches=[cid for cid in self.oauth_store.clients if client_alias(self.oauth_store._static_token_bytes,b"oauth",cid.encode("utf-8"))==alias]
                        if len(matches)>1: raise PolicyError("invalid_storage")
                        if not matches and alias not in members and alias not in state["grants"]:
                            raise PolicyError("denied")
                        if matches: self.oauth_store.disconnect_client(matches[0])
                        if alias in members:
                            board_state=self.board.manage(principal,{"action":"remove_invite","expected_revision":board_state["revision"],"client_alias":alias},eligible)
                        if alias in state["grants"]:
                            state=self.client_policy.revoke(owner,alias,state["revision"])
                        candidates=eligible_oauth_clients(self.oauth_store,self.oauth_store._static_token_bytes)
                        eligible={c["alias"] for c in candidates}
                elif action=="set":
                    audit_name="client_policy_set"
                    if set(data)!={"action","alias","capabilities","roots","expires_at","expected_revision"}:
                        raise PolicyError("invalid_request")
                    selected=data["capabilities"]
                    if (not isinstance(selected,list) or not selected or not all(isinstance(k,str) for k in selected)
                            or len(selected)!=len(set(selected)) or not set(selected)<=supported):
                        raise PolicyError("unsupported_capability")
                    if "trash" in selected and "file_write" not in selected:
                        raise PolicyError("unsupported_capability")
                    state=self.client_policy.set_grant(owner,alias,selected,data["roots"],data["expires_at"],
                            data["expected_revision"],eligible_aliases=eligible,host_roots=host_roots)
                elif action=="revoke":
                    audit_name="client_policy_revoke"
                    if set(data)!={"action","alias","expected_revision"}:
                        raise PolicyError("invalid_request")
                    state=self.client_policy.revoke(owner,alias,data["expected_revision"])
                else:
                    raise PolicyError("invalid_request")
            else:
                raise PolicyError("invalid_request")
            # OAuth consent may outlive all usable tokens. Do not present a
            # historical registration as a connected client or an active grant.
            now=time.time()
            usable={record.get("client_id") for record in (*self.oauth_store.access_tokens.values(), *self.oauth_store.refresh_tokens.values())
                    if record.get("exp",0)>now and record.get("scope")=="mcp" and record.get("resource")==self.oauth_store._public_base_url+"/mcp"}
            live_aliases={client_alias(self.oauth_store._static_token_bytes,b"oauth",cid.encode("utf-8"))
                          for cid in usable if isinstance(cid,str) and self.oauth_store._client_redirects_allowed(cid)}
            candidates=[{**c,"connected":c["alias"] in live_aliases} for c in candidates]
            body={"ok":True,"policy":state,"eligible_clients":candidates,
                  "legacy_client_alias":legacy if legacy in eligible else None,"supported_capabilities":sorted(supported),
                  "host_roots":[str(r) for r in host_roots],
                  "board_revision":board_state["revision"] if board_state is not None else None,
                  "board_members":board_state.get("client_aliases",[]) if board_state is not None else [],
                  "board_enabled":bool(board_state and board_state.get("enabled"))}
        except BoardError as exc:
            status={"denied":403,"conflict":409,"storage":503}.get(exc.code,400)
            body={"ok":False,"code":exc.code,"error":"Client access change not fully confirmed. Refresh current access."}
        except PolicyError as exc:
            status={"denied":403,"conflict":409,"invalid_storage":503,"storage_busy":503}.get(exc.code,400)
            body={"ok":False,"code":exc.code,"error":"Client policy request denied or invalid."}
        except Exception:
            status=503
            body={"ok":False,"code":"invalid_storage","error":"Client policy unavailable."}
        if self.board_audit_path is not None and scope.get("method")=="POST":
            _append_audit_log(self.board_audit_path,"",audit_name,{},0 if status==200 else 1,
                              (time.monotonic()-started)*1000,status==200)
        await JSONResponse(body,status_code=status,headers={"Cache-Control":"no-store"})(scope,receive,send)

    async def _owner_board(self,scope:Scope,receive:Receive,send:Send,principal:BoardPrincipal|None) -> None:
        started = time.monotonic()
        action = "owner"
        status = 200
        try:
            if principal is None or not principal.owner:
                raise BoardError("denied","Only the local owner can use this board endpoint.")
            if self.board is None or self.host_identity is None:
                raise BoardError("storage","Board unavailable.")
            candidates = eligible_oauth_clients(self.oauth_store,self.oauth_store._static_token_bytes)
            if scope.get("method") == "GET":
                result = self.board.list(principal)
                identity = self.host_identity.get()
            elif scope.get("method") == "POST":
                req = Request(scope,receive)
                if req.headers.get("content-type","").split(";")[0].strip().lower() != "application/json":
                    raise BoardError("invalid","JSON required.")
                data = bytearray()
                async for chunk in req.stream():
                    if len(data)+len(chunk) > 32768:
                        raise BoardError("invalid","Board request exceeds size budget.")
                    data.extend(chunk)
                try:
                    payload = json.loads(data)
                except (ValueError,UnicodeError):
                    raise BoardError("invalid","Invalid board JSON.") from None
                if isinstance(payload,dict) and isinstance(payload.get("action"),str) and payload.get("action") in {
                    "configure","invite","remove_invite","create","bulk_create","update","set_meta","move_stage",
                    "approve","request_changes","upsert_session","assign","claim","release","complete","handoff",
                    "block","reopen","comment","register_project","register_checkout","attach_checkout","unlink_checkout"
                }:
                    action = payload["action"]
                # Verify logical host/board identity before mutating the board.
                self.board.list(principal)
                self.host_identity.get()
                result = self.board.manage(principal,payload,{c["alias"] for c in candidates})
                identity = self.host_identity.get()
            else:
                raise BoardError("invalid","Use GET or POST.")
            body = {"ok":True,"identity":identity,"board":result,"eligible_clients":candidates}
        except BoardError as exc:
            status = {"denied":403,"invalid":400,"conflict":409,"storage":503}.get(exc.code,400)
            body = {"ok":False,"code":exc.code,"error":exc.message}
        except Exception:
            status = 503
            body = {"ok":False,"code":"storage","error":"Board unavailable."}
        if self.board_audit_path is not None and scope.get("method") == "POST":
            _append_audit_log(self.board_audit_path,"","board_"+action,{},0 if status==200 else 1,
                              (time.monotonic()-started)*1000,status==200)
        response = JSONResponse(body,status_code=status,headers={"Cache-Control":"no-store"})
        await response(scope,receive,send)

    async def _send_401(self, send: Send, message: str, base_url: str) -> None:
        if self.oauth_enabled:
            www_auth = (
                f'Bearer realm="gemini-mac-mcp", '
                f'resource_metadata="{base_url}/.well-known/oauth-protected-resource"'
            )
        else:
            www_auth = 'Bearer realm="gemini-mac-mcp"'
        body = json.dumps({"error": "unauthorized", "detail": message}).encode("utf-8")
        await send(
            {
                "type": "http.response.start",
                "status": 401,
                "headers": [
                    (b"content-type", b"application/json"),
                    (b"www-authenticate", www_auth.encode("utf-8")),
                    (b"content-length", str(len(body)).encode("ascii")),
                ],
            }
        )
        await send({"type": "http.response.body", "body": body})


def create_mcp_server(config: dict[str, Any], board: OWNBoard | None = None,
                      host_identity: OWNHostIdentity | None = None,
                      client_policy: OWNClientPolicy | None = None) -> FastMCP:
    """Create and configure the FastMCP server with scoped tools, agy wrappers, and isolated browser."""
    allowed_hosts = config["allowed_hosts"]
    if "*" in allowed_hosts:
        raise ValueError("Wildcard hosts are forbidden.")
    else:
        transport_security = TransportSecuritySettings(
            enable_dns_rebinding_protection=True,
            allowed_hosts=allowed_hosts,
            allowed_origins=[
                f"http://{h}" for h in allowed_hosts if "127.0.0.1" in h or "localhost" in h
            ] + [config["public_base_url"]] if config.get("public_base_url") else [],
        )

    class AuthorizedFastMCP(FastMCP):
        """Authorize the real tool dispatch, not a caller-declared identity.

        FastMCP exposes the current request even for stateful sessions. The
        principal is inserted by our middleware only after Bearer validation.
        """
        async def call_tool(self,name:str,arguments:dict[str,Any]):
            started=time.monotonic()
            principal=None
            try:
                request=self.get_context().request_context.request
                if request is not None:
                    principal=request.scope.get("own_board_principal")
            except (AttributeError,ValueError):
                pass
            decision=None
            code="denied"
            roots:tuple[Path,...]=()
            limited_metadata=True
            if isinstance(principal,BoardPrincipal):
                if principal.owner and principal.id=="owner":
                    code="allow"
                    limited_metadata=False
                    if name in SCOPED_FILE_TOOLS:
                        roots=tuple(config["allowed_roots"])
                elif not principal.owner and OAUTH_ALIAS.fullmatch(principal.id):
                    actor=ClientPrincipal(principal.id,False)
                    if name in BOARD_ACCESS_TOOLS:
                        # Board authority is independent of filesystem policy.
                        # Never infer membership from an argument or client name.
                        try:
                            if board is not None:
                                board.list(principal)
                                code="allow"
                        except BoardError:
                            code="denied"
                    elif principal.id==_legacy_alias(config) and name in LEGACY_COMPAT_TOOLS:
                        code="allow"
                        limited_metadata=False
                        if name in SCOPED_FILE_TOOLS:
                            roots=tuple(config["allowed_roots"])
                    elif name in SCOPED_FILE_TOOLS or name=="system_status":
                        if client_policy is not None:
                            host_caps=_host_client_caps(config)
                            decision=client_policy.authorize(actor,name,host_caps,config["allowed_roots"])
                            code=decision.code
                            if decision.allowed:
                                roots=decision.roots
                                if name=="move_to_trash":
                                    # A destructive move also needs explicit
                                    # write authority for the same source root.
                                    writes=client_policy.authorize(actor,"write_file",host_caps,config["allowed_roots"])
                                    roots=client_policy._intersect(roots,writes.roots) if writes.allowed else ()
                                    if not roots:
                                        code="capability_denied"
                                    else:
                                        code="allow"
                                elif name in SCOPED_FILE_TOOLS and not roots:
                                    code="no_authorized_root"
                                else:
                                    code="allow"
                        else:
                            code="invalid_policy"
                    else:
                        # No verified per-client command/AGY executor, isolated
                        # browser profile or native GUI target exists yet. Even
                        # an out-of-band grant cannot enable these adapters.
                        code="unscoped_tool"
            if code!="allow" or (name in SCOPED_FILE_TOOLS and not roots):
                _append_audit_log(Path(config["audit_log_path"]),"","client_policy_denied",{},1,
                                  (time.monotonic()-started)*1000,False)
                return {"ok":False,"code":code if code!="allow" else "no_authorized_root",
                        "error":"Tool is not authorized for this client."}
            token=_REQUEST_FILE_ROOTS.set(roots if name in SCOPED_FILE_TOOLS else None)
            metadata_token=_REQUEST_LIMITED_METADATA.set(limited_metadata)
            try:
                return await super().call_tool(name,arguments)
            finally:
                _REQUEST_LIMITED_METADATA.reset(metadata_token)
                _REQUEST_FILE_ROOTS.reset(token)

    mcp = AuthorizedFastMCP(
        name="gemini-mac-mcp",
        instructions=(
            "Unified remote-control MCP server for macOS. Provides Antigravity CLI (agy) "
            "headless execution, isolated Playwright Chromium browser automation (never touches Safari), "
            "scoped shell/file operations within ALLOWED_ROOTS, system status, screenshot capture, "
            "and optional GUI actions when ENABLE_GUI=1. The cooperative OWN task board is available "
            "only to explicitly invited authenticated OAuth clients or the local owner. Tool schemas are "
            "discoverable, but every tool invocation is checked against the actual client's permissions."
        ),
        host=config["host"],
        port=config["port"],
        streamable_http_path="/mcp",
        stateless_http=config["stateless_http"],
        transport_security=transport_security,
    )

    allowed_roots: list[Path] = config["allowed_roots"]
    audit_path: Path = config["audit_log_path"]
    auth_token: str = config["auth_token"]
    max_output_bytes: int = config["max_output_bytes"]
    max_file_read_bytes: int = config["max_file_read_bytes"]
    max_command_timeout: int = config["max_command_timeout"]
    git_status_cwd: str = config["git_status_cwd"]
    agy_bin: str = config["agy_bin"]
    command_profile = config.get("command_profile", "restricted")
    if command_profile not in COMMAND_PROFILES:
        raise ValueError("Invalid command_profile.")
    trash_dir = Path(config.get("trash_dir", Path.home() / ".Trash")).expanduser()
    capabilities = _validated_capabilities(config.get("capabilities"))

    def _permit(*keys):
        if not all(capabilities[key] for key in keys):
            raise PermissionError("Tool disabled by owner capability settings.")

    def _disabled(*keys):
        return not all(capabilities[key] for key in keys)

    def _capability_error():
        return {"ok":False,"error":"Tool disabled by owner capability settings.","exit_code":2}


    agy_slots = asyncio.Semaphore(1)
    browser_slots = asyncio.Semaphore(1)
    bridge_conversations: dict[str, str] = {}
    convo_path = config["oauth_state_path"].parent / "bridge_conversations.json" if config.get("oauth_state_path") else None
    if convo_path and convo_path.exists() and not convo_path.is_symlink():
        try:
            stored = json.loads(convo_path.read_text())
            if isinstance(stored, dict):
                bridge_conversations.update(stored)
        except (OSError, ValueError):
            pass

    def remember_conversation(parsed, directory):
        if not isinstance(parsed, dict):
            return
        cid = parsed.get("conversation_id")
        if not isinstance(cid, str) or not CONVERSATION_ID_RE.fullmatch(cid):
            return
        bridge_conversations[cid] = str(directory)
        if convo_path:
            convo_path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
            fd, tmp = tempfile.mkstemp(dir=convo_path.parent)
            try:
                with os.fdopen(fd, "w") as f:
                    json.dump(bridge_conversations, f)
                os.replace(tmp, convo_path)
            finally:
                if os.path.exists(tmp):
                    os.unlink(tmp)


    def _audit(
        tool: str,
        args: dict[str, Any],
        started: float,
        exit_code: int,
        ok: bool,
        error: str | None = None,
    ) -> None:
        _append_audit_log(
            audit_path=audit_path,
            active_token=auth_token,
            tool=tool,
            args=args,
            exit_code=exit_code,
            duration_ms=(time.monotonic() - started) * 1000.0,
            ok=ok,
            error=error,
        )

    def _resolve_agy_binary() -> str:
        resolved = shutil.which(agy_bin)
        if not resolved:
            raise FileNotFoundError(
                f"Antigravity CLI binary '{agy_bin}' not found on PATH. "
                "Install it or set AGY_BIN in .env."
            )
        return resolved

    def _agy_policy_flags(mode, workspace):
        private = [PROJECT_DIR, INSTALL_DIR, STATE_DIR, LEGACY_STATE_DIR, Path.home() / ".ssh",
                   Path.home() / ".gemini", Path.home() / ".antigravity",
                   Path.home() / ".config", Path.home() / ".aws", Path.home() / ".gnupg",
                   Path.home() / "Library", workspace / ".git", workspace / ".env", workspace / ".npmrc", workspace / ".ssh"]
        denied = ["mcp(*)", "execute_url(*)", "read_url(*)", "download_url(*)", "unsandboxed(*)"]
        inspected = 0
        for dirpath, dirs, files in os.walk(workspace, followlinks=False):
            for name in list(dirs) + files:
                inspected += 1
                if inspected > 30000:
                    raise PermissionError("AGY project too large for safe credential-path scan; choose narrower cwd.")
                target = Path(dirpath) / name
                private_name = _is_private_name(name) or name.casefold() in {"hooks.json", "mcp_config.json"}
                try:
                    st = target.lstat()
                    linked = stat.S_ISLNK(st.st_mode) or (stat.S_ISREG(st.st_mode) and st.st_nlink != 1)
                except OSError:
                    raise PermissionError("AGY project changed during inspection.")
                if private_name or linked:
                    private.append(target)
                    if name in dirs:
                        dirs.remove(name)
                if len(private) > 150:
                    raise PermissionError("Too many sensitive/linked paths for AGY; choose an isolated project copy.")
        for path in private:
            denied += [f"read_file({path})", f"write_file({path})"]
        settings = {"agentMode": mode, "allowNonWorkspaceAccess": False,
                    "enableTerminalSandbox": True, "toolPermission": "proceed-in-sandbox",
                    "useG1Credits": False, "modelProvider": "", "sharedServer": "off",
                    "permissions": {"allow": [f"read_file({workspace})", *([f"write_file({workspace})"] if mode == "accept-edits" else [])], "ask": [], "deny": denied}}
        return ["--sandbox", "--disable-slash-commands", "--no-server",
                "--settings", json.dumps(settings, separators=(",", ":")), f"--mode={mode}"]

    def _agy_allowed():
        return not _disabled("file_read","file_write","commands") and config.get("agy_enabled", True) and (not config.get("public_base_url", "").startswith("https://") or config.get("agy_enable_remote", False))

    def _agy_workspace(cwd):
        if config.get("require_explicit_agy_cwd") and not cwd:
            if not allowed_roots or allowed_roots[0] != Path.home() / "GeminiWorkspace":
                raise PermissionError("AGY requires explicit concrete project cwd.")
        path = _resolve_allowed_path(cwd, allowed_roots) if cwd else allowed_roots[0]
        broad = {Path.home() / "Downloads", Path.home() / "05_Repo", PROJECT_DIR}
        if any(tuple(p.casefold() for p in path.parts)==tuple(p.casefold() for p in base.parts) for base in broad) or _within_casefold(path, PROJECT_DIR) or _within_casefold(PROJECT_DIR, path):
            raise PermissionError("AGY requires a concrete project, not a broad root or bridge installation.")
        with _open_directory(path, allowed_roots):
            pass
        if any(base in path.parents for base in broad - {PROJECT_DIR}) and not any(
            (path / marker).exists() for marker in (".git", "package.json", "pyproject.toml", "Cargo.toml", "AGENTS.md", "Makefile", "go.mod")
        ):
            raise PermissionError("AGY cwd must identify a concrete project directory.")
        return path

    @mcp.tool()
    async def agy_run(
        prompt: str,
        cwd: str | None = None,
        mode: str = "accept-edits",
        sandbox: bool = True,
        timeout_sec: int = 120,
    ) -> dict[str, Any]:
        """Run a headless Antigravity CLI task (`agy -p ... --output-format json`)."""
        started = time.monotonic()
        effective_timeout = max(5, min(int(timeout_sec), max_command_timeout))
        args_meta = {
            "prompt": prompt,
            "cwd": cwd,
            "mode": mode,
            "sandbox": sandbox,
            "timeout_sec": effective_timeout,
        }
        if not prompt.strip() or len(prompt) > 32000:
            _audit("agy_run", args_meta, started, 2, False, "empty prompt")
            return {"ok": False, "error": "Prompt cannot be empty.", "exit_code": 2}
        if not _agy_allowed():
            return {"ok": False, "error": "Public AGY disabled pending isolated runtime acceptance.", "exit_code": 2}
        if not sandbox:
            return {"ok": False, "error": "Disabling sandbox is forbidden.", "exit_code": 2}
        if mode not in ALLOWED_AGY_MODES:
            msg = f"Invalid mode '{mode}'. Allowed: {sorted(ALLOWED_AGY_MODES)}"
            _audit("agy_run", args_meta, started, 2, False, msg)
            return {"ok": False, "error": msg, "exit_code": 2}

        try:
            exe = _resolve_agy_binary()
            work_dir = _agy_workspace(cwd)
            if not work_dir.is_dir():
                raise NotADirectoryError(f"Working directory does not exist: {work_dir}")
            argv = [exe, f"--print={prompt}", "--output-format", "json", *_agy_policy_flags(mode, work_dir)]
            async with agy_slots:
                res = await _run_argv(argv, work_dir, effective_timeout, max_output_bytes)
        except Exception as exc:
            _audit("agy_run", args_meta, started, 1, False, str(exc))
            return {"ok": False, "error": str(exc), "exit_code": 1}

        parsed = _try_parse_json(res["stdout"])
        permission_denied = isinstance(parsed, dict) and bool(parsed.get("denied_actions"))
        if permission_denied:
            res["ok"] = False
        if res["ok"]:
            remember_conversation(parsed, work_dir)
        _audit("agy_run", args_meta, started, res["exit_code"], res["ok"])
        return {
            "ok": res["ok"],
            "exit_code": res["exit_code"],
            "timed_out": res["timed_out"],
            "permission_denied": permission_denied,
            "cwd": str(work_dir),
            "result": parsed if parsed is not None else res["stdout"],
            "stderr": res["stderr"],
            "duration_ms": round((time.monotonic() - started) * 1000.0, 2),
        }

    @mcp.tool()
    async def agy_resume(
        conversation_id: str,
        prompt: str,
        cwd: str | None = None,
        timeout_sec: int = 120,
    ) -> dict[str, Any]:
        """Continue an existing Antigravity CLI conversation by ID (`agy --conversation <id> -p`)."""
        started = time.monotonic()
        effective_timeout = max(5, min(int(timeout_sec), max_command_timeout))
        args_meta = {
            "conversation_id": conversation_id,
            "prompt": prompt,
            "cwd": cwd,
            "timeout_sec": effective_timeout,
        }
        if not _agy_allowed():
            return {"ok": False, "error": "Public AGY disabled pending isolated runtime acceptance.", "exit_code": 2}
        cid = conversation_id.strip()
        if not CONVERSATION_ID_RE.match(cid):
            msg = "Invalid conversation_id format."
            _audit("agy_resume", args_meta, started, 2, False, msg)
            return {"ok": False, "error": msg, "exit_code": 2}
        if not prompt.strip() or len(prompt) > 32000:
            _audit("agy_resume", args_meta, started, 2, False, "empty prompt")
            return {"ok": False, "error": "Prompt cannot be empty.", "exit_code": 2}

        try:
            exe = _resolve_agy_binary()
            if cid not in bridge_conversations:
                raise PermissionError("Only conversations created by this bridge may resume.")
            original = _agy_workspace(bridge_conversations[cid])
            work_dir = _agy_workspace(cwd) if cwd else original
            if work_dir != original:
                raise PermissionError("Conversation workspace cannot change.")
            argv = [exe, "--conversation", cid, f"--print={prompt}", "--output-format", "json", *_agy_policy_flags("accept-edits", work_dir)]
            async with agy_slots:
                res = await _run_argv(argv, work_dir, effective_timeout, max_output_bytes)
        except Exception as exc:
            _audit("agy_resume", args_meta, started, 1, False, str(exc))
            return {"ok": False, "error": str(exc), "exit_code": 1}

        parsed = _try_parse_json(res["stdout"])
        permission_denied = isinstance(parsed, dict) and bool(parsed.get("denied_actions"))
        if permission_denied:
            res["ok"] = False
        _audit("agy_resume", args_meta, started, res["exit_code"], res["ok"])
        return {
            "ok": res["ok"],
            "exit_code": res["exit_code"],
            "timed_out": res["timed_out"],
            "permission_denied": permission_denied,
            "conversation_id": cid,
            "result": parsed if parsed is not None else res["stdout"],
            "stderr": res["stderr"],
            "duration_ms": round((time.monotonic() - started) * 1000.0, 2),
        }

    @mcp.tool()
    async def agy_usage() -> dict[str, Any]:
        """Check Antigravity CLI model quota (`agy usage --json`)."""
        started = time.monotonic()
        if not _agy_allowed():
            return _capability_error()
        try:
            exe = _resolve_agy_binary()
            res = await _run_argv([exe, "usage", "--json"], allowed_roots[0], 20, max_output_bytes)
        except Exception as exc:
            _audit("agy_usage", {}, started, 1, False, str(exc))
            return {"ok": False, "error": str(exc), "exit_code": 1}

        parsed = _try_parse_json(res["stdout"])
        _audit("agy_usage", {}, started, res["exit_code"], res["ok"])
        return {
            "ok": res["ok"],
            "exit_code": res["exit_code"],
            "usage": parsed if parsed is not None else res["stdout"],
            "stderr": res["stderr"],
        }

    @mcp.tool()
    async def agy_conversations(limit: int = 20) -> dict[str, Any]:
        """List saved Antigravity CLI conversations (`agy conversations list`)."""
        started = time.monotonic()
        if not _agy_allowed():
            return _capability_error()
        capped = max(1, min(int(limit), 100))
        data = [{"conversation_id": cid, "cwd": directory}
                for cid, directory in list(bridge_conversations.items())[-capped:]]
        _audit("agy_conversations", {"limit": capped}, started, 0, True)
        return {"ok": True, "exit_code": 0, "conversations": data}

    @mcp.tool()
    async def run_isolated_browser(
        url: str,
        action: str = "snapshot",
        selector: str = "",
        timeout_sec: int = 30,
    ) -> dict[str, Any]:
        """Open a URL in isolated Playwright Chromium (PortsKiller/MacMCPState/chromium-profile).

        Never touches the user's active Safari browser.
        """
        started = time.monotonic()
        if _disabled("browser"):
            return _capability_error()
        effective_timeout = max(5, min(int(timeout_sec), 90))
        args_meta = {"url": url, "action": action, "selector": selector}
        if len(url) > 4096 or len(selector) > 1024 or not url.startswith(("https://", "http://")):
            msg = "Only http:// and https:// URLs are allowed."
            _audit("run_isolated_browser", args_meta, started, 2, False, msg)
            return {"ok": False, "error": msg}
        if action not in {"snapshot", "screenshot", "click"}:
            msg = "action must be one of: snapshot, screenshot, click."
            _audit("run_isolated_browser", args_meta, started, 2, False, msg)
            return {"ok": False, "error": msg}

        helper = PROJECT_DIR / "browser_helper.py"
        if not helper.is_file():
            msg = "browser_helper.py not found."
            _audit("run_isolated_browser", args_meta, started, 1, False, msg)
            return {"ok": False, "error": msg}

        argv = [
            sys.executable,
            str(helper),
            "--profile-dir",
            str(STATE_DIR / "chromium-profile"),
            "--url",
            url,
            "--action",
            action,
            "--timeout-sec",
            str(effective_timeout),
        ]
        if selector:
            argv.extend(["--selector", selector])
        for host in config.get("browser_allowed_hosts", ["example.com"]):
            argv.extend(["--allowed-host", host])
        if config.get("browser_allow_click"):
            argv.append("--allow-click")

        async with browser_slots:
            res = await _run_argv(argv, PROJECT_DIR, effective_timeout + 10, max(max_output_bytes, 2_000_000))
        parsed = _try_parse_json(res["stdout"])
        ok = bool(res["ok"] and isinstance(parsed, dict) and parsed.get("ok"))
        _audit("run_isolated_browser", args_meta, started, res["exit_code"], ok)
        if isinstance(parsed, dict):
            return parsed
        return {
            "ok": False,
            "exit_code": res["exit_code"],
            "error": (res["stderr"] or res["stdout"] or "isolated browser failed").strip(),
        }

    def _copy_or_move(source, destination, move=False):
        src = _writable_target(source, allowed_roots) if move else _resolve_allowed_path(source, allowed_roots)
        dst = _writable_target(destination, allowed_roots)
        if src == dst:
            raise ValueError("Source and destination must differ.")
        with MUTATION_LOCK, _open_regular(src, allowed_roots) as (f, st):
            data = f.read(max_file_read_bytes + 1)
            if len(data) > max_file_read_bytes:
                raise ValueError("File exceeds safe copy/move size budget.")
            _atomic_write(dst, allowed_roots, data, create_only=True)
            if move:
                with _open_directory(src.parent, allowed_roots) as sd:
                    latest = _checked_existing(sd, src.name)
                    if (latest.st_dev, latest.st_ino, latest.st_mtime_ns, latest.st_size) != (
                        st.st_dev, st.st_ino, st.st_mtime_ns, st.st_size
                    ):
                        raise PermissionError("Source changed; copy retained, source not removed.")
                    os.unlink(src.name, dir_fd=sd)
        return str(dst)

    @mcp.tool()
    async def run_command(
        cmd: str, cwd: str | None = None, timeout_sec: int = 30
    ) -> dict[str, Any]:
        """Execute a shell command with timeout, output truncation, and audit logging."""
        started = time.monotonic()
        if _disabled("commands"):
            return _capability_error()
        effective_timeout = max(1, min(int(timeout_sec), max_command_timeout))
        args_meta = {"cmd": cmd, "cwd": cwd, "timeout_sec": effective_timeout}

        if not cmd.strip() or len(cmd) > 32000:
            _audit("run_command", args_meta, started, 2, False, "empty command")
            return {"ok": False, "error": "Command cannot be empty.", "exit_code": 2}

        try:
            work_dir = (
                _resolve_allowed_path(cwd, allowed_roots)
                if cwd
                else allowed_roots[0]
            )
            if not work_dir.is_dir():
                raise NotADirectoryError(f"Working directory does not exist: {work_dir}")
        except Exception as exc:
            _audit("run_command", args_meta, started, 1, False, str(exc))
            return {"ok": False, "error": str(exc), "exit_code": 1}

        try:
            if _has_unquoted_shell_syntax(cmd):
                raise PermissionError("Shell syntax is not supported; use separate batch commands.")
            parts = shlex.split(cmd)
            if not parts:
                raise ValueError("Empty command.")
            verb, args = parts[0], parts[1:]
            # No shell/interpreter/script, expansion, pipelines, redirects, or arbitrary executables.
            if verb == "pwd" and not args:
                argv = ["/bin/pwd"]
            elif verb == "echo":
                argv = ["/bin/echo", *args]
            elif verb == "sleep" and len(args) == 1 and re.fullmatch(r"[0-9]{1,3}", args[0]):
                argv = ["/bin/sleep", args[0]]
            elif verb == "ls":
                _permit("file_read")
                # One optional literal workspace path; no options, recursion or dereference.
                if len(args) > 1 or any(a.startswith("-") for a in args):
                    raise PermissionError("ls accepts at most one literal workspace path.")
                target = _resolve_allowed_path(str(work_dir / (args[0] if args else ".")), allowed_roots)
                if not target.is_dir():
                    raise PermissionError("ls requires a workspace directory.")
                with _open_directory(target, allowed_roots) as fd:
                    with os.scandir(fd) as entries:
                        names = []
                        for entry in entries:
                            if not _entry_allowed(target, entry.name, allowed_roots) or entry.is_symlink():
                                continue
                            names.append(entry.name)
                            if len(names) >= 500:
                                break
                out, trunc = _truncate_bytes("\n".join(sorted(names)).encode(), max_output_bytes)
                _audit("run_command", args_meta, started, 0, True)
                return {"ok": True, "exit_code": 0, "cwd": str(work_dir), "stdout": out,
                        "stderr": "", "truncated": trunc or len(names) == 500, "timed_out": False}
            elif verb in {"cat", "head", "tail", "wc"} and len(args) == 1 and not args[0].startswith("-"):
                _permit("file_read")
                target = _resolve_allowed_path(str(work_dir / args[0]), allowed_roots)
                with _open_regular(target, allowed_roots) as (f, st):
                    raw = f.read(max_file_read_bytes + 1)
                if verb == "head":
                    raw = b"".join(raw.splitlines(keepends=True)[:10])
                elif verb == "tail":
                    if len(raw) > max_file_read_bytes:
                        raise ValueError("File too large for tail.")
                    raw = b"".join(raw.splitlines(keepends=True)[-10:])
                elif verb == "wc":
                    if len(raw) > max_file_read_bytes:
                        raise ValueError("File too large for wc.")
                    raw = f"{raw.count(bytes([10]))} {len(raw.split())} {len(raw)}\n".encode()
                out, trunc = _truncate_bytes(raw, max_output_bytes)
                _audit("run_command", args_meta, started, 0, True)
                return {"ok": True, "exit_code": 0, "cwd": str(work_dir), "stdout": out,
                        "stderr": "", "truncated": trunc, "timed_out": False}
            elif command_profile in {"workspace","turbo"} and verb in {"mkdir", "touch", "cp", "mv"}:
                _permit("file_write")
                if verb in {"cp","mv"}:
                    _permit("file_read")
                if any(arg.startswith("-") for arg in args):
                    raise PermissionError("Flags are not supported for workspace file commands.")
                if verb in {"mkdir", "touch"} and len(args) == 1:
                    target = _writable_target(str(work_dir / args[0]), allowed_roots)
                    with MUTATION_LOCK:
                        if verb == "mkdir":
                            with _open_directory(target, allowed_roots, create=True):
                                pass
                        else:
                            with _open_directory(target.parent, allowed_roots, create=True) as parent:
                                if _checked_existing(parent,target.name,allow_missing=True) is None:
                                    fd = os.open(target.name, os.O_WRONLY|os.O_CREAT|os.O_EXCL|os.O_NOFOLLOW, 0o600, dir_fd=parent)
                                    os.close(fd)
                elif verb in {"cp", "mv"} and len(args) == 2:
                    _copy_or_move(str(work_dir / args[0]), str(work_dir / args[1]), move=verb == "mv")
                else:
                    raise ValueError("Invalid workspace command arguments.")
                _audit("run_command", args_meta, started, 0, True)
                return {"ok":True, "exit_code":0, "cwd":str(work_dir), "stdout":"", "stderr":"",
                        "truncated":False,"timed_out":False}
            elif command_profile == "turbo" and verb in {"stat","sha256","sort","uniq","diff"}:
                _permit("file_read")
                required = 2 if verb == "diff" else 1
                if len(args) != required or any(arg.startswith("-") for arg in args):
                    raise ValueError("Turbo command requires literal scoped file paths only; no flags.")
                data = []
                for arg in args:
                    target = _resolve_allowed_path(str(work_dir/arg),allowed_roots)
                    with _open_regular(target,allowed_roots) as (f,st):
                        if verb == "stat":
                            data.append(json.dumps({"path":str(target),"size_bytes":st.st_size,
                                "mtime":datetime.fromtimestamp(st.st_mtime,tz=timezone.utc).isoformat(),
                                "mode":format(stat.S_IMODE(st.st_mode),"04o")}).encode())
                        else:
                            raw=f.read(max_file_read_bytes+1)
                            if len(raw)>max_file_read_bytes:
                                raise ValueError("Turbo file exceeds configured byte limit.")
                            data.append(raw)
                if verb=="stat":
                    out=data[0]+b"\n"
                elif verb=="sha256":
                    out=(hashlib.sha256(data[0]).hexdigest()+"\n").encode()
                else:
                    if sum(len(raw) for raw in data)>2_000_000 or any(b"\x00" in raw for raw in data):
                        raise ValueError("Turbo text operation requires bounded UTF-8 input.")
                    lines=[raw.decode("utf-8",errors="strict").splitlines() for raw in data]
                    if sum(len(row) for row in lines)>5000:
                        raise ValueError("Turbo text operation exceeds line budget.")
                    if verb=="sort":
                        out=("\n".join(sorted(lines[0]))+"\n").encode()
                    elif verb=="uniq":
                        uniques=[]
                        for line in lines[0]:
                            if not uniques or line!=uniques[-1]:
                                uniques.append(line)
                        out=("\n".join(uniques)+"\n").encode()
                    else:
                        out="".join(difflib.unified_diff(data[0].decode().splitlines(keepends=True),
                            data[1].decode().splitlines(keepends=True),fromfile=args[0],tofile=args[1])).encode()
                stdout,trunc=_truncate_bytes(out,max_output_bytes)
                _audit("run_command",args_meta,started,0,True)
                return {"ok":True,"exit_code":0,"cwd":str(work_dir),"stdout":stdout,"stderr":"",
                        "truncated":trunc,"timed_out":False}
            else:
                raise PermissionError("Unsupported command in selected profile; no arbitrary shell/interpreter.")
            res = await _run_argv(argv, work_dir, effective_timeout, max_output_bytes)
            _audit("run_command", args_meta, started, res["exit_code"], res["ok"])
            return {**res, "cwd": str(work_dir)}
        except Exception as exc:
            _audit("run_command", args_meta, started, 1, False, str(exc))
            return {"ok": False, "exit_code": 1, "error": str(exc)}

    @mcp.tool()
    async def batch_commands(commands: list[str], cwd: str | None = None, stop_on_error: bool = True,
                             timeout_sec: int = 30) -> dict[str, Any]:
        """Run up to 20 shell-free commands in sequence; timeout is the whole batch budget."""
        started = time.monotonic()
        if _disabled("commands"):
            return {**_capability_error(),"results":[]}
        if not commands or len(commands) > 20 or sum(len(cmd) for cmd in commands) > 64000:
            return {"ok": False, "error": "Batch requires 1–20 commands within 64K input.", "results": []}
        deadline = started + max(1, min(timeout_sec, max_command_timeout))
        results = []
        output_remaining = max_output_bytes
        for i, cmd in enumerate(commands):
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                break
            try:
                result = await asyncio.wait_for(run_command(cmd, cwd, max(1, int(remaining))), remaining)
            except asyncio.TimeoutError:
                result = {"ok":False,"exit_code":124,"timed_out":True,"error":"Batch deadline exceeded."}
            result.setdefault("stdout", "")
            result.setdefault("stderr", "")
            for stream in ("stdout","stderr"):
                raw = result[stream].encode("utf-8")
                if len(raw)>output_remaining:
                    result[stream]=raw[:output_remaining].decode("utf-8",errors="ignore")
                    result["truncated"]=True
                output_remaining=max(0,output_remaining-len(raw))
            results.append({"cmd_index": i, **result})
            if stop_on_error and not result.get("ok"):
                break
        ok = len(results) == len(commands) and all(r.get("ok") for r in results)
        _audit("batch_commands", {"count":len(commands)}, started, 0 if ok else 1, ok)
        return {"ok":ok,"results":results,"completed":len(results),"total":len(commands),
                "timed_out":time.monotonic() >= deadline or any(r.get("timed_out") for r in results)}

    @mcp.tool()
    def edit_file(paths: list[str], search: str, replacement: str, regex: bool = False,
                  dry_run: bool = True) -> dict[str, Any]:
        """Prepare bounded literal/regex multi-file text edits; dry run returns unified diffs."""
        started = time.monotonic()
        if _disabled("file_read","file_write"):
            return _capability_error()
        meta = {"count": len(paths), "regex":regex, "dry_run":dry_run}
        prepared = []
        try:
            allowed_roots = _file_request_roots()
            if not paths or len(paths) > 12 or not search or len(search) > 4096 or len(replacement) > 4096:
                raise ValueError("Require 1–12 files, nonempty search, and bounded replacement.")
            seen = set()
            total_bytes = 0
            output_budget = max_output_bytes
            deadline = time.monotonic() + 15
            with MUTATION_LOCK:
                for path in paths:
                    target = _writable_target(path, allowed_roots)
                    if target in seen:
                        raise ValueError("Duplicate path in edit.")
                    seen.add(target)
                    with _open_regular(target, allowed_roots) as (f, st):
                        raw = f.read(max_file_read_bytes + 1)
                    total_bytes += len(raw)
                    if len(raw) > max_file_read_bytes or total_bytes > 2_000_000 or b"\x00" in raw:
                        raise ValueError("Edit input exceeds text budget or is binary.")
                    old = raw.decode("utf-8", errors="strict")
                    if regex:
                        remaining = deadline - time.monotonic()
                        if remaining <= 0:
                            raise TimeoutError("Regex edit deadline exceeded.")
                        req = json.dumps({"text":old,"search":search,"replacement":replacement,
                                          "limit":max_file_read_bytes})
                        proc = subprocess.run([sys.executable, str(PROJECT_DIR / "scoped_edit_helper.py")],
                            input=req, capture_output=True, text=True, timeout=min(2, remaining),
                            env=_child_env(), cwd=str(PROJECT_DIR))
                        if proc.returncode:
                            raise ValueError("Invalid or oversized regex transformation.")
                        obj = json.loads(proc.stdout)
                        if not obj.get("ok"):
                            raise ValueError("Invalid regex transformation.")
                        new, count = obj["content"], obj["replacements"]
                    else:
                        count = old.count(search)
                        if count > 10000:
                            raise ValueError("Too many replacements.")
                        new = old.replace(search, replacement)
                    data = new.encode("utf-8")
                    if len(data) > max_file_read_bytes:
                        raise ValueError("Edited content exceeds byte limit.")
                    # Bound diff input to avoid quadratic SequenceMatcher on pathological repeated lines.
                    diff = ""
                    truncated = False
                    if old != new and output_budget > 0:
                        if len(old.splitlines()) + len(new.splitlines()) > 5000:
                            diff = "[diff omitted: too many lines]"
                            truncated = True
                        else:
                            for line in difflib.unified_diff(old.splitlines(keepends=True),new.splitlines(keepends=True),
                                                             fromfile=str(target),tofile=str(target)):
                                size = len(line.encode())
                                if size > output_budget:
                                    truncated = True
                                    break
                                diff += line
                                output_budget -= size
                    elif old != new:
                        truncated = True
                    expected = (st.st_dev, st.st_ino, st.st_mtime_ns, st.st_size)
                    prepared.append((target,data,expected,{"path":str(target),"replacements":count,
                                   "diff":diff,"diff_truncated":truncated}, old != new))
                # All files and edits must validate before any mutation.
                written = []
                if not dry_run:
                    for target,data,expected,_,changed in prepared:
                        with _open_directory(target.parent,allowed_roots) as parent:
                            now = _checked_existing(parent,target.name)
                            if (now.st_dev,now.st_ino,now.st_mtime_ns,now.st_size) != expected:
                                raise PermissionError("File changed before edits; no mutation applied.")
                    try:
                        for target,data,expected,_,changed in prepared:
                            if changed:
                                _atomic_write(target,allowed_roots,data,expected=expected)
                                written.append(str(target))
                    except Exception as exc:
                        _audit("edit_file",meta,started,1,False)
                        return {"ok":False,"error":str(exc),"written":written,"partial":bool(written)}
            _audit("edit_file",meta,started,0,True)
            return {"ok":True,"dry_run":dry_run,"files":[row[3] for row in prepared],"written":written}
        except Exception as exc:
            _audit("edit_file",meta,started,1,False)
            return {"ok":False,"dry_run":dry_run,"error":str(exc),"files":[]}

    @mcp.tool()
    def search_files(query: str, path: str = ".", regex: bool = False, max_results: int = 100) -> dict[str,Any]:
        """Search workspace filenames and UTF-8 content. Regex uses ripgrep on safely opened bytes."""
        started = time.monotonic()
        if _disabled("file_read"):
            return _capability_error()
        meta = {"regex":regex,"max_results":max_results}
        matches = []
        try:
            allowed_roots = _file_request_roots()
            if not query or len(query) > 4096:
                raise ValueError("Require a nonempty bounded search query.")
            cap = max(1,min(max_results,500))
            target = _resolve_allowed_path(path,allowed_roots)
            rg = shutil.which("rg") if regex else None
            def regex_fallback(data, limit):
                request=json.dumps({"operation":"search","search":query,"text":data,"limit":limit})
                proc=subprocess.run([sys.executable,str(PROJECT_DIR/"scoped_edit_helper.py")],
                    input=request,capture_output=True,text=True,timeout=2,env=_child_env(),cwd=str(PROJECT_DIR))
                if proc.returncode:
                    raise ValueError("Invalid or timed-out Python regex.")
                obj=json.loads(proc.stdout)
                if not obj.get("ok"):
                    raise ValueError("Invalid Python regex.")
                return obj["matches"]
            if regex and rg:
                pre = subprocess.run([rg,"--no-config","--json","-e",query,"--","-"],
                    input=b"",capture_output=True,timeout=2,env=_child_env())
                if pre.returncode not in (0,1):
                    raise ValueError("Invalid ripgrep regex.")
            elif regex:
                regex_fallback("",1)
            pending=[target]; inspected=0; total=0; output=0; truncated=False
            while pending and len(matches)<cap:
                if time.monotonic()-started>10 or inspected>=5000 or total>50_000_000 or output>=max_output_bytes:
                    truncated=True
                    break
                current=pending.pop()
                inspected+=1
                try:
                    if current.is_dir():
                        with _open_directory(current,allowed_roots) as fd, os.scandir(fd) as entries:
                            for entry in entries:
                                if len(pending)>=5000:
                                    truncated=True
                                    break
                                if not _entry_allowed(current,entry.name,allowed_roots) or entry.is_symlink():
                                    continue
                                pending.append(current / entry.name)
                        continue
                    raw=b""
                    with _open_regular(current,allowed_roots) as (f, st):
                        if st.st_size > max_file_read_bytes:
                            truncated=True
                        else:
                            raw=f.read(max_file_read_bytes+1)
                    total+=len(raw)
                    if b"\x00" in raw:
                        raw=b""
                    try:
                        text=raw.decode("utf-8",errors="strict")
                    except UnicodeError:
                        text=""
                except (OSError, ValueError, PermissionError, UnicodeError):
                    continue
                if regex:
                    # One first record for filename, remaining records for content; no rg access to filesystem.
                    name=current.name.replace("\n"," ").replace("\r"," ")
                    payload=(name+"\n"+text).encode()
                    found=[]
                    if rg:
                        result=subprocess.run([rg,"--no-config","--json","-e",query,"--","-"],
                            input=payload,capture_output=True,timeout=2,env=_child_env())
                        if result.returncode not in (0,1):
                            continue
                        for line in result.stdout.splitlines():
                            event=json.loads(line)
                            if event.get("type")=="match":
                                d=event["data"]
                                if "text" in d["lines"]:
                                    n=d["line_number"]
                                    found.append(("name" if n==1 else "content",None if n==1 else n-1,d["lines"]["text"]))
                    else:
                        for n,line in regex_fallback(payload.decode(),cap):
                            found.append(("name" if n==1 else "content",None if n==1 else n-1,line))
                else:
                    found=[]
                    if query in current.name:
                        found.append(("name",None,current.name))
                    found.extend(("content",n,line) for n,line in enumerate(text.splitlines(),1) if query in line)
                for kind,n,line in found:
                    size=min(len(line.encode()),2000)+len(str(current).encode())
                    if len(matches)>=cap or output+size>max_output_bytes:
                        truncated=True
                        break
                    excerpt,_=_truncate_bytes(line.encode(),2000)
                    matches.append({"path":str(current),"kind":kind,"line_number":n,"line":excerpt.rstrip("\n")})
                    output+=size
            if pending or len(matches)>=cap:
                truncated=True
            _audit("search_files",meta,started,0,True)
            return {"ok":True,"matches":matches,"truncated":truncated,"files_inspected":inspected}
        except Exception as exc:
            _audit("search_files",meta,started,1,False)
            return {"ok":False,"error":str(exc),"matches":[]}

    @mcp.tool()
    def move_to_trash(path: str) -> dict[str,Any]:
        """Move a single regular workspace file to the user's Trash with no overwrite; no permanent delete."""
        started=time.monotonic()
        if _disabled("trash","file_write"):
            return _capability_error()
        try:
            allowed_roots = _file_request_roots()
            target=_writable_target(path,allowed_roots)
            try:
                trash_dir.mkdir(mode=0o700,parents=True,exist_ok=True)
                tf=os.open(trash_dir,os.O_RDONLY|os.O_DIRECTORY|os.O_NOFOLLOW)
            except PermissionError:
                if trash_dir == Path.home() / ".Trash":
                    _audit("move_to_trash",{},started,1,False)
                    return {"ok":False,"error":"macOS denied access to the system Trash for this background service. File was not moved. No alternate identity or permanent deletion attempted.",
                            "permission_denied":True,"destination_type":"macos_trash"}
                raise
            try:
                st=os.fstat(tf)
                if st.st_uid!=os.getuid() or stat.S_IMODE(st.st_mode)&0o077:
                    raise PermissionError("Unsafe Trash directory permissions.")
                with MUTATION_LOCK,_open_directory(target.parent,allowed_roots) as srcfd:
                    original=_checked_existing(srcfd,target.name)
                    destination=target.name
                    # Atomic no-clobber link+unlink, same volume only. If outside volume fail safely.
                    for _ in range(10):
                        try:
                            os.link(target.name,destination,src_dir_fd=srcfd,dst_dir_fd=tf,follow_symlinks=False)
                            break
                        except FileExistsError:
                            destination=target.stem+"-"+secrets.token_hex(5)+target.suffix
                    else:
                        raise FileExistsError("Could not select a unique Trash name.")
                    try:
                        linked=os.stat(destination,dir_fd=tf,follow_symlinks=False)
                        now=os.stat(target.name,dir_fd=srcfd,follow_symlinks=False)
                        if (linked.st_dev,linked.st_ino)!=(original.st_dev,original.st_ino) or (now.st_dev,now.st_ino)!=(original.st_dev,original.st_ino):
                            raise PermissionError("File changed during Trash move.")
                        os.unlink(target.name,dir_fd=srcfd)
                    except Exception:
                        # Undo only the link we just created; never delete source.
                        os.unlink(destination,dir_fd=tf)
                        raise
            finally:
                os.close(tf)
            _audit("move_to_trash",{},started,0,True)
            return {"ok":True,"path":str(target),"destination":str(trash_dir/destination)}
        except Exception as exc:
            _audit("move_to_trash",{},started,1,False)
            return {"ok":False,"error":str(exc)}

    @mcp.tool()
    def read_file(
        path: str, start_line: int | None = None, end_line: int | None = None
    ) -> dict[str, Any]:
        """Read a UTF-8 text file inside ALLOWED_ROOTS with optional 1-indexed line range."""
        started = time.monotonic()
        if _disabled("file_read"):
            return _capability_error()
        args_meta = {"path": path, "start_line": start_line, "end_line": end_line}
        try:
            allowed_roots = _file_request_roots()
            target = _resolve_allowed_path(path, allowed_roots)
            if not target.is_file():
                raise FileNotFoundError(f"File not found: {target}")
            with _open_regular(target, allowed_roots) as (f, st):
                size = st.st_size
                raw = f.read(max_file_read_bytes + 1)
            truncated = len(raw) > max_file_read_bytes
            text = raw[:max_file_read_bytes].decode("utf-8", errors="replace")

            if start_line is not None or end_line is not None:
                lines = text.splitlines(keepends=True)
                total_lines = len(lines)
                s = max(1, int(start_line)) if start_line is not None else 1
                e = min(total_lines, int(end_line)) if end_line is not None else total_lines
                if s > e and total_lines > 0:
                    raise ValueError(f"start_line ({s}) is greater than end_line ({e}).")
                selected = "".join(lines[s - 1 : e]) if total_lines > 0 else ""
                _audit("read_file", args_meta, started, 0, True)
                return {
                    "ok": True,
                    "path": str(target),
                    "start_line": s,
                    "end_line": e,
                    "total_lines": total_lines,
                    "size_bytes": size,
                    "truncated": truncated,
                    "content": selected,
                }

            _audit("read_file", args_meta, started, 0, True)
            return {
                "ok": True,
                "path": str(target),
                "size_bytes": size,
                "truncated": truncated,
                "content": text,
            }
        except Exception as exc:
            _audit("read_file", args_meta, started, 1, False, str(exc))
            return {"ok": False, "error": str(exc)}

    @mcp.tool()
    def write_file(path: str, content: str) -> dict[str, Any]:
        """Atomically write UTF-8 text content to a file inside ALLOWED_ROOTS."""
        started = time.monotonic()
        if _disabled("file_write"):
            return _capability_error()
        args_meta = {"path": path, "bytes": len(content.encode("utf-8"))}
        try:
            allowed_roots = _file_request_roots()
            target = _writable_target(path, allowed_roots)
            data = content.encode("utf-8")
            if len(data) > max_file_read_bytes:
                raise ValueError("Write exceeds configured file byte limit.")
            with MUTATION_LOCK:
                _atomic_write(target, allowed_roots, data)
            _audit("write_file", args_meta, started, 0, True)
            return {"ok": True, "path": str(target), "bytes_written": len(data)}
        except Exception as exc:
            _audit("write_file", args_meta, started, 1, False, str(exc))
            return {"ok": False, "error": str(exc)}

    @mcp.tool()
    def list_dir(path: str = ".") -> dict[str, Any]:
        """List directory contents inside ALLOWED_ROOTS (max 500 entries)."""
        started = time.monotonic()
        if _disabled("file_read"):
            return _capability_error()
        args_meta = {"path": path}
        try:
            allowed_roots = _file_request_roots()
            target = _resolve_allowed_path(path, allowed_roots)
            if not target.is_dir():
                raise NotADirectoryError(f"Directory not found: {target}")
            entries: list[dict[str, Any]] = []
            max_entries = 500
            truncated = False
            with _open_directory(target, allowed_roots) as dirfd, os.scandir(dirfd) as it:
                for idx, entry in enumerate(it):
                    if not _entry_allowed(target, entry.name, allowed_roots) or entry.is_symlink():
                        continue
                    if len(entries) >= max_entries:
                        truncated = True
                        break
                    try:
                        st = entry.stat(follow_symlinks=False)
                        entries.append(
                            {
                                "name": entry.name,
                                "type": (
                                    "symlink"
                                    if entry.is_symlink()
                                    else ("dir" if entry.is_dir() else "file")
                                ),
                                "size_bytes": st.st_size,
                                "mtime": datetime.fromtimestamp(
                                    st.st_mtime, tz=timezone.utc
                                ).isoformat(),
                            }
                        )
                    except OSError:
                        entries.append({"name": entry.name, "type": "unknown"})
            entries.sort(key=lambda x: (x["type"] != "dir", x["name"].lower()))
            _audit("list_dir", args_meta, started, 0, True)
            return {
                "ok": True,
                "path": str(target),
                "count": len(entries),
                "truncated": truncated,
                "entries": entries,
            }
        except Exception as exc:
            _audit("list_dir", args_meta, started, 1, False, str(exc))
            return {"ok": False, "error": str(exc)}

    def take_screenshot(display_id: int | None = None) -> dict[str, Any]:
        """Capture the macOS screen via screencapture and return resized JPEG base64."""
        started = time.monotonic()
        args_meta = {"display_id": display_id}
        if platform.system() != "Darwin":
            msg = "take_screenshot requires macOS (screencapture). Current OS: " + platform.system()
            _audit("take_screenshot", args_meta, started, 1, False, msg)
            return {"ok": False, "error": msg}

        if not shutil.which("screencapture"):
            msg = "screencapture binary not found on PATH."
            _audit("take_screenshot", args_meta, started, 1, False, msg)
            return {"ok": False, "error": msg}

        tmp_path: str | None = None
        try:
            fd, tmp_path = tempfile.mkstemp(prefix="gemini_shot_", suffix=".png")
            os.close(fd)
            cmd = ["screencapture", "-x", "-t", "png"]
            if display_id is not None:
                cmd.extend(["-D", str(int(display_id))])
            cmd.append(tmp_path)

            res = subprocess.run(cmd, capture_output=True, text=True, timeout=15)
            if res.returncode != 0 or not os.path.exists(tmp_path) or os.path.getsize(tmp_path) == 0:
                detail = (res.stderr or res.stdout or "").strip()
                msg = (
                    "Screenshot failed. Ensure macOS Screen Recording permission is granted "
                    f"in System Settings -> Privacy & Security -> Screen Recording. Detail: {detail}"
                )
                _audit("take_screenshot", args_meta, started, res.returncode or 1, False, msg)
                return {"ok": False, "error": msg}

            if Image is not None:
                with Image.open(tmp_path) as img:
                    img = img.convert("RGB")
                    max_width = 1600
                    if img.width > max_width:
                        ratio = max_width / img.width
                        img = img.resize(
                            (max_width, max(1, int(img.height * ratio))),
                            Image.Resampling.LANCZOS,
                        )
                    buf = io.BytesIO()
                    img.save(buf, format="JPEG", quality=78, optimize=True)
                    encoded = base64.b64encode(buf.getvalue()).decode("ascii")
                    width, height = img.size
                    mime = "image/jpeg"
            else:
                with open(tmp_path, "rb") as f:
                    raw = f.read()
                encoded = base64.b64encode(raw).decode("ascii")
                width, height = None, None
                mime = "image/png"

            _audit("take_screenshot", args_meta, started, 0, True)
            return {
                "ok": True,
                "mime_type": mime,
                "width": width,
                "height": height,
                "bytes_base64": len(encoded),
                "data_base64": encoded,
                "permission_note": "Requires macOS Screen Recording permission.",
            }
        except Exception as exc:
            _audit("take_screenshot", args_meta, started, 1, False, str(exc))
            return {"ok": False, "error": str(exc)}
        finally:
            if tmp_path and os.path.exists(tmp_path):
                try:
                    os.unlink(tmp_path)
                except OSError:
                    pass

    def _board_actor(ctx:Context) -> BoardPrincipal:
        try:
            request = ctx.request_context.request
            principal = request.scope.get("own_board_principal") if request is not None else None
        except (AttributeError,ValueError):
            principal = None
        if not isinstance(principal,BoardPrincipal):
            raise BoardError("denied","No authenticated board request identity.")
        return principal

    @mcp.tool()
    def board_list(ctx:Context) -> dict[str,Any]:
        """Read OWN's explicitly enabled cooperative task board. Lease expiry is time-derived; no file access is granted."""
        try:
            if board is None or host_identity is None: raise BoardError("storage","Board unavailable.")
            result=board.list(_board_actor(ctx))
            return {"ok":True,"identity":host_identity.get(),"board":result}
        except BoardError as exc:
            return {"ok":False,"code":exc.code,"error":exc.message}

    @mcp.tool()
    def board_manage(
        ctx:Context,
        action:Literal["create","update","claim","release","complete","handoff","block","comment"],
        expected_revision:int|None=None,
        task_id:str|None=None,
        title:str|None=None,
        detail:str|None=None,
        lease_seconds:int|None=None,
        note:str|None=None,
        nonce:str|None=None,
        text:str|None=None,
    ) -> dict[str,Any]:
        """Manage the invited cooperative board as the actual authenticated participant. Use board revision for create, task revision for other mutations; claim before work. Comment appends use task_id, text and a unique UUIDv4/32-hex nonce instead of a task revision. Leases coordinate participants, not enforce filesystem writes."""
        started=time.monotonic()
        request={"action":action}
        for key,value in (("expected_revision",expected_revision),("task_id",task_id),("title",title),("detail",detail),("lease_seconds",lease_seconds),("note",note),("nonce",nonce),("text",text)):
            if value is not None: request[key]=value
        try:
            if board is None or host_identity is None: raise BoardError("storage","Board unavailable.")
            actor=_board_actor(ctx)
            board.list(actor)
            host_identity.get()
            result=board.manage(actor,request)
            identity=host_identity.get()
            _audit("board_manage",{},started,0,True)
            return {"ok":True,"identity":identity,"board":result}
        except BoardError as exc:
            _audit("board_manage",{},started,1,False)
            return {"ok":False,"code":exc.code,"error":exc.message}

    @mcp.tool()
    def system_status() -> dict[str, Any]:
        """Return system resource metrics. Legacy/owner identity and local application fields are not available to new metadata-only client grants."""
        started = time.monotonic()
        if _disabled("commands"):
            return _capability_error()
        limited=_REQUEST_LIMITED_METADATA.get()
        info: dict[str, Any] = {
            "ok": True,
            "os": platform.system(),
            "os_release": platform.release(),
            "machine": platform.machine(),
        }
        if not limited:
            info.update(hostname=platform.node(),python=platform.python_version(),
                        agy_available=shutil.which(agy_bin) is not None)
        try:
            if psutil is not None:
                vm = psutil.virtual_memory()
                disk = psutil.disk_usage("/")
                boot = psutil.boot_time()
                info["cpu_percent"] = psutil.cpu_percent(interval=0.1)
                info["cpu_count"] = psutil.cpu_count(logical=True)
                info["memory"] = {
                    "total_gb": round(vm.total / (1024**3), 2),
                    "used_gb": round(vm.used / (1024**3), 2),
                    "percent": vm.percent,
                }
                info["disk_root"] = {
                    "total_gb": round(disk.total / (1024**3), 2),
                    "used_gb": round(disk.used / (1024**3), 2),
                    "free_gb": round(disk.free / (1024**3), 2),
                    "percent": disk.percent,
                }
                info["uptime_seconds"] = int(time.time() - boot)
            else:
                du = shutil.disk_usage("/")
                info["cpu_count"] = os.cpu_count()
                info["disk_root"] = {
                    "total_gb": round(du.total / (1024**3), 2),
                    "used_gb": round(du.used / (1024**3), 2),
                    "free_gb": round(du.free / (1024**3), 2),
                }

            if hasattr(os, "getloadavg"):
                info["load_avg"] = [round(x, 2) for x in os.getloadavg()]

            if not limited:
                if config["enable_gui"] and platform.system() == "Darwin" and shutil.which("osascript"):
                    try:
                        front = subprocess.run(
                            [
                                "osascript",
                                "-e",
                                'tell application "System Events" to get name of first application process whose frontmost is true',
                            ],
                            capture_output=True,
                            text=True,
                            timeout=5,
                        )
                        if front.returncode == 0:
                            info["frontmost_app"] = front.stdout.strip()
                    except Exception:
                        info["frontmost_app"] = None
                else:
                    info["frontmost_app"] = None

                # Broad file roots do not grant external git/config/pager/hooks execution.
                info["git"] = None

            _audit("system_status", {}, started, 0, True)
            return info
        except Exception as exc:
            _audit("system_status", {}, started, 1, False, str(exc))
            return {"ok": False, "error": "System metadata unavailable." if limited else str(exc)}

    if config["enable_gui"]:
        mcp.tool()(take_screenshot)
        @mcp.tool()
        def gui_click(x: int, y: int) -> dict[str, Any]:
            """Click screen coordinates (x, y). Enabled only when ENABLE_GUI=1."""
            started = time.monotonic()
            args_meta = {"x": int(x), "y": int(y)}
            if platform.system() != "Darwin":
                msg = "gui_click requires macOS."
                _audit("gui_click", args_meta, started, 1, False, msg)
                return {"ok": False, "error": msg}
            cliclick = shutil.which("cliclick")
            if not cliclick:
                msg = "cliclick not found. Install via: brew install cliclick"
                _audit("gui_click", args_meta, started, 1, False, msg)
                return {"ok": False, "error": msg}
            try:
                res = subprocess.run(
                    [cliclick, f"c:{int(x)},{int(y)}"],
                    capture_output=True,
                    text=True,
                    timeout=10,
                )
                ok = res.returncode == 0
                err = None if ok else (res.stderr or res.stdout or "cliclick failed").strip()
                _audit("gui_click", args_meta, started, res.returncode, ok, err)
                return {"ok": ok, "exit_code": res.returncode, "error": err}
            except Exception as exc:
                _audit("gui_click", args_meta, started, 1, False, str(exc))
                return {"ok": False, "error": str(exc)}

        @mcp.tool()
        def gui_type(text: str) -> dict[str, Any]:
            """Type text into frontmost macOS app. Enabled only when ENABLE_GUI=1."""
            started = time.monotonic()
            args_meta = {"chars": len(text)}
            if platform.system() != "Darwin":
                msg = "gui_type requires macOS."
                _audit("gui_type", args_meta, started, 1, False, msg)
                return {"ok": False, "error": msg}
            try:
                script = (
                    "on run argv\n"
                    '  tell application "System Events" to keystroke (item 1 of argv)\n'
                    "end run"
                )
                res = subprocess.run(
                    ["osascript", "-e", script, text],
                    capture_output=True,
                    text=True,
                    timeout=10,
                )
                ok = res.returncode == 0
                err = None if ok else (res.stderr or res.stdout or "osascript failed").strip()
                _audit("gui_type", args_meta, started, res.returncode, ok, err)
                return {"ok": ok, "exit_code": res.returncode, "error": err}
            except Exception as exc:
                _audit("gui_type", args_meta, started, 1, False, str(exc))
                return {"ok": False, "error": str(exc)}

        @mcp.tool()
        def open_app(name: str) -> dict[str, Any]:
            """Open a macOS application by name (`open -a`). Enabled only when ENABLE_GUI=1."""
            started = time.monotonic()
            args_meta = {"name": name}
            if not name.strip():
                _audit("open_app", args_meta, started, 2, False, "empty app name")
                return {"ok": False, "error": "Application name cannot be empty."}
            if platform.system() != "Darwin":
                msg = "open_app requires macOS."
                _audit("open_app", args_meta, started, 1, False, msg)
                return {"ok": False, "error": msg}
            try:
                res = subprocess.run(
                    ["open", "-a", name.strip()],
                    capture_output=True,
                    text=True,
                    timeout=10,
                )
                ok = res.returncode == 0
                err = None if ok else (res.stderr or res.stdout or "open failed").strip()
                _audit("open_app", args_meta, started, res.returncode, ok, err)
                return {"ok": ok, "exit_code": res.returncode, "error": err}
            except Exception as exc:
                _audit("open_app", args_meta, started, 1, False, str(exc))
                return {"ok": False, "error": str(exc)}

    return mcp


def build_app(config: dict[str, Any] | None = None) -> tuple[ASGIApp, dict[str, Any]]:
    """Build the authenticated ASGI app serving /mcp and built-in OAuth 2.1 endpoints."""
    cfg = config if config is not None else _build_config()
    state_parent = Path(cfg.get("oauth_state_path") or cfg["audit_log_path"]).parent
    host_identity = OWNHostIdentity(state_parent / "own_host_identity.json",cfg["auth_token"].encode("utf-8"))
    forbidden_roots=[PROJECT_DIR,*[Path.home()/name for name in (
        ".gemini-remote",".ssh",".config","Library",".gemini",".antigravity",".local",".aws",".gnupg",".Trash")]]
    checkout_verifier=LocalCheckoutVerifier(approved_roots=cfg["allowed_roots"],
        forbidden_roots=[*forbidden_roots,state_parent],host_identity=host_identity,
        installation_key=cfg["auth_token"].encode("utf-8"))
    board = OWNBoard(state_parent / "own_board.json",
                    forbidden=(cfg["auth_token"],cfg.get("oauth_owner_password",cfg["auth_token"])),
                    checkout_verifier=checkout_verifier)
    client_policy=OWNClientPolicy(state_parent / "own_client_policy.json",forbidden_roots=forbidden_roots)
    _legacy_alias(cfg) # reject malformed owner-local compatibility config before launch
    mcp = create_mcp_server(cfg,board,host_identity,client_policy)
    inner_app = mcp.streamable_http_app()
    oauth_store = OAuth21Store(
        owner_secret=cfg.get("oauth_owner_password", cfg["auth_token"]),
        static_mcp_token=cfg["auth_token"],
        state_path=cfg.get("oauth_state_path"),
        public_base_url=cfg.get("public_base_url", ""),
        allowed_redirect_uris=cfg.get("oauth_allowed_redirect_uris"),
        allow_native_loopback_callbacks=cfg.get("allow_native_loopback_callbacks", False),
        allow_device_authorization=cfg.get("allow_device_authorization",False) and cfg.get("oauth_enabled",True),
    )
    activity_path = Path(cfg.get("oauth_state_path") or cfg["audit_log_path"]).parent / "bridge_activity.json"
    try:
        activity = BridgeActivity(activity_path, cfg["auth_token"])
    except (ValueError,OSError):
        activity = None
    authed_app = BearerAndOAuthMiddleware(
        inner_app,
        oauth_store=oauth_store,
        oauth_enabled=cfg.get("oauth_enabled", True),
        healthz_public=cfg["healthz_public"],
        allowed_hosts=cfg["allowed_hosts"],
        public_base_url=cfg.get("public_base_url", ""),
        activity=activity,
        board=board,
        host_identity=host_identity,
        board_audit_path=Path(cfg["audit_log_path"]),
        client_policy=client_policy,
        policy_config=cfg,
    )
    return authed_app, cfg


def main() -> None:
    try:
        app, cfg = build_app()
    except ValueError as exc:
        print(f"[FATAL] {exc}", file=sys.stderr)
        sys.exit(1)

    if cfg["host"] not in {"127.0.0.1", "localhost", "::1"}:
        print(
            f"[WARN] Binding to non-loopback host {cfg['host']} is discouraged. "
            "Use 127.0.0.1 behind Tailscale Funnel or Cloudflare Tunnel.",
            file=sys.stderr,
        )

    import uvicorn

    print(
        f"gemini-mac-mcp listening on http://{cfg['host']}:{cfg['port']}/mcp "
        f"(oauth={'on' if cfg['oauth_enabled'] else 'off'}, "
        f"gui={'on' if cfg['enable_gui'] else 'off'}, "
        f"agy={cfg['agy_bin']})",
        flush=True,
    )
    uvicorn.run(
        app,
        host=cfg["host"],
        port=cfg["port"],
        log_level="info",
        access_log=False,
        proxy_headers=True,
        forwarded_allow_ips="127.0.0.1",
    )


if __name__ == "__main__":
    main()
