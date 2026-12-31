"""Owner-managed authorization for authenticated OAuth client aliases.

The caller derives principals from validated OAuth credentials. This module
never uses client names, reads credentials, executes tools, or grants resources
through the Board. Authorization roots must be propagated into the actual
scoped adapter; a successful decision alone is not an OS sandbox.
"""
from __future__ import annotations

import copy
import fcntl
import json
import math
import os
from pathlib import Path
import re
import secrets
import stat
import threading
import time
from contextlib import contextmanager
from dataclasses import dataclass
from typing import Any, Iterable

MAX_BYTES = 256 * 1024
MAX_CLIENTS = 64
MAX_ROOTS = 32
MAX_GRANT_SECONDS = 30 * 86400
MAX_GUI_SECONDS = 3600
ALIAS = re.compile(r"^[a-f0-9]{24}$")
OPAQUE_ID = re.compile(r"^[A-Za-z0-9_-]{1,128}$")
ROOT_CAPS = frozenset({"file_read", "file_write", "trash", "commands", "agy"})
CAPABILITIES = ROOT_CAPS | {"metadata", "browser", "native_gui"}
FILE_TOOLS = {
    "read_file": ("file_read",), "list_dir": ("file_read",),
    "search_files": ("file_read",), "write_file": ("file_write",),
    "edit_file": ("file_read", "file_write"), "move_to_trash": ("trash",),
}
# A command/code-mode call may internally perform every file operation; do not
# let it substitute one capability for another. Require actual enforcement too.
COMMAND_TOOLS = {"run_command", "batch_commands"}
AGY_TOOLS = {"agy_run", "agy_resume"}
LEGACY_GUI_TOOLS = {"take_screenshot", "gui_click", "gui_type", "open_app"}
NATIVE_TOOLS = {"native_observe", "native_plan"}
DISCOVERY = {"initialize", "ping", "tools/list", "notifications/initialized"}
BOARD_TOOLS = {"board_list", "board_manage"}


@dataclass(frozen=True)
class ClientPrincipal:
    """Construct only from validated host-owned OAuth/local authentication."""
    id: str
    owner: bool = False


@dataclass(frozen=True)
class PolicyDecision:
    allowed: bool
    code: str
    roots: tuple[Path, ...] = ()
    capabilities: tuple[str, ...] = ()


class PolicyError(Exception):
    def __init__(self, code: str):
        self.code = code
        super().__init__(code)


def _identifier(value: Any, pattern=ALIAS) -> bool:
    return isinstance(value, str) and bool(pattern.fullmatch(value))


def _time(value: Any) -> bool:
    try:
        return type(value) in (int, float) and math.isfinite(value) and value >= 0
    except OverflowError:
        return False


def _revision(value: Any) -> bool:
    return type(value) is int and 0 <= value <= 2**53 - 1


def _within(path: Path, root: Path) -> bool:
    # On case-insensitive macOS filesystems an apparent case difference must
    # never broaden authority. resolve() and the consuming no-follow adapter
    # recheck actual filesystem identity.
    return path == root or root in path.parents


def _canonical(raw: Any, *, existing: bool) -> Path:
    if not isinstance(raw, (str, Path)):
        raise PolicyError("invalid_root")
    text = str(raw)
    if not text or len(text.encode("utf-8")) > 4096 or any(ord(c) < 32 or ord(c) == 127 for c in text):
        raise PolicyError("invalid_root")
    path = Path(text)
    if not path.is_absolute() or str(path) != text or ".." in path.parts or path == Path("/"):
        raise PolicyError("invalid_root")
    if existing:
        try:
            if path.resolve(strict=True) != path or not path.is_dir():
                raise PolicyError("invalid_root")
        except (OSError, RuntimeError):
            raise PolicyError("invalid_root") from None
    return path


