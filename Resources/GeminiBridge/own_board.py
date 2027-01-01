"""Private cooperative task board; no file/command execution or access grants."""
from __future__ import annotations

import copy
import fcntl
import hashlib
import hmac
import json
import math
import os
import re
import secrets
import stat
import threading
import time
import uuid
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import own_project_registry as project_registry

MAX_BOARD_BYTES = 512 * 1024
MAX_TASKS = 100
MAX_INVITED_CLIENTS = 16
MAX_COMMENTS_PER_TASK = 32
MAX_BOARD_COMMENTS = 128
MAX_COMMENT_BYTES = 1200
MAX_DEPENDS_PER_TASK = 16
MAX_SESSIONS_PER_TASK = 16
STAGES = frozenset({"backlog", "in_progress", "review", "blocked", "done"})
PRIORITIES = frozenset({"low", "normal", "high", "urgent"})
SESSION_PROVIDERS = frozenset({"codex", "antigravity", "claude", "cloud", "owner"})
SESSION_STATES = frozenset({"running", "idle", "completed", "failed", "cancelled"})
VERIFY_STATUSES = frozenset({"unknown", "passed", "failed", "skipped"})
ALIAS_RE = re.compile(r"^[a-f0-9]{24}$")
TASK_RE = re.compile(r"^[a-f0-9]{32}$")
SESSION_EXT_RE = re.compile(r"^[A-Za-z0-9._:-]{1,128}$")
BRANCH_RE = re.compile(r"^[A-Za-z0-9._/@+-]{1,120}$")
CREDENTIAL_RE = re.compile(r"(?i)(?:\bbearer\s+\S+|\bauthorization\s*:|\b(?:password|token|secret|api[_ -]?key)\s*[:=]\s*\S+|\b(?:gma_|gmr_|gmc_|ghp_|sk-)[A-Za-z0-9_-]{16,}\b)")
PRIVATE_PATH_RE = re.compile(r"(?:^|[\s\"'])(?:~/(?:\.|Library/)|/(?:Users|home|private|etc|var|tmp|Library|Volumes)(?:/|\b))")


@dataclass(frozen=True)
class BoardPrincipal:
    id: str
    owner: bool
    forbidden: tuple[str, ...] = field(default=(), repr=False)


class BoardError(Exception):
    def __init__(self, code: str, message: str) -> None:
        self.code = code
        self.message = message
        super().__init__(message)


def _invalid(message: str = "Invalid board operation.") -> BoardError:
    return BoardError("invalid", message)


def _denied(message: str = "Board access is not enabled for this client.") -> BoardError:
    return BoardError("denied", message)


def _conflict() -> BoardError:
    return BoardError("conflict", "Board or task changed. Refresh and try again.")


def _storage() -> BoardError:
    return BoardError("storage", "Private board storage could not be verified.")


def _identity_storage() -> BoardError:
    return BoardError("storage", "Private host identity could not be verified.")


def _private_parent(path: Path, failure=_storage) -> int:
    parent = path.parent
    try:
        if not parent.is_absolute() or parent.resolve() != parent:
            raise failure()
        fd = os.open(parent, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    except (OSError, RuntimeError):
        raise failure() from None
    try:
        info = os.fstat(fd)
        if info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) != 0o700:
            raise failure()
        return fd
    except OSError:
        os.close(fd)
        raise failure() from None
    except BaseException:
        os.close(fd)
        raise


UUID4_RE = re.compile(r"^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$")
IDENTITY_SEAL_RE = re.compile(r"^[a-f0-9]{64}$")
MAX_IDENTITY_BYTES = 4096


class OWNHostIdentity:
    """One sealed logical device/board pair, independent of project labels.

    Authenticated callers see only the two random UUIDs. The local seal binds
    the stored identity to the installation credential, not to hardware or
    someone's account name. Running processes pin the file identity and refuse
    replacement/deletion rather than silently accepting changed routing IDs.
    """

    def __init__(self, path: Path, installation_key: bytes) -> None:
        self.path = Path(path)
        self._key = installation_key
        self._lock = threading.RLock()
        self._anchor: tuple[Any, ...] | None = None

    def _seal(self, device: str, board: str) -> str:
        if not isinstance(self._key,bytes) or not self._key:
            raise _identity_storage()
        return hmac.new(self._key,b"own-host-identity/1/" + device.encode("ascii") + b"/" + board.encode("ascii"),hashlib.sha256).hexdigest()

    @staticmethod
    def _lock_file(fd: int, mode: int) -> None:
        # A competing creator may have published the hard link but not yet
        # removed its temporary name. Wait briefly on the same inode, never
        # block indefinitely on an unrelated holder.
        deadline = time.monotonic() + 2.0
        while True:
            try:
                fcntl.flock(fd,mode | fcntl.LOCK_NB)
                return
            except BlockingIOError:
                if time.monotonic() >= deadline:
                    raise _identity_storage() from None
                time.sleep(0.01)
            except InterruptedError:
                if time.monotonic() >= deadline:
                    raise _identity_storage() from None
            except OSError:
                raise _identity_storage() from None

    @staticmethod
    def _fingerprint(info: os.stat_result) -> tuple[int,...]:
        return (info.st_dev,info.st_ino,info.st_size,info.st_mtime_ns,info.st_ctime_ns,
                info.st_uid,stat.S_IMODE(info.st_mode),info.st_nlink)

    @staticmethod
    def _pairs(pairs):
        result = {}
        for key,value in pairs:
            if key in result:
                raise ValueError("duplicate identity field")
            result[key] = value
        return result

    def _read(self, dfd: int) -> tuple[dict[str,Any],tuple[Any,...]] | None:
        try:
            fd = os.open(self.path.name,os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK,dir_fd=dfd)
        except FileNotFoundError:
            return None
        except OSError:
            raise _identity_storage() from None
        try:
            initial=os.fstat(fd)
            if not stat.S_ISREG(initial.st_mode) or initial.st_uid != os.getuid() or stat.S_IMODE(initial.st_mode) != 0o600:
                raise _identity_storage()
            self._lock_file(fd,fcntl.LOCK_SH)
            info=os.fstat(fd)
            if (not stat.S_ISREG(info.st_mode) or info.st_uid!=os.getuid() or stat.S_IMODE(info.st_mode)!=0o600
                    or info.st_nlink!=1 or not 0<info.st_size<=MAX_IDENTITY_BYTES):
                raise _identity_storage()
            with os.fdopen(fd,"rb",closefd=False) as f:
                raw=f.read(MAX_IDENTITY_BYTES+1)
            after=os.fstat(fd)
            at_path=os.stat(self.path.name,dir_fd=dfd,follow_symlinks=False)
            fingerprint=self._fingerprint(info)
            if (len(raw)>MAX_IDENTITY_BYTES or len(raw)!=info.st_size
                    or self._fingerprint(after)!=fingerprint or self._fingerprint(at_path)!=fingerprint):
                raise _identity_storage()
            data=json.loads(raw,object_pairs_hook=self._pairs)
            if (not isinstance(data,dict) or set(data)!={"version","device_id","board_id","seal"}
                    or type(data["version"]) is not int or data["version"]!=1
                    or not isinstance(data["device_id"],str) or not UUID4_RE.fullmatch(data["device_id"])
                    or not isinstance(data["board_id"],str) or not UUID4_RE.fullmatch(data["board_id"])
                    or data["device_id"]==data["board_id"]
                    or not isinstance(data["seal"],str) or not IDENTITY_SEAL_RE.fullmatch(data["seal"])
                    or not hmac.compare_digest(data["seal"],self._seal(data["device_id"],data["board_id"]))):
                raise _identity_storage()
            public={"version":1,"device_id":data["device_id"],"board_id":data["board_id"]}
            return public,(*fingerprint,hashlib.sha256(raw).digest())
        except (OSError,ValueError,UnicodeError,TypeError,KeyError,RecursionError):
            raise _identity_storage() from None
        finally:
            os.close(fd)

    def _create(self, dfd: int) -> None:
        device=str(uuid.uuid4())
        board=str(uuid.uuid4())
        while board==device:
            board=str(uuid.uuid4())
        data=json.dumps({"version":1,"device_id":device,"board_id":board,"seal":self._seal(device,board)},
                        separators=(",",":"),allow_nan=False).encode("ascii")
        temp=".own-host-identity-"+secrets.token_hex(12)
        fd=None
        try:
            fd=os.open(temp,os.O_WRONLY|os.O_CREAT|os.O_EXCL|os.O_NOFOLLOW,0o600,dir_fd=dfd)
            os.fchmod(fd,0o600)
            self._lock_file(fd,fcntl.LOCK_EX)
            with os.fdopen(fd,"wb",closefd=False) as f:
                f.write(data)
                f.flush()
                os.fsync(f.fileno())
            try:
                # Atomic publish without overwriting another creator's winner.
                # The exclusive inode lock remains held until its temporary
                # name is unlinked, so readers never accept a hard-linked file.
                os.link(temp,self.path.name,src_dir_fd=dfd,dst_dir_fd=dfd,follow_symlinks=False)
            except FileExistsError:
                pass
            os.unlink(temp,dir_fd=dfd)
            temp=""
            try:
                os.fsync(dfd)
            except OSError:
                pass
        except OSError:
            raise _identity_storage() from None
        finally:
            if temp:
                # Only remove our own temporary file if creation succeeded.
                if fd is not None:
                    try: os.unlink(temp,dir_fd=dfd)
                    except OSError: pass
            if fd is not None:
                os.close(fd)

    def get(self) -> dict[str,Any]:
        with self._lock:
            dfd=_private_parent(self.path,_identity_storage)
            try:
                result=self._read(dfd)
                if result is None:
                    if self._anchor is not None:
                        raise _identity_storage()
                    self._create(dfd)
                    result=self._read(dfd)
                if result is None:
                    raise _identity_storage()
                identity,anchor=result
                if self._anchor is not None and anchor!=self._anchor:
                    raise _identity_storage()
                self._anchor=anchor
                return identity
            finally:
                os.close(dfd)


