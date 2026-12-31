"""Private, bounded metadata for PortsKiller's authenticated MCP request view.

This is telemetry only, never authorization. The caller must have validated the
bearer before observe(); no request arguments, payloads, IDs, paths, tokens or
response text are persisted. Client names are sanitized self-reported labels.
"""
from __future__ import annotations

import asyncio
import hashlib
import hmac
import json
import os
from pathlib import Path
import re
import secrets
import stat
import time
from typing import Any

MAX_CLIENTS = 64
MAX_ACTIVE = 64
MAX_RECENT = 100
# Parse only bounded request/response copies. Large payloads are still delivered.
MAX_REQUEST_COPY = 512 * 1024
MAX_RESPONSE_COPY = 256 * 1024
MAX_SNAPSHOT_BYTES = 256 * 1024
KNOWN_TOOLS = frozenset({
    "agy_run", "agy_resume", "agy_usage", "agy_conversations",
    "run_isolated_browser", "run_command", "batch_commands", "edit_file",
    "search_files", "move_to_trash", "read_file", "write_file", "list_dir",
    "take_screenshot", "system_status", "gui_click", "gui_type", "open_app",
    "board_list", "board_manage",
})


def _safe_name(value: Any, forbidden: tuple[str, ...] = ()) -> str:
    if not isinstance(value, str) or not 1 <= len(value) <= 120:
        return "Custom MCP client"
    label = " ".join(value.split())
    # DCR labels are caller supplied metadata, not trusted identity. Reject URL,
    # path, account, credential-like strings and long token-like words entirely.
    if (not label or len(label) > 60 or not all(c.isalnum() or c in " ._-()+" for c in label)
            or re.search(r"(?i)\b(?:password|secret|credential|bearer|token|api[ _-]?key)\b", label)
            or re.search(r"[A-Za-z0-9_-]{24,}", label)
            or any(item and item in label for item in forbidden)):
        return "Custom MCP client"
    return label


def _call_request(data: bytes | bytearray) -> tuple[str, Any] | None:
    try:
        item = json.loads(data)
    except (ValueError, UnicodeError, RecursionError):
        return None
    if not isinstance(item, dict) or item.get("jsonrpc") != "2.0" or item.get("method") != "tools/call":
        return None
    rid = item.get("id")
    if not isinstance(rid, (str, int)) or isinstance(rid, bool):
        return None
    params = item.get("params")
    name = params.get("name") if isinstance(params, dict) else None
    if not isinstance(name, str):
        return None
    return (name if name in KNOWN_TOOLS else "unknown_tool", rid)


def _rpc_outcome(item: Any, request_id: Any) -> str | None:
    if not isinstance(item, dict) or item.get("jsonrpc") != "2.0" or item.get("id") != request_id:
        return None
    if "error" in item:
        return "failure"
    result = item.get("result")
    if not isinstance(result, dict):
        return "unknown"
    if result.get("isError") is True:
        return "failure"
    structured = result.get("structuredContent")
    if isinstance(structured, dict) and type(structured.get("ok")) is bool:
        return "success" if structured["ok"] else "failure"
    # FastMCP may encode the Python dict in a content item instead.
    content = result.get("content")
    if isinstance(content, list):
        for block in content[:8]:
            if not isinstance(block, dict) or block.get("type") != "text":
                continue
            candidate = block.get("text")
            if not isinstance(candidate, str) or len(candidate) > MAX_RESPONSE_COPY:
                continue
            try:
                decoded = json.loads(candidate)
            except (ValueError, UnicodeError, RecursionError):
                continue
            if isinstance(decoded, dict) and type(decoded.get("ok")) is bool:
                return "success" if decoded["ok"] else "failure"
    return "unknown"


def _response_outcome(body: bytearray, request_id: Any, status: int | None, content_type: bytes, complete: bool) -> str:
    if status is not None and status >= 400:
        return "failure"
    if not complete:
        return "unknown"
    try:
        if b"text/event-stream" in content_type.lower():
            # SSE data lines form JSON-RPC messages. Bound copy above, and never
            # infer tool success from HTTP 200 or a progress notification.
            rows = body.splitlines()
            data: list[bytes] = []
            for line in rows + [b""]:
                if line.startswith(b"data:"):
                    data.append(bytes(line[5:]).lstrip(b" "))
                elif not line and data:
                    try:
                        item = json.loads(b"\n".join(data))
                    except (ValueError, UnicodeError, RecursionError):
                        data.clear()
                        continue
                    data.clear()
                    verdict = _rpc_outcome(item, request_id)
                    if verdict is not None:
                        return verdict
        else:
            return _rpc_outcome(json.loads(body), request_id) or "unknown"
    except (ValueError, UnicodeError, RecursionError):
        pass
    return "unknown"