def _json_unique(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise PolicyError("invalid_storage")
        result[key] = value
    return result


class OWNClientPolicy:
    def __init__(self, path: Path, *, clock=time.time, forbidden_roots: Iterable[Path] = ()):
        self.path = Path(path)
        self._clock = clock
        self._lock = threading.RLock()
        # Always exclude state, its ancestors and descendants. The server also
        # passes its canonical private/root restrictions to the actual adapters.
        self._forbidden = tuple(p.resolve() for p in [self.path.parent, *map(Path, forbidden_roots)])

    @staticmethod
    def _owner(principal: ClientPrincipal) -> None:
        if not isinstance(principal, ClientPrincipal) or principal.id != "owner" or principal.owner is not True:
            raise PolicyError("denied")

    @staticmethod
    def _oauth(principal: ClientPrincipal) -> bool:
        return isinstance(principal, ClientPrincipal) and principal.owner is False and _identifier(principal.id)

    def _root(self, raw: Any, *, existing: bool) -> Path:
        path = _canonical(raw, existing=existing)
        if path == Path.home() or path in Path.home().parents:
            raise PolicyError("invalid_root")
        # Casefold only for denial, never for positive authority.
        folded = tuple(p.casefold() for p in path.parts)
        for private in self._forbidden:
            other = tuple(p.casefold() for p in private.parts)
            if folded[:len(other)] == other or other[:len(folded)] == folded:
                raise PolicyError("invalid_root")
        return path

    def _roots(self, values: Any, *, existing: bool) -> tuple[Path, ...]:
        if not isinstance(values, (tuple, list)) or not 1 <= len(values) <= MAX_ROOTS:
            raise PolicyError("invalid_root")
        result = tuple(self._root(v, existing=existing) for v in values)
        if len(set(result)) != len(result):
            raise PolicyError("invalid_root")
        return result

    @contextmanager
    def _locked(self):
        parent = self.path.parent
        lockfd = fd = -1
        with self._lock:
            try:
                if not parent.is_absolute() or parent.resolve() != parent:
                    raise PolicyError("invalid_storage")
                fd = os.open(parent, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
                info = os.fstat(fd)
                if info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) != 0o700:
                    raise PolicyError("invalid_storage")
                name = self.path.name + ".lock"
                lockfd = os.open(name, os.O_CREAT | os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600, dir_fd=fd)
                info = os.fstat(lockfd)
                if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_nlink != 1 or stat.S_IMODE(info.st_mode) != 0o600:
                    raise PolicyError("invalid_storage")
                deadline = time.monotonic() + 1
                while True:
                    try:
                        fcntl.flock(lockfd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                        break
                    except BlockingIOError:
                        if time.monotonic() >= deadline:
                            raise PolicyError("storage_busy")
                        time.sleep(0.01)
                yield fd
            except OSError:
                raise PolicyError("invalid_storage") from None
            finally:
                if lockfd >= 0:
                    os.close(lockfd)
                if fd >= 0:
                    os.close(fd)

    def _validate(self, state: Any) -> None:
        if (not isinstance(state, dict) or set(state) != {"version", "revision", "grants"}
                or type(state["version"]) is not int or state["version"] != 1 or not _revision(state["revision"])
                or not isinstance(state["grants"], dict) or len(state["grants"]) > MAX_CLIENTS):
            raise PolicyError("invalid_storage")
        try:
            for alias, grant in state["grants"].items():
                if (not _identifier(alias) or not isinstance(grant, dict)
                        or set(grant) != {"expires_at", "capabilities", "roots", "gui"}
                        or not _time(grant["expires_at"])
                        or not isinstance(grant["capabilities"], list)
                        or not grant["capabilities"]
                        or not all(isinstance(c, str) and c in CAPABILITIES for c in grant["capabilities"])
                        or len(set(grant["capabilities"])) != len(grant["capabilities"])
                        or not isinstance(grant["roots"], dict)
                        or set(grant["roots"]) != set(grant["capabilities"]) & ROOT_CAPS):
                    raise PolicyError("invalid_storage")
                for roots in grant["roots"].values():
                    self._roots(roots, existing=False)
                gui = grant["gui"]
                if gui is not None:
                    if ("native_gui" not in grant["capabilities"] or not isinstance(gui, dict)
                            or set(gui) != {"target_id", "session_id", "mode", "expires_at", "remaining"}
                            or not _identifier(gui["target_id"], OPAQUE_ID) or not _identifier(gui["session_id"], OPAQUE_ID)
                            or gui["mode"] not in {"once", "session"} or not _time(gui["expires_at"])
                            or gui["expires_at"] > grant["expires_at"]
                            or (gui["mode"] == "once" and (type(gui["remaining"]) is not int or gui["remaining"] not in {0, 1}))
                            or (gui["mode"] == "session" and gui["remaining"] is not None)):
                        raise PolicyError("invalid_storage")
                elif "native_gui" in grant["capabilities"]:
                    raise PolicyError("invalid_storage")
        except (KeyError, TypeError, ValueError, OverflowError, PolicyError):
            raise PolicyError("invalid_storage") from None

    def _read(self, dfd: int) -> dict[str, Any]:
        try:
            fd = os.open(self.path.name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=dfd)
        except FileNotFoundError:
            return {"version": 1, "revision": 0, "grants": {}}
        except OSError:
            raise PolicyError("invalid_storage") from None
        try:
            info = os.fstat(fd)
            if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_nlink != 1
                    or stat.S_IMODE(info.st_mode) != 0o600 or not 0 < info.st_size <= MAX_BYTES):
                raise PolicyError("invalid_storage")
            with os.fdopen(fd, "rb", closefd=False) as stream:
                raw = stream.read(MAX_BYTES + 1)
            if len(raw) > MAX_BYTES:
                raise PolicyError("invalid_storage")
            state = json.loads(raw, object_pairs_hook=_json_unique)
            self._validate(state)
            return state
        except (ValueError, UnicodeError, TypeError, RecursionError, OverflowError):
            raise PolicyError("invalid_storage") from None
        finally:
            os.close(fd)

    def _write(self, dfd: int, state: dict[str, Any]) -> None:
        self._validate(state)
        data = json.dumps(state, ensure_ascii=True, separators=(",", ":"), allow_nan=False).encode()
        if len(data) > MAX_BYTES:
            raise PolicyError("storage_budget")
        temp = ".own-policy-" + secrets.token_hex(12)
        try:
            try:
                old = os.stat(self.path.name, dir_fd=dfd, follow_symlinks=False)
                if not stat.S_ISREG(old.st_mode) or old.st_uid != os.getuid() or old.st_nlink != 1 or stat.S_IMODE(old.st_mode) != 0o600:
                    raise PolicyError("invalid_storage")
            except FileNotFoundError:
                pass
            fd = os.open(temp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=dfd)
            with os.fdopen(fd, "wb") as stream:
                os.fchmod(stream.fileno(), 0o600)
                stream.write(data)
                stream.flush()
                os.fsync(stream.fileno())
            os.replace(temp, self.path.name, src_dir_fd=dfd, dst_dir_fd=dfd)
            temp = ""
            os.fsync(dfd)
        except OSError:
            raise PolicyError("invalid_storage") from None
        finally:
            if temp:
                try:
                    os.unlink(temp, dir_fd=dfd)
                except OSError:
                    pass

    @staticmethod
    def _bump(state: dict[str, Any], expected: int) -> None:
        if not _revision(expected) or expected != state["revision"]:
            raise PolicyError("conflict")
        if expected == 2**53 - 1:
            raise PolicyError("storage_budget")
        state["revision"] += 1

    def snapshot(self, owner: ClientPrincipal) -> dict[str, Any]:
        self._owner(owner)
        with self._locked() as fd:
            return copy.deepcopy(self._read(fd))

    def set_grant(self, owner: ClientPrincipal, alias: str, capabilities: Iterable[str], roots: dict,
                  expires_at: float, expected_revision: int, *, eligible_aliases: set[str],
                  host_roots: list[Path], gui_grant: dict | None = None) -> dict[str, Any]:
        """One exact, owner-selected verified client alias; no name or wildcard."""
        self._owner(owner)
        if not _identifier(alias) or not isinstance(eligible_aliases, (set, frozenset)) or alias not in eligible_aliases:
            raise PolicyError("denied")
        now = self._clock()
        if not _time(now) or not _time(expires_at) or not now < expires_at <= now + MAX_GRANT_SECONDS:
            raise PolicyError("invalid_expiry")
        if not isinstance(capabilities, (list, tuple, set, frozenset)) or not capabilities:
            raise PolicyError("invalid_capability")
        if not all(isinstance(c, str) and c in CAPABILITIES for c in capabilities):
            raise PolicyError("invalid_capability")
        caps = set(capabilities)
        if not isinstance(roots, dict) or set(roots) != caps & ROOT_CAPS:
            raise PolicyError("invalid_root")
        host = self._roots(host_roots, existing=True) if roots else ()
        normalized = {}
        for cap, values in roots.items():
            selected = self._roots(values, existing=True)
            if not all(any(_within(root, allowed) for allowed in host) for root in selected):
                raise PolicyError("invalid_root")
            normalized[cap] = [str(v) for v in selected]
        gui = None
        if gui_grant is not None:
            if ("native_gui" not in caps or not isinstance(gui_grant, dict)
                    or set(gui_grant) != {"target_id", "session_id", "mode", "expires_at"}
                    or not _identifier(gui_grant["target_id"], OPAQUE_ID)
                    or not _identifier(gui_grant["session_id"], OPAQUE_ID)
                    or gui_grant["mode"] not in {"once", "session"}
                    or not _time(gui_grant["expires_at"])
                    or not now < gui_grant["expires_at"] <= min(expires_at, now + MAX_GUI_SECONDS)):
                raise PolicyError("invalid_gui")
            gui = dict(gui_grant, remaining=1 if gui_grant["mode"] == "once" else None)
        elif "native_gui" in caps:
            raise PolicyError("invalid_gui")
        with self._locked() as fd:
            state = self._read(fd)
            if alias not in state["grants"] and len(state["grants"]) >= MAX_CLIENTS:
                raise PolicyError("storage_budget")
            self._bump(state, expected_revision)
            state["grants"][alias] = {"expires_at": expires_at, "capabilities": sorted(caps),
                                      "roots": normalized, "gui": gui}
            self._write(fd, state)
            return copy.deepcopy(state)

    def revoke(self, owner: ClientPrincipal, alias: str, expected_revision: int) -> dict[str, Any]:
        self._owner(owner)
        if not _identifier(alias):
            raise PolicyError("denied")
        with self._locked() as fd:
            state = self._read(fd)
            self._bump(state, expected_revision)
            state["grants"].pop(alias, None)
            self._write(fd, state)
            return copy.deepcopy(state)

    @staticmethod
    def _intersect(left: Iterable[Path], right: Iterable[Path]) -> tuple[Path, ...]:
        narrowed = set()
        for a in left:
            for b in right:
                if _within(a, b):
                    narrowed.add(a)
                elif _within(b, a):
                    narrowed.add(b)
        # Remove redundant descendants without broadening beyond intersection.
        return tuple(sorted((p for p in narrowed if not any(p != q and _within(p, q) for q in narrowed)), key=str))

    def authorize(self, principal: ClientPrincipal, tool: str, host_capabilities: set[str],
                  host_roots: list[Path], *, board_membership_verified: bool = False,
                  scoped_executor_verified: bool = False, agy_session_verified: bool = False,
                  isolated_browser_verified: bool = False, gui_target_id: str | None = None,
                  gui_session_id: str | None = None, native_target_verified: bool = False,
                  consume_gui: bool = False) -> PolicyDecision:
        """Fail closed. All *_verified booleans come from host adapters, not MCP arguments."""
        if not self._oauth(principal):
            return PolicyDecision(False, "denied")
        if not isinstance(tool, str) or len(tool) > 128:
            return PolicyDecision(False, "unknown_tool")
        if tool in DISCOVERY:
            return PolicyDecision(True, "discovery")
        if tool in BOARD_TOOLS:
            return PolicyDecision(board_membership_verified is True, "board" if board_membership_verified is True else "denied")
        if tool in LEGACY_GUI_TOOLS or tool == "agy_conversations":
            return PolicyDecision(False, "unscoped_tool")
        if tool in FILE_TOOLS:
            needed = FILE_TOOLS[tool]
        elif tool in COMMAND_TOOLS:
            needed = ("commands", "file_read", "file_write", "trash")
            if scoped_executor_verified is not True:
                return PolicyDecision(False, "unverified_executor")
        elif tool in AGY_TOOLS:
            needed = ("agy", "commands", "file_read", "file_write", "trash")
            if scoped_executor_verified is not True or agy_session_verified is not True:
                return PolicyDecision(False, "unverified_executor")
        elif tool == "agy_usage":
            needed = ("agy",)
        elif tool == "system_status":
            needed = ("metadata",)
        elif tool == "run_isolated_browser":
            needed = ("browser",)
            if isolated_browser_verified is not True:
                return PolicyDecision(False, "unverified_browser")
        elif tool in NATIVE_TOOLS:
            needed = ("native_gui",)
            if native_target_verified is not True:
                return PolicyDecision(False, "unverified_target")
        else:
            return PolicyDecision(False, "unknown_tool")

        try:
            if not isinstance(host_capabilities, (set, frozenset)) or not set(needed) <= host_capabilities:
                return PolicyDecision(False, "host_disabled")
            now = self._clock()
            if not _time(now):
                return PolicyDecision(False, "invalid_clock")
            with self._locked() as fd:
                state = self._read(fd)
                grant = state["grants"].get(principal.id)
                if grant is None or grant["expires_at"] <= now:
                    return PolicyDecision(False, "no_active_grant")
                if not set(needed) <= set(grant["capabilities"]):
                    return PolicyDecision(False, "capability_denied")
                root_caps = set(needed) & ROOT_CAPS
                # agy_usage returns quota metadata, not a file/resource path.
                if tool == "agy_usage":
                    root_caps = set()
                roots = self._roots(host_roots, existing=True) if root_caps else ()
                for cap in root_caps:
                    roots = self._intersect(roots, self._roots(grant["roots"][cap], existing=True))
                if root_caps and not roots:
                    return PolicyDecision(False, "no_authorized_root")
                if tool in NATIVE_TOOLS:
                    gui = grant["gui"]
                    if (gui is None or gui["expires_at"] <= now or gui["target_id"] != gui_target_id
                            or gui["session_id"] != gui_session_id):
                        return PolicyDecision(False, "gui_lease_denied")
                    if gui["mode"] == "once":
                        if gui["remaining"] != 1:
                            return PolicyDecision(False, "gui_lease_consumed")
                        # Consume durably before dispatch. A crash or unknown result
                        # does not re-enable a one-shot mutation.
                        if consume_gui is not True:
                            return PolicyDecision(False, "gui_consume_required")
                        self._bump(state, state["revision"])
                        gui["remaining"] = 0
                        self._write(fd, state)
                return PolicyDecision(True, "allowed", roots, tuple(needed))
        except (PolicyError, OSError, ValueError, TypeError, OverflowError, RuntimeError):
            return PolicyDecision(False, "invalid_policy")