def _integer(value: Any, *, minimum: int = 0, maximum: int = 2**53 - 1) -> bool:
    return type(value) is int and minimum <= value <= maximum


def _timestamp(value: Any) -> bool:
    return type(value) in (int, float) and math.isfinite(value) and value >= 0


def _actor(value: Any) -> bool:
    return isinstance(value, str) and (value == "owner" or bool(ALIAS_RE.fullmatch(value)))


def _target_provider(value: Any) -> bool:
    if not isinstance(value, str):
        return False
    if value in ("auto", "codex", "antigravity", "claude", "owner"):
        return True
    if value.startswith("cloud:"):
        return bool(ALIAS_RE.fullmatch(value[6:]))
    return False


def _derived_stage(task: dict[str, Any], now: float | None = None) -> str:
    explicit = task.get("stage")
    if isinstance(explicit, str) and explicit in STAGES:
        return explicit
    status = task.get("status")
    if status == "done":
        return "done"
    if status == "blocked":
        return "blocked"
    if status == "claimed":
        if now is None or _active(task, now):
            return "in_progress"
    if status == "todo" and task.get("handoff_note"):
        return "review"
    return "backlog"


def _has_dependency_cycle(tasks: list[dict[str, Any]]) -> bool:
    graph = {t["id"]: list(t.get("depends_on") or []) for t in tasks}
    state: dict[str, int] = {}  # 0=unvisited, 1=visiting, 2=done

    def dfs(node: str) -> bool:
        state[node] = 1
        for dep in graph.get(node, ()):
            if dep not in graph:
                continue
            st = state.get(dep, 0)
            if st == 1:
                return True
            if st == 0 and dfs(dep):
                return True
        state[node] = 2
        return False

    for tid in graph:
        if state.get(tid, 0) == 0 and dfs(tid):
            return True
    return False


def _comment_nonce(value: Any) -> bool:
    return isinstance(value,str) and bool(UUID4_RE.fullmatch(value) or TASK_RE.fullmatch(value))


def _text(value: Any, limit: int, forbidden: tuple[str, ...], *, required: bool = False) -> str:
    if not isinstance(value, str):
        raise _invalid("Task text must be plain text.")
    value = value.strip()
    try:
        size=len(value.encode("utf-8"))
    except UnicodeError:
        raise _invalid("Task text must be valid UTF-8.") from None
    if (required and not value) or size > limit:
        raise _invalid("Task text is empty or exceeds its size budget.")
    if any(ord(c) < 32 and c not in ("\n", "\t") or ord(c) == 127 for c in value):
        raise _invalid("Task text contains unsupported characters.")
    if (any(secret and secret in value for secret in forbidden)
            or CREDENTIAL_RE.search(value) or PRIVATE_PATH_RE.search(value)):
        raise _invalid("Board text cannot contain credentials or private absolute paths.")
    return value


def _active(task: dict[str, Any], now: float) -> bool:
    return task["status"] == "claimed" and task["lease_until"] is not None and task["lease_until"] > now


def _clear_claim(task: dict[str, Any]) -> None:
    task["claimed_by"] = None
    task["lease_until"] = None


def _initial() -> dict[str, Any]:
    return {
        "version": 2, "revision": 0, "updated_at": 0.0, "project_name": None,
        "enabled": False, "client_alias": None, "client_aliases": [], "tasks": [],
    }


def _members(board: dict[str, Any]) -> list[str]:
    if board["version"] == 1:
        alias = board["client_alias"]
        return [] if alias is None else [alias]
    return board["client_aliases"]


def _valid_members(value: Any) -> bool:
    return (isinstance(value,list) and len(value) <= MAX_INVITED_CLIENTS
            and all(isinstance(alias,str) and ALIAS_RE.fullmatch(alias) for alias in value)
            and len(value) == len(set(value)))