def client_alias(static_key: bytes, namespace: bytes, value: bytes) -> str:
    """Opaque identity shared by activity and the owner-approved board."""
    return hmac.new(static_key, b"bridge-activity/1/" + namespace + b"/" + value, hashlib.sha256).hexdigest()[:24]


def authenticated_identity(store: Any, validated_token: bytes, static_key: bytes) -> tuple[str, str, str] | None:
    """Only accept an already authenticated request, never a declared client name."""
    if hmac.compare_digest(validated_token, static_key):
        return client_alias(static_key, b"local", b"static"), "Local client", "local"
    record = store.access_tokens.get(hashlib.sha256(validated_token).hexdigest())
    if not isinstance(record, dict) or not isinstance(record.get("client_id"), str):
        return None
    cid = record["client_id"]
    client = store.clients.get(cid)
    if not isinstance(client, dict) or not client.get("approved"):
        return None
    try:
        alias = client_alias(static_key, b"oauth", cid.encode("utf-8"))
        owner = getattr(store, "_owner_secret_bytes", b"")
        forbidden = (cid, validated_token.decode("utf-8"), static_key.decode("utf-8"),
                     owner.decode("utf-8") if isinstance(owner, bytes) else "")
    except UnicodeError:
        return None
    return alias, _safe_name(client.get("client_name"), forbidden), "oauth"


def eligible_oauth_clients(store: Any, static_key: bytes) -> list[dict[str, str]]:
    """Owner-only selection metadata: exact approved alias, self-reported name."""
    result = []
    for cid, client in store.clients.items():
        if (not isinstance(cid, str) or not isinstance(client, dict) or not client.get("approved")
                or not store._client_redirects_allowed(cid)):
            continue
        try:
            owner = getattr(store, "_owner_secret_bytes", b"")
            forbidden = (cid, static_key.decode("utf-8"), owner.decode("utf-8") if isinstance(owner, bytes) else "")
            result.append({"alias":client_alias(static_key,b"oauth",cid.encode("utf-8")),
                           "name":_safe_name(client.get("client_name"),forbidden)})
        except UnicodeError:
            continue
    return sorted(result,key=lambda v:v["alias"])[:64]