def _replace_members(board: dict[str, Any], members: list[str], enabled: bool, now: float) -> None:
    """Remove only affected claims/assignments; keep historical attribution."""
    removed = set(_members(board)) - set(members)
    for task in board["tasks"]:
        changed = False
        if task["assigned_to"] in removed:
            task["assigned_to"] = None
            changed = True
        if task["claimed_by"] in removed:
            task["status"] = "todo"
            _clear_claim(task)
            changed = True
        if changed:
            if task["revision"] >= 2**53 - 1:
                raise _storage()
            task["revision"] += 1
            task["updated_at"] = now
    board.update(version=2,enabled=enabled,client_aliases=list(members),
                 client_alias=members[0] if members else None)


class OWNBoard:
    """One board, one writer process, atomic snapshots; lease is cooperative."""
    def __init__(self, path: Path, *, forbidden: tuple[str, ...] = (), clock=time.time, checkout_verifier=None) -> None:
        self.path = Path(path)
        self._lock = threading.RLock()
        self._clock = clock
        self._forbidden = forbidden
        self._checkout_verifier = checkout_verifier

    def _parent(self) -> int:
        return _private_parent(self.path)

    def _read(self, dfd: int) -> dict[str, Any]:
        try:
            fd = os.open(self.path.name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=dfd)
        except FileNotFoundError:
            return _initial()
        except OSError:
            raise _storage() from None
        try:
            info = os.fstat(fd)
            if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_nlink != 1
                    or stat.S_IMODE(info.st_mode) != 0o600 or info.st_size > MAX_BOARD_BYTES):
                raise _storage()
            with os.fdopen(fd, "rb", closefd=False) as f:
                raw = f.read(MAX_BOARD_BYTES + 1)
            if len(raw) > MAX_BOARD_BYTES:
                raise _storage()
            data = json.loads(raw)
            self._validate(data)
            if data["version"] == 1:
                # Lazy migration: no data write or revision bump on a read.
                # The first changed owner/task mutation persists v2 atomically.
                members = _members(data)
                data["version"] = 2
                data["client_aliases"] = members
            # Optional v2 extension: normalize legacy tasks for consumers without
            # changing their revision, timestamp or on-disk bytes on a read.
            for task in data["tasks"]:
                task.setdefault("comments",[])
            return data
        except (OSError, ValueError, UnicodeError, TypeError, KeyError, OverflowError):
            raise _storage() from None
        except BoardError:
            raise _storage() from None
        finally:
            os.close(fd)

    def _validate(self, board: Any) -> None:
        if not isinstance(board,dict) or type(board.get("version")) is not int or board["version"] not in (1,2):
            raise _storage()
        keys = {"version", "revision", "updated_at", "project_name", "enabled", "client_alias", "tasks"}
        if board["version"] == 2:
            keys.add("client_aliases")
        # Optional v2 private registry. Never materialize absent registry on
        # a legacy read; old clients and unassociated tasks remain unchanged.
        if board["version"]==2 and "project_registry" in board:
            keys.add("project_registry")
            try:
                project_registry._validate(board["project_registry"])
            except (ValueError,TypeError,KeyError):
                raise _storage() from None
        if (set(board) != keys or not _integer(board["revision"]) or not _timestamp(board["updated_at"])
                or type(board["enabled"]) is not bool or not isinstance(board["tasks"], list)
                or len(board["tasks"]) > MAX_TASKS):
            raise _storage()
        project = board["project_name"]
        alias = board["client_alias"]
        if project is not None:
            if _text(project, 100, self._forbidden, required=True) != project:
                raise _storage()
        if alias is not None and (not isinstance(alias, str) or not ALIAS_RE.fullmatch(alias)):
            raise _storage()
        members = _members(board)
        if not _valid_members(members) or alias != (members[0] if members else None):
            raise _storage()
        if board["enabled"] and (project is None or not members):
            raise _storage()
        task_keys = {"id","revision","title","detail","status","created_at","updated_at","created_by",
                     "assigned_to","claimed_by","lease_until","handoff_note","completed_by","completed_at"}
        optional_task_keys = {"comments","stage","priority","target_provider","depends_on","sessions","artifacts"}
        session_keys = {"id","provider","external_session_id","branch","worktree_id","state","started_at","updated_at","summary"}
        artifact_keys = {"branch","diff_stat","changed_files","verify_status","summary"}
        seen = set()
        comment_ids=set()
        comment_count=0
        comment_keys={"id","author","created_at","text","nonce"}
        for t in board["tasks"]:
            if (not isinstance(t, dict) or not task_keys.issubset(t) or not set(t).issubset(task_keys | optional_task_keys)
                    or not isinstance(t["id"], str)
                    or not TASK_RE.fullmatch(t["id"]) or t["id"] in seen
                    or not _integer(t["revision"], minimum=1) or t["revision"] > board["revision"]
                    or t["status"] not in {"todo", "claimed", "blocked", "done"}
                    or not _timestamp(t["created_at"]) or not _timestamp(t["updated_at"])
                    or t["updated_at"] < t["created_at"] or not _actor(t["created_by"])):
                raise _storage()
            seen.add(t["id"])
            if "stage" in t and (not isinstance(t["stage"], str) or t["stage"] not in STAGES):
                raise _storage()
            if "priority" in t and (not isinstance(t["priority"], str) or t["priority"] not in PRIORITIES):
                raise _storage()
            if "target_provider" in t and not _target_provider(t["target_provider"]):
                raise _storage()
            if "depends_on" in t:
                deps = t["depends_on"]
                if (not isinstance(deps, list) or len(deps) > MAX_DEPENDS_PER_TASK
                        or len(deps) != len(set(deps))
                        or any(not isinstance(d, str) or not TASK_RE.fullmatch(d) or d == t["id"] for d in deps)):
                    raise _storage()
            if "sessions" in t:
                sessions = t["sessions"]
                if not isinstance(sessions, list) or len(sessions) > MAX_SESSIONS_PER_TASK:
                    raise _storage()
                sess_ids = set()
                for s in sessions:
                    if (not isinstance(s, dict) or set(s) != session_keys
                            or not isinstance(s["id"], str) or not TASK_RE.fullmatch(s["id"]) or s["id"] in sess_ids
                            or s["provider"] not in SESSION_PROVIDERS
                            or (s["external_session_id"] is not None and (not isinstance(s["external_session_id"], str) or not SESSION_EXT_RE.fullmatch(s["external_session_id"])))
                            or (s["branch"] is not None and (not isinstance(s["branch"], str) or not BRANCH_RE.fullmatch(s["branch"])))
                            or (s["worktree_id"] is not None and (not isinstance(s["worktree_id"], str) or not SESSION_EXT_RE.fullmatch(s["worktree_id"])))
                            or s["state"] not in SESSION_STATES
                            or not _timestamp(s["started_at"]) or not _timestamp(s["updated_at"])
                            or s["updated_at"] < s["started_at"]):
                        raise _storage()
                    if s["summary"] is not None and _text(s["summary"], 600, self._forbidden) != s["summary"]:
                        raise _storage()
                    sess_ids.add(s["id"])
            if "artifacts" in t and t["artifacts"] is not None:
                art = t["artifacts"]
                if (not isinstance(art, dict) or not set(art).issubset(artifact_keys)
                        or (art.get("branch") is not None and (not isinstance(art["branch"], str) or not BRANCH_RE.fullmatch(art["branch"])))
                        or (art.get("diff_stat") is not None and _text(art["diff_stat"], 240, self._forbidden) != art["diff_stat"])
                        or (art.get("verify_status") is not None and art["verify_status"] not in VERIFY_STATUSES)
                        or (art.get("summary") is not None and _text(art["summary"], 800, self._forbidden) != art["summary"])):
                    raise _storage()
                if "changed_files" in art and art["changed_files"] is not None:
                    cf = art["changed_files"]
                    if (not isinstance(cf, list) or len(cf) > 64
                            or any(not isinstance(p, str) or not p or len(p) > 240 or p.startswith("/") or ".." in p.split("/") or CREDENTIAL_RE.search(p) or PRIVATE_PATH_RE.search(p) for p in cf)):
                        raise _storage()
            if _text(t["title"], 160, self._forbidden, required=True) != t["title"]:
                raise _storage()
            if _text(t["detail"], 1200, self._forbidden) != t["detail"]:
                raise _storage()
            if t["handoff_note"] is not None and _text(t["handoff_note"], 1200, self._forbidden) != t["handoff_note"]:
                raise _storage()
            if t["assigned_to"] is not None and t["assigned_to"] not in ("owner", *members):
                raise _storage()
            if t["status"] == "claimed":
                if (not _actor(t["claimed_by"]) or t["claimed_by"] not in ("owner", *members)
                        or not _timestamp(t["lease_until"])):
                    raise _storage()
            elif t["claimed_by"] is not None or t["lease_until"] is not None:
                raise _storage()
            if t["status"] == "done":
                if not _actor(t["completed_by"]) or not _timestamp(t["completed_at"]):
                    raise _storage()
            elif t["completed_by"] is not None or t["completed_at"] is not None:
                raise _storage()
            comments=t.get("comments",[])
            if not isinstance(comments,list) or len(comments)>MAX_COMMENTS_PER_TASK:
                raise _storage()
            comment_count+=len(comments)
            if comment_count>MAX_BOARD_COMMENTS:
                raise _storage()
            nonces=set()
            for item in comments:
                if (not isinstance(item,dict) or set(item)!=comment_keys
                        or not isinstance(item["id"],str) or not TASK_RE.fullmatch(item["id"])
                        or item["id"] in comment_ids or not _actor(item["author"])
                        or not _timestamp(item["created_at"]) or not _comment_nonce(item["nonce"])
                        or (item["author"],item["nonce"]) in nonces):
                    raise _storage()
                if _text(item["text"],MAX_COMMENT_BYTES,self._forbidden,required=True)!=item["text"]:
                    raise _storage()
                comment_ids.add(item["id"])
                nonces.add((item["author"],item["nonce"]))

    def _write(self, dfd: int, board: dict[str, Any]) -> None:
        self._validate(board)
        data = json.dumps(board, ensure_ascii=False, separators=(",", ":"), allow_nan=False).encode("utf-8")
        if len(data) > MAX_BOARD_BYTES:
            raise _invalid("Board storage budget reached.")
        temp = ".own-board-" + secrets.token_hex(12)
        try:
            # Refuse a surprising replacement target even though rename itself
            # does not follow symlinks.
            try:
                old = os.stat(self.path.name, dir_fd=dfd, follow_symlinks=False)
                if (not stat.S_ISREG(old.st_mode) or old.st_uid != os.getuid()
                        or old.st_nlink != 1 or stat.S_IMODE(old.st_mode) != 0o600):
                    raise _storage()
            except FileNotFoundError:
                pass
            fd = os.open(temp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=dfd)
            with os.fdopen(fd, "wb") as f:
                os.fchmod(f.fileno(), 0o600)
                f.write(data)
                f.flush()
                os.fsync(f.fileno())
            os.replace(temp, self.path.name, src_dir_fd=dfd, dst_dir_fd=dfd)
            temp = ""
            try:
                os.fsync(dfd)
            except OSError:
                pass
        except OSError:
            raise _storage() from None
        finally:
            if temp:
                try: os.unlink(temp, dir_fd=dfd)
                except OSError: pass

    @staticmethod
    def _permission(board: dict[str, Any], principal: BoardPrincipal, *, owner_read: bool = False) -> None:
        if not _actor(principal.id) or principal.owner != (principal.id == "owner"):
            raise _denied()
        if principal.owner and (owner_read or board["project_name"] is not None):
            return
        if not board["enabled"] or principal.id not in _members(board):
            raise _denied()

    def _response(self, board: dict[str, Any], principal: BoardPrincipal) -> dict[str, Any]:
        # Time-derived expired leases appear available in the MCP/owner API
        # without mutating revision on a read. The persisted snapshot retains
        # the deadline so an offline UI can derive the same state.
        result = copy.deepcopy(board)
        # Board membership is not a project/file capability. No registry
        # content or association ID is disclosed to a remote participant.
        if not principal.owner:
            result.pop("project_registry",None)
        now = self._clock()
        forbidden = self._forbidden + principal.forbidden
        for t in result["tasks"]:
            if t["status"] == "claimed" and not _active(t, now):
                t["status"] = "todo"
                _clear_claim(t)
            # Recheck user text against currently authenticated credentials.
            # Never replace or expose suspicious persisted text in responses.
            for key, limit in (("title",160), ("detail",1200), ("handoff_note",1200)):
                if t[key] is not None:
                    _text(t[key], limit, forbidden, required=key == "title")
            for comment in t.get("comments",[]):
                _text(comment["text"],MAX_COMMENT_BYTES,forbidden,required=True)
            for s in t.get("sessions",[]):
                if s.get("summary") is not None:
                    _text(s["summary"],600,forbidden)
            if isinstance(t.get("artifacts"),dict):
                for akey, alim in (("diff_stat",240),("summary",800)):
                    if t["artifacts"].get(akey) is not None:
                        _text(t["artifacts"][akey],alim,forbidden)
            t["stage"] = _derived_stage(t, now)
            t.setdefault("priority", "normal")
            t.setdefault("target_provider", "auto")
            t.setdefault("depends_on", [])
            t.setdefault("sessions", [])
        if result["project_name"] is not None:
            _text(result["project_name"],100,forbidden,required=True)
        if "project_registry" in result:
            for p in result["project_registry"]["projects"].values():
                _text(p["name"],100,forbidden,required=True)
            for c in result["project_registry"]["checkouts"].values():
                if any(v and v in c["root"] for v in forbidden) or CREDENTIAL_RE.search(c["root"]):
                    raise _storage()
        return result

    def list(self, principal: BoardPrincipal) -> dict[str, Any]:
        with self._lock:
            dfd = self._parent()
            try:
                board = self._read(dfd)
                self._permission(board, principal, owner_read=True)
                return self._response(board, principal)
            finally:
                os.close(dfd)

    def _manage_project_registry(self, board, principal, request, now):
        # Only direct owner principal. This path does not use a caller's
        # device ID, "verified" field, cwd, remote URL, or proof text.
        if not principal.owner or principal.id!="owner":
            raise _denied()
        if self._checkout_verifier is None:
            raise _invalid("Local checkout verification unavailable.")
        action=request["action"]
        registry=board.get("project_registry",project_registry.initial_registry())
        if request.get("registry_revision")!=registry["revision"]:
            raise _conflict()
        kwargs={"expected_revision":registry["revision"]}
        task=None
        try:
            if action=="register_project":
                name=_text(request.get("name"),100,self._forbidden+principal.forbidden,required=True)
                updated=project_registry.register_project(registry,**kwargs,
                    project_id=request.get("project_id"),name=name)
            elif action=="register_checkout":
                root=request.get("root")
                if not isinstance(root,str) or any(v and v in root for v in self._forbidden+principal.forbidden) or CREDENTIAL_RE.search(root):
                    raise _invalid("Selected checkout identity could not be verified.")
                evidence=self._checkout_verifier(root)
                updated=project_registry.register_checkout(registry,**kwargs,
                    checkout_id=request.get("checkout_id"),project_id=request.get("project_id"),
                    evidence=evidence,now=self._clock())
            else:
                task=next((t for t in board["tasks"] if t["id"]==request.get("task_id")),None)
                if task is None:
                    raise _invalid("Task not found.")
                if request.get("task_revision")!=task["revision"]:
                    raise _conflict()
                # Even an expired persisted claim may still have a running
                # cooperative writer; owner must reconcile before relocation.
                if task["status"]=="claimed":
                    raise _conflict()
                cid=request.get("checkout_id")
                if action=="attach_checkout":
                    if not isinstance(cid,str) or cid not in registry["checkouts"]:
                        raise _invalid("Checkout not registered.")
                    evidence=self._checkout_verifier(registry["checkouts"][cid]["root"])
                    updated=project_registry.attach_task(registry,**kwargs,task_id=task["id"],
                        checkout_id=cid,board_task_ids={t["id"] for t in board["tasks"]},
                        evidence=evidence,now=self._clock())
                else:
                    updated=project_registry.unlink_task(registry,**kwargs,task_id=task["id"],checkout_id=cid)
        except project_registry.RegistryError as exc:
            if str(exc) in ("revision_conflict","task_already_linked","link_conflict","checkout_evidence_mismatch",
                            "checkout_id_conflict","project_id_conflict","duplicate_checkout_identity"):
                raise _conflict() from None
            raise _invalid("Project association is invalid or exceeds its limit.") from None
        except (ValueError,OSError,RuntimeError,TypeError,KeyError):
            raise _invalid("Selected checkout identity could not be verified.") from None
        if updated==registry:
            return False
        board["project_registry"]=updated
        if task is not None:
            if task["revision"]>=2**53-1:
                raise _storage()
            task["revision"]+=1
            task["updated_at"]=now
        return True

    def manage(self, principal: BoardPrincipal, request: Any,
               eligible_aliases: set[str] | None = None) -> dict[str, Any]:
        if not isinstance(request, dict):
            raise _invalid()
        action = request.get("action")
        fields = {
            "configure": {"action","expected_revision","project_name","enabled","client_alias","client_aliases"},
            "invite": {"action","expected_revision","client_alias"},
            "remove_invite": {"action","expected_revision","client_alias"},
            "create": {"action","expected_revision","title","detail","priority","target_provider","depends_on","stage"},
            "bulk_create": {"action","expected_revision","tasks","checkout_id","registry_revision"},
            "update": {"action","expected_revision","task_id","title","detail"},
            "set_meta": {"action","expected_revision","task_id","priority","target_provider","depends_on","artifacts","title","detail"},
            "move_stage": {"action","expected_revision","task_id","stage","note"},
            "approve": {"action","expected_revision","task_id","note"},
            "request_changes": {"action","expected_revision","task_id","nonce","text","target_provider"},
            "upsert_session": {"action","expected_revision","task_id","session_id","provider","external_session_id","branch","worktree_id","state","summary"},
            "assign": {"action","expected_revision","task_id","assignee"},
            "claim": {"action","expected_revision","task_id","lease_seconds"},
            "release": {"action","expected_revision","task_id","note"},
            "complete": {"action","expected_revision","task_id","note"},
            "handoff": {"action","expected_revision","task_id","note"},
            "block": {"action","expected_revision","task_id","note"},
            "reopen": {"action","expected_revision","task_id","note"},
            "comment": {"action","expected_revision","task_id","nonce","text"},
            "register_project": {"action","expected_revision","registry_revision","project_id","name"},
            "register_checkout": {"action","expected_revision","registry_revision","project_id","checkout_id","root"},
            "attach_checkout": {"action","expected_revision","registry_revision","task_id","task_revision","checkout_id"},
            "unlink_checkout": {"action","expected_revision","registry_revision","task_id","task_revision","checkout_id"},
        }
        if not isinstance(action, str) or action not in fields or set(request) - fields[action]:
            raise _invalid()
        expected = request.get("expected_revision")
        if action in {"comment", "upsert_session"}:
            # Comment and session telemetry appends deliberately don't conflict
            # with a task's independent lease/update revision.
            if expected is not None and not _integer(expected):
                raise _invalid("Invalid optional revision.")
        elif not _integer(expected):
            raise _invalid("An exact current revision is required.")
        project_actions={"register_project","register_checkout","attach_checkout","unlink_checkout"}
        if action in project_actions and (not _integer(request.get("registry_revision")) or
                (action in {"attach_checkout","unlink_checkout"} and not _integer(request.get("task_revision"),minimum=1))):
            raise _invalid("Exact registry and task revisions are required.")
        owner_only_actions = {"configure","invite","remove_invite","assign","reopen","bulk_create","move_stage","set_meta","approve","request_changes","upsert_session"} | project_actions
        if action in owner_only_actions and not principal.owner:
            raise _denied("Only the local owner can perform this board operation.")
        forbidden = self._forbidden + principal.forbidden
        with self._lock:
            dfd = self._parent()
            try:
                board = self._read(dfd)
                now = self._clock()
                self._permission(board, principal, owner_read=action in {"configure","invite","remove_invite"}|project_actions)
                # Don't copy/store actor-provided credentials as task metadata.
                self._response(board, principal)
                if action in {"configure","invite","remove_invite","create","bulk_create"}|project_actions and expected != board["revision"]:
                    raise _conflict()
                if board["revision"] >= 2**53 - 1:
                    raise _storage()
                if action in project_actions:
                    if not self._manage_project_registry(board,principal,request,now):
                        return self._response(board,principal)
                elif action == "configure":
                    if not isinstance(request.get("project_name"), str) or type(request.get("enabled")) is not bool:
                        raise _invalid("Project name and enabled flag are required.")
                    name = _text(request["project_name"],100,forbidden,required=True)
                    previous_members = _members(board)
                    enabled = request["enabled"]
                    if "client_aliases" in request:
                        members = request["client_aliases"]
                        if not _valid_members(members):
                            raise _invalid(f"Use distinct approved client aliases, at most {MAX_INVITED_CLIENTS}.")
                        if "client_alias" in request and request["client_alias"] != (members[0] if members else None):
                            raise _invalid("Legacy client alias does not match the participant list.")
                    elif "client_alias" in request:
                        if len(previous_members) > 1:
                            raise _invalid("Use the full participant list for a board with multiple clients.")
                        member = request["client_alias"]
                        members = [] if member is None else [member]
                        if not _valid_members(members):
                            raise _invalid("Select an explicitly approved OAuth client.")
                    else:
                        # Omitting the participant field must not silently revoke
                        # existing invitations. Explicit [] removes all.
                        members = previous_members
                    if enabled and not members:
                        raise _invalid("Sharing requires explicitly approved OAuth clients.")
                    required_eligible = set(members) if enabled else set(members)-set(previous_members)
                    if not required_eligible.issubset(eligible_aliases or set()):
                        raise _invalid("Select only explicitly approved OAuth clients.")
                    if board["tasks"] and board["project_name"] != name:
                        raise _invalid("This board already belongs to another project.")
                    if (name == board["project_name"] and members == previous_members
                            and enabled == board["enabled"]):
                        return self._response(board,principal)
                    _replace_members(board,members,enabled,now)
                    board["project_name"] = name
                elif action in {"invite","remove_invite"}:
                    if board["project_name"] is None:
                        raise _invalid("Configure the project first.")
                    alias = request.get("client_alias")
                    if not isinstance(alias,str) or not ALIAS_RE.fullmatch(alias):
                        raise _invalid("Select an explicitly approved OAuth client.")
                    members = list(_members(board))
                    if action == "invite":
                        if alias not in (eligible_aliases or set()):
                            raise _invalid("Select an explicitly approved OAuth client.")
                        if alias in members:
                            return self._response(board,principal)
                        if len(members) >= MAX_INVITED_CLIENTS:
                            raise _invalid("Board invitation limit reached.")
                        members.append(alias)
                    else:
                        if alias not in members:
                            return self._response(board,principal)
                        members.remove(alias)
                    # Invitation itself does not silently enable public sharing.
                    # Removing the final participant automatically makes it private.
                    _replace_members(board,members,board["enabled"] and bool(members),now)
                elif action == "create":
                    if len(board["tasks"]) >= MAX_TASKS:
                        raise _invalid("Board task limit reached.")
                    title = _text(request.get("title"),160,forbidden,required=True)
                    detail = _text(request.get("detail",""),1200,forbidden)
                    priority = request.get("priority", "normal")
                    if priority not in PRIORITIES:
                        raise _invalid("Invalid priority.")
                    target_provider = request.get("target_provider", "auto")
                    if not _target_provider(target_provider):
                        raise _invalid("Invalid target provider.")
                    stage = request.get("stage", "backlog")
                    if stage not in ("backlog", "in_progress", "review", "blocked"):
                        raise _invalid("Invalid initial stage.")
                    existing_ids = {t["id"] for t in board["tasks"]}
                    deps = request.get("depends_on", [])
                    if (not isinstance(deps, list) or len(deps) > MAX_DEPENDS_PER_TASK
                            or len(deps) != len(set(deps))
                            or any(not isinstance(d, str) or d not in existing_ids for d in deps)):
                        raise _invalid("Invalid task dependencies.")
                    new_task: dict[str, Any] = {
                        "id":secrets.token_hex(16),"revision":1,"title":title,"detail":detail,
                        "status":"blocked" if stage == "blocked" else "todo","created_at":now,"updated_at":now,"created_by":principal.id,
                        "assigned_to":None,"claimed_by":None,"lease_until":None,"handoff_note":None,
                        "completed_by":None,"completed_at":None,"comments":[],
                        "stage":stage,"priority":priority,"target_provider":target_provider,
                        "depends_on":list(deps),"sessions":[],
                    }
                    board["tasks"].append(new_task)
                elif action == "bulk_create":
                    items = request.get("tasks")
                    if not isinstance(items, list) or not (1 <= len(items) <= 16):
                        raise _invalid("Provide between 1 and 16 tasks.")
                    if len(board["tasks"]) + len(items) > MAX_TASKS:
                        raise _invalid("Board task limit reached.")
                    existing_ids = {t["id"] for t in board["tasks"]}
                    temp_to_real: dict[str, str] = {}
                    prepared: list[tuple[dict[str, Any], list[str]]] = []
                    for item in items:
                        if not isinstance(item, dict):
                            raise _invalid("Invalid task entry.")
                        tid = secrets.token_hex(16)
                        while tid in existing_ids:
                            tid = secrets.token_hex(16)
                        existing_ids.add(tid)
                        temp_id = item.get("temp_id")
                        if temp_id is not None:
                            if not isinstance(temp_id, str) or not temp_id or len(temp_id) > 64 or temp_id in temp_to_real:
                                raise _invalid("Invalid temp_id.")
                            temp_to_real[temp_id] = tid
                        title = _text(item.get("title"), 160, forbidden, required=True)
                        detail = _text(item.get("detail", ""), 1200, forbidden)
                        priority = item.get("priority", "normal")
                        if priority not in PRIORITIES:
                            raise _invalid("Invalid priority.")
                        target_provider = item.get("target_provider", "auto")
                        if not _target_provider(target_provider):
                            raise _invalid("Invalid target provider.")
                        raw_deps = item.get("depends_on", [])
                        if not isinstance(raw_deps, list) or len(raw_deps) > MAX_DEPENDS_PER_TASK:
                            raise _invalid("Invalid dependencies.")
                        prepared.append(({
                            "id": tid, "revision": 1, "title": title, "detail": detail,
                            "status": "todo", "created_at": now, "updated_at": now, "created_by": principal.id,
                            "assigned_to": None, "claimed_by": None, "lease_until": None, "handoff_note": None,
                            "completed_by": None, "completed_at": None, "comments": [],
                            "stage": "backlog", "priority": priority, "target_provider": target_provider,
                            "depends_on": [], "sessions": [],
                        }, raw_deps))
                    for task_obj, raw_deps in prepared:
                        resolved: list[str] = []
                        for d in raw_deps:
                            if not isinstance(d, str):
                                raise _invalid("Invalid dependency ID.")
                            target_id = temp_to_real.get(d, d)
                            if target_id == task_obj["id"] or target_id not in existing_ids:
                                raise _invalid("Unknown or self dependency.")
                            if target_id not in resolved:
                                resolved.append(target_id)
                        task_obj["depends_on"] = resolved
                        board["tasks"].append(task_obj)
                    if _has_dependency_cycle(board["tasks"]):
                        raise _invalid("Task dependencies cannot form a cycle.")
                    cid = request.get("checkout_id")
                    if cid is not None:
                        if self._checkout_verifier is None:
                            raise _invalid("Local checkout verification unavailable.")
                        registry = board.get("project_registry", project_registry.initial_registry())
                        if request.get("registry_revision") != registry["revision"]:
                            raise _conflict()
                        if not isinstance(cid, str) or cid not in registry["checkouts"]:
                            raise _invalid("Checkout not registered.")
                        try:
                            evidence = self._checkout_verifier(registry["checkouts"][cid]["root"])
                            all_ids = {t["id"] for t in board["tasks"]}
                            updated_reg = registry
                            for task_obj, _ in prepared:
                                updated_reg = project_registry.attach_task(
                                    updated_reg, expected_revision=updated_reg["revision"],
                                    task_id=task_obj["id"], checkout_id=cid,
                                    board_task_ids=all_ids, evidence=evidence, now=self._clock()
                                )
                            board["project_registry"] = updated_reg
                        except project_registry.RegistryError as exc:
                            raise _conflict() if str(exc) in ("revision_conflict", "checkout_evidence_mismatch") else _invalid("Checkout attach failed.") from None
                        except (ValueError, OSError, RuntimeError, TypeError, KeyError):
                            raise _invalid("Checkout verification failed.") from None
                elif action == "upsert_session":
                    tid = request.get("task_id")
                    if not isinstance(tid, str) or not TASK_RE.fullmatch(tid):
                        raise _invalid("Invalid task ID.")
                    task = next((t for t in board["tasks"] if t["id"] == tid), None)
                    if task is None:
                        raise _invalid("Task not found.")
                    provider = request.get("provider")
                    state = request.get("state")
                    if provider not in SESSION_PROVIDERS or state not in SESSION_STATES:
                        raise _invalid("Invalid session provider or state.")
                    ext_id = request.get("external_session_id")
                    if ext_id is not None and (not isinstance(ext_id, str) or not SESSION_EXT_RE.fullmatch(ext_id)):
                        raise _invalid("Invalid external session ID.")
                    branch = request.get("branch")
                    if branch is not None and (not isinstance(branch, str) or not BRANCH_RE.fullmatch(branch)):
                        raise _invalid("Invalid branch name.")
                    worktree_id = request.get("worktree_id")
                    if worktree_id is not None and (not isinstance(worktree_id, str) or not SESSION_EXT_RE.fullmatch(worktree_id)):
                        raise _invalid("Invalid worktree ID.")
                    summary = request.get("summary")
                    if summary is not None:
                        summary = _text(summary, 600, forbidden)
                    sessions = task.setdefault("sessions", [])
                    sid = request.get("session_id")
                    existing = None
                    if isinstance(sid, str) and TASK_RE.fullmatch(sid):
                        existing = next((s for s in sessions if s["id"] == sid), None)
                    if existing is None and ext_id is not None:
                        existing = next((s for s in sessions if s["provider"] == provider and s["external_session_id"] == ext_id), None)
                    if existing is not None:
                        existing["state"] = state
                        existing["updated_at"] = max(existing["started_at"], now)
                        if ext_id is not None:
                            existing["external_session_id"] = ext_id
                        if branch is not None:
                            existing["branch"] = branch
                        if worktree_id is not None:
                            existing["worktree_id"] = worktree_id
                        if summary is not None:
                            existing["summary"] = summary
                    else:
                        new_sid = sid if (isinstance(sid, str) and TASK_RE.fullmatch(sid)) else secrets.token_hex(16)
                        if len(sessions) >= MAX_SESSIONS_PER_TASK:
                            sessions.pop(0)
                        sessions.append({
                            "id": new_sid, "provider": provider, "external_session_id": ext_id,
                            "branch": branch, "worktree_id": worktree_id, "state": state,
                            "started_at": now, "updated_at": now, "summary": summary,
                        })
                elif action=="comment":
                    tid=request.get("task_id")
                    if not isinstance(tid,str) or not TASK_RE.fullmatch(tid):
                        raise _invalid("Invalid task ID.")
                    task=next((t for t in board["tasks"] if t["id"]==tid),None)
                    if task is None:
                        raise _invalid("Task not found.")
                    nonce=request.get("nonce")
                    if not _comment_nonce(nonce):
                        raise _invalid("An exact UUIDv4 or 32-hex comment nonce is required.")
                    text=_text(request.get("text"),MAX_COMMENT_BYTES,forbidden,required=True)
                    comments=task["comments"]
                    existing=next((c for c in comments if c["author"]==principal.id and c["nonce"]==nonce),None)
                    if existing is not None:
                        if existing["text"]!=text:
                            raise _conflict()
                        return self._response(board,principal)
                    if len(comments)>=MAX_COMMENTS_PER_TASK:
                        raise _invalid("Task comment limit reached.")
                    if sum(len(t["comments"]) for t in board["tasks"])>=MAX_BOARD_COMMENTS:
                        raise _invalid("Board comment limit reached.")
                    existing_ids={c["id"] for t in board["tasks"] for c in t["comments"]}
                    cid=secrets.token_hex(16)
                    while cid in existing_ids:
                        cid=secrets.token_hex(16)
                    comments.append({"id":cid,"author":principal.id,"created_at":now,"text":text,"nonce":nonce})
                    # Do not touch the task revision/update timestamp, status,
                    # assignment, lease or handoff. Only board revision advances.
                else:
                    tid = request.get("task_id")
                    if not isinstance(tid,str) or not TASK_RE.fullmatch(tid):
                        raise _invalid("Invalid task ID.")
                    task = next((t for t in board["tasks"] if t["id"] == tid),None)
                    if task is None:
                        raise _invalid("Task not found.")
                    if expected != task["revision"]:
                        raise _conflict()
                    original = copy.deepcopy(task)
                    active = _active(task, now)
                    holder = active and task["claimed_by"] == principal.id
                    if task["status"] == "claimed" and not active:
                        task["status"] = "todo"
                        _clear_claim(task)
                    if action == "assign":
                        if active or task["status"] == "done":
                            raise _conflict()
                        assignee = request.get("assignee")
                        if assignee is not None and (not _actor(assignee) or assignee not in ("owner",*_members(board))):
                            raise _invalid("Assign only to the owner or an invited client.")
                        task["assigned_to"] = assignee
                    elif action == "claim":
                        if task["status"] not in ("todo","claimed") or (active and not holder):
                            raise _conflict()
                        if task["assigned_to"] is not None and task["assigned_to"] != principal.id:
                            raise _denied("Task is assigned to the other participant.")
                        lease = request.get("lease_seconds",900)
                        if not _integer(lease,minimum=30,maximum=3600):
                            raise _invalid("Lease must be between 30 and 3600 seconds.")
                        task.update(status="claimed",stage="in_progress",claimed_by=principal.id,lease_until=now+lease)
                    elif action == "update":
                        if task["status"] == "done" or not (holder or (principal.owner and not active)):
                            raise _denied("Only the active holder or unclaimed-task owner can update.")
                        if "title" not in request and "detail" not in request:
                            raise _invalid("Nothing to update.")
                        if "title" in request:
                            task["title"]=_text(request["title"],160,forbidden,required=True)
                        if "detail" in request:
                            task["detail"]=_text(request["detail"],1200,forbidden)
                    elif action == "set_meta":
                        changed_any = False
                        if "title" in request:
                            task["title"] = _text(request["title"], 160, forbidden, required=True)
                            changed_any = True
                        if "detail" in request:
                            task["detail"] = _text(request["detail"], 1200, forbidden)
                            changed_any = True
                        if "priority" in request:
                            if request["priority"] not in PRIORITIES:
                                raise _invalid("Invalid priority.")
                            task["priority"] = request["priority"]
                            changed_any = True
                        if "target_provider" in request:
                            if not _target_provider(request["target_provider"]):
                                raise _invalid("Invalid target provider.")
                            task["target_provider"] = request["target_provider"]
                            changed_any = True
                        if "depends_on" in request:
                            deps = request["depends_on"]
                            valid_ids = {t["id"] for t in board["tasks"]}
                            if (not isinstance(deps, list) or len(deps) > MAX_DEPENDS_PER_TASK
                                    or len(deps) != len(set(deps))
                                    or any(not isinstance(d, str) or d not in valid_ids or d == task["id"] for d in deps)):
                                raise _invalid("Invalid task dependencies.")
                            task["depends_on"] = list(deps)
                            if _has_dependency_cycle(board["tasks"]):
                                raise _invalid("Task dependencies cannot form a cycle.")
                            changed_any = True
                        if "artifacts" in request:
                            art = request["artifacts"]
                            if art is None:
                                task.pop("artifacts", None)
                            elif isinstance(art, dict):
                                cleaned: dict[str, Any] = {}
                                if art.get("branch") is not None:
                                    if not isinstance(art["branch"], str) or not BRANCH_RE.fullmatch(art["branch"]):
                                        raise _invalid("Invalid artifact branch.")
                                    cleaned["branch"] = art["branch"]
                                if art.get("diff_stat") is not None:
                                    cleaned["diff_stat"] = _text(art["diff_stat"], 240, forbidden)
                                if art.get("verify_status") is not None:
                                    if art["verify_status"] not in VERIFY_STATUSES:
                                        raise _invalid("Invalid verify status.")
                                    cleaned["verify_status"] = art["verify_status"]
                                if art.get("summary") is not None:
                                    cleaned["summary"] = _text(art["summary"], 800, forbidden)
                                if art.get("changed_files") is not None:
                                    cf = art["changed_files"]
                                    if (not isinstance(cf, list) or len(cf) > 64
                                            or any(not isinstance(p, str) or not p or len(p) > 240 or p.startswith("/") or ".." in p.split("/") or CREDENTIAL_RE.search(p) or PRIVATE_PATH_RE.search(p) for p in cf)):
                                        raise _invalid("Invalid changed files.")
                                    cleaned["changed_files"] = list(cf)
                                task["artifacts"] = cleaned
                            else:
                                raise _invalid("Invalid artifacts.")
                            changed_any = True
                        if not changed_any:
                            raise _invalid("Nothing to update.")
                    elif action == "move_stage":
                        stage = request.get("stage")
                        if stage not in STAGES:
                            raise _invalid("Invalid target stage.")
                        if "note" in request and request["note"] is not None:
                            task["handoff_note"] = _text(request["note"], 1200, forbidden)
                        task["stage"] = stage
                        if stage == "done":
                            _clear_claim(task)
                            task.update(status="done", completed_by=principal.id, completed_at=now)
                        elif stage == "blocked":
                            _clear_claim(task)
                            task.update(status="blocked", completed_by=None, completed_at=None)
                        elif stage == "in_progress":
                            task.update(status="claimed", claimed_by=principal.id, lease_until=now + 1800,
                                        completed_by=None, completed_at=None)
                        elif stage == "review":
                            _clear_claim(task)
                            task.update(status="todo", completed_by=None, completed_at=None)
                            if not task.get("handoff_note"):
                                task["handoff_note"] = "Ready for owner review."
                        else:  # backlog
                            _clear_claim(task)
                            task.update(status="todo", completed_by=None, completed_at=None)
                            if "note" not in request:
                                task["handoff_note"] = None
                    elif action == "approve":
                        if "note" in request and request["note"] is not None:
                            task["handoff_note"] = _text(request["note"], 1200, forbidden)
                        _clear_claim(task)
                        task.update(status="done", stage="done", completed_by=principal.id, completed_at=now)
                    elif action == "request_changes":
                        nonce = request.get("nonce")
                        if not _comment_nonce(nonce):
                            raise _invalid("A valid UUIDv4 or 32-hex nonce is required.")
                        text = _text(request.get("text"), MAX_COMMENT_BYTES, forbidden, required=True)
                        comments = task.setdefault("comments", [])
                        existing_c = next((c for c in comments if c["author"] == principal.id and c["nonce"] == nonce), None)
                        if existing_c is None:
                            if len(comments) < MAX_COMMENTS_PER_TASK and sum(len(t.get("comments", [])) for t in board["tasks"]) < MAX_BOARD_COMMENTS:
                                existing_ids = {c["id"] for t in board["tasks"] for c in t.get("comments", [])}
                                cid = secrets.token_hex(16)
                                while cid in existing_ids:
                                    cid = secrets.token_hex(16)
                                comments.append({"id": cid, "author": principal.id, "created_at": now, "text": text, "nonce": nonce})
                        if "target_provider" in request and request["target_provider"] is not None:
                            if not _target_provider(request["target_provider"]):
                                raise _invalid("Invalid target provider.")
                            task["target_provider"] = request["target_provider"]
                        _clear_claim(task)
                        task.update(status="todo", stage="backlog", handoff_note=None, completed_by=None, completed_at=None)
                    elif action in {"release","complete","handoff","block"}:
                        owner_block = action == "block" and principal.owner and not active and task["status"] != "done"
                        if not holder and not owner_block:
                            raise _denied("An active claim is required.")
                        if action in {"handoff","block"} and "note" not in request:
                            raise _invalid("A handoff or blocker note is required.")
                        if "note" in request:
                            task["handoff_note"] = _text(request["note"],1200,forbidden,required=action in {"handoff","block"})
                        _clear_claim(task)
                        if action == "complete":
                            task.update(status="done",stage="done",completed_by=principal.id,completed_at=now)
                        elif action == "block":
                            task.update(status="blocked",stage="blocked")
                        else:
                            task["status"]="todo"
                            if action=="handoff":
                                task["stage"]="review"
                                task["assigned_to"]=None
                            else:
                                task["stage"]="backlog"
                    elif action == "reopen":
                        if task["status"] not in ("done","blocked"):
                            raise _conflict()
                        if "note" in request:
                            task["handoff_note"]=_text(request["note"],1200,forbidden)
                        task.update(status="todo",stage="backlog",completed_by=None,completed_at=None)
                        _clear_claim(task)
                    if action != "claim" and task == original:
                        return self._response(board,principal)
                    task["revision"] += 1
                    task["updated_at"] = now
                board["revision"] += 1
                board["updated_at"] = now
                result = self._response(board, principal)
                self._write(dfd,board)
                return result
            finally:
                os.close(dfd)