class BridgeActivity:
    """Observe authenticated requests and atomically publish a local-only snapshot."""

    def __init__(self, path: Path, static_mcp_token: str) -> None:
        self.path = Path(path)
        self._key = static_mcp_token.encode("utf-8")
        self._lock = asyncio.Lock()
        self._started = time.time()
        self._clients: dict[str, dict[str, Any]] = {}
        self._active: dict[str, dict[str, Any]] = {}
        self._recent: list[dict[str, Any]] = []
        self._last_write = 0.0
        # Previous process' in-flight requests are no longer current. Start with
        # empty state; historical audit remains separate and unchanged.
        self._write(self._snapshot())

    def _alias(self, namespace: bytes, value: bytes) -> str:
        return client_alias(self._key, namespace, value)

    def _identity(self, store: Any, validated_token: bytes) -> tuple[str, str, str] | None:
        return authenticated_identity(store, validated_token, self._key)

    def _snapshot(self) -> bytes:
        snapshot = {
            "version": 1,
            "server_started_at": self._started,
            "updated_at": time.time(),
            "clients": sorted(self._clients.values(), key=lambda c: c["last_seen"], reverse=True),
            "active": sorted(self._active.values(), key=lambda c: c["started_at"], reverse=True),
            "recent": self._recent,
        }
        data = json.dumps(snapshot, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
        if len(data) > MAX_SNAPSHOT_BYTES:
            raise ValueError("activity snapshot exceeded budget")
        return data

    def _write(self, data: bytes) -> None:
        # No symlink following, owner-only state dir/file, atomic replace and no
        # retained backup. Never report path or payload in diagnostics.
        parent = self.path.parent
        dfd = None
        temp = None
        try:
            parent.mkdir(parents=True, exist_ok=True, mode=0o700)
            dfd = os.open(parent, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
            info = os.fstat(dfd)
            if info.st_uid != os.getuid() or info.st_mode & 0o077:
                return
            try:
                old = os.stat(self.path.name, dir_fd=dfd, follow_symlinks=False)
                if not stat.S_ISREG(old.st_mode) or old.st_uid != os.getuid() or old.st_mode & 0o077 or old.st_nlink != 1:
                    return
            except FileNotFoundError:
                pass
            temp = ".activity-" + secrets.token_hex(12)
            fd = os.open(temp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=dfd)
            with os.fdopen(fd, "wb") as f:
                os.fchmod(f.fileno(), 0o600)
                f.write(data)
                f.flush()
                os.fsync(f.fileno())
            os.replace(temp, self.path.name, src_dir_fd=dfd, dst_dir_fd=dfd)
            temp = None
        except OSError:
            # Monitoring can fail silently without making auth or MCP fail.
            pass
        finally:
            if dfd is not None:
                if temp is not None:
                    try:
                        os.unlink(temp, dir_fd=dfd)
                    except OSError:
                        pass
                os.close(dfd)

    async def _flush(self) -> None:
        write = asyncio.create_task(asyncio.to_thread(self._write, self._snapshot()))
        try:
            await asyncio.shield(write)
        except asyncio.CancelledError:
            # The thread may still be replacing the snapshot; finish it before
            # releasing the serialization lock and writing a newer state.
            await write
            raise
        self._last_write = time.monotonic()

    def _touch_locked(self, identity: tuple[str, str, str]) -> bool:
        cid, name, kind = identity
        if cid not in self._clients and len(self._clients) >= MAX_CLIENTS:
            busy = {event["client_id"] for event in self._active.values()}
            idle = [c for c in self._clients.values() if c["id"] not in busy]
            if not idle:
                return False
            expired = min(idle, key=lambda c: c["last_seen"])["id"]
            del self._clients[expired]
            self._recent = [r for r in self._recent if r["client_id"] != expired]
        self._clients[cid] = {"id": cid, "name": name, "kind": kind, "last_seen": time.time()}
        return True

    async def _touch(self, identity: tuple[str, str, str]) -> None:
        async with self._lock:
            new = identity[0] not in self._clients
            if self._touch_locked(identity) and (new or time.monotonic() - self._last_write >= 1):
                await self._flush()

    async def _begin(self, identity: tuple[str, str, str], tool: str) -> tuple[str, float] | None:
        async with self._lock:
            if len(self._active) >= MAX_ACTIVE or not self._touch_locked(identity):
                return None
            aid = secrets.token_hex(12)
            self._active[aid] = {"id": aid, "client_id": identity[0], "tool": tool, "started_at": time.time()}
            started = time.monotonic()
            try:
                await self._flush()
            except asyncio.CancelledError:
                self._active.pop(aid, None)
                await self._flush()
                raise
            return aid, started

    async def _finish(self, identity: tuple[str, str, str], activity_id: str, started: float, outcome: str) -> None:
        async with self._lock:
            event = self._active.pop(activity_id, None)
            if event is None:
                return
            self._touch_locked(identity)
            self._recent.insert(0, {**event, "finished_at": time.time(),
                                    "duration_ms": max(0, round((time.monotonic() - started) * 1000)),
                                    "outcome": outcome})
            self._recent = self._recent[:MAX_RECENT]
            await self._flush()

    async def observe(self, app, scope, receive, send, oauth_store, provided: bytes) -> None:
        """Run the actual ASGI app once; observe a bounded copy, not arguments."""
        identity = self._identity(oauth_store, provided)
        if identity is None or scope.get("type") != "http" or scope.get("path") != "/mcp":
            await app(scope, receive, send)
            return
        await self._touch(identity)
        if scope.get("method") != "POST":
            await app(scope, receive, send)
            return
        request = bytearray()
        response = bytearray()
        request_oversize = False
        response_oversize = False
        request_done = False
        response_done = False
        activity: tuple[str, float] | None = None
        request_id: Any = None
        status = None
        content_type = b""

        async def observe_receive():
            nonlocal request_oversize, request_done, activity, request_id
            message = await receive()
            if message.get("type") == "http.request" and not request_done:
                chunk = message.get("body", b"")
                if len(request) + len(chunk) > MAX_REQUEST_COPY:
                    request_oversize = True
                    request.clear()
                elif not request_oversize:
                    request.extend(chunk)
                if not message.get("more_body", False):
                    request_done = True
                    parsed = None if request_oversize else _call_request(request)
                    request.clear()
                    if parsed is not None:
                        tool, request_id = parsed
                        activity = await self._begin(identity, tool)
            return message

        async def observe_send(message):
            nonlocal status, content_type, response_oversize, response_done
            if activity is not None:
                if message.get("type") == "http.response.start":
                    status = message.get("status")
                    content_type = next((v for k, v in message.get("headers", []) if k.lower() == b"content-type"), b"")
                elif message.get("type") == "http.response.body":
                    chunk = message.get("body", b"")
                    if len(response) + len(chunk) > MAX_RESPONSE_COPY:
                        response_oversize = True
                        response.clear()
                    elif not response_oversize:
                        response.extend(chunk)
                    if not message.get("more_body", False):
                        response_done = True
            await send(message)

        try:
            await app(scope, observe_receive, observe_send)
        finally:
            if activity is not None:
                aid, started = activity
                verdict = _response_outcome(response, request_id, status, content_type,
                                            response_done and not response_oversize)
                request.clear()
                response.clear()
                # Preserve an unknown outcome and remove the in-flight entry if
                # the HTTP request is cancelled/disconnected; actual tool side
                # effects are not inferred from a dropped response.
                await asyncio.shield(self._finish(identity, aid, started, verdict))
