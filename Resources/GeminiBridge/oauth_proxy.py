#!/usr/bin/env python3
"""Minimal standards-compliant OAuth 2.1 Authorization Server for Gemini Custom MCP.

Supports:
- RFC 9728 Protected Resource Metadata (/.well-known/oauth-protected-resource)
- RFC 8414 Authorization Server Metadata (/.well-known/oauth-authorization-server)
- RFC 7591 Dynamic Client Registration (POST /register)
- Authorization Code Flow with mandatory PKCE S256 (GET/POST /authorize, POST /token)
- Refresh tokens & SHA-256 hashed token storage (never persists raw bearer tokens)
"""

from __future__ import annotations

import base64
import hashlib
import hmac
import html
import json
import ipaddress
import os
import re
import logging
import tempfile
from collections import deque
import secrets
import time
from pathlib import Path
from typing import Any
from urllib.parse import parse_qsl, urlencode, urlparse, urlunparse

from starlette.datastructures import Headers
from starlette.requests import Request
from starlette.responses import HTMLResponse, JSONResponse, RedirectResponse, Response

ACCESS_TOKEN_TTL = 3600  # 1 hour
REFRESH_TOKEN_TTL = 60 * 60 * 24 * 30  # 30 days
AUTH_CODE_TTL = 300  # 5 minutes
MAX_BODY = 16384
MAX_CLIENTS = 128
MAX_PENDING = 256
PKCE_CHALLENGE = re.compile(r"^[A-Za-z0-9_-]{43}$")
PKCE_VERIFIER = re.compile(r"^[A-Za-z0-9._~-]{43,128}$")
SECURITY_HEADERS = {
    "Cache-Control": "no-store",
    "Pragma": "no-cache",
    "Referrer-Policy": "same-origin",
    "X-Content-Type-Options": "nosniff",
    "X-Frame-Options": "DENY",
    "Content-Security-Policy": "default-src 'none'; style-src 'unsafe-inline'; form-action 'self' https://oauth-redirect.googleusercontent.com https://oauth-redirect-sandbox.googleusercontent.com https://oauth-redirect-test.googleusercontent.com; frame-ancestors 'none'; base-uri 'none'",
}


def _sha256_hex(value: str) -> str:
    return hashlib.sha256(value.encode("utf-8")).hexdigest()


def _pkce_s256(verifier: str) -> str:
    digest = hashlib.sha256(verifier.encode("ascii")).digest()
    return base64.urlsafe_b64encode(digest).rstrip(b"=").decode("ascii")


def _append_query_params(url: str, params: dict[str, str]) -> str:
    # Preserve exact pre-registered query bytes; OAuth response parameters are appended.
    return url + ("&" if urlparse(url).query else "?") + urlencode(params)


def _is_valid_redirect_uri(uri: str) -> bool:
    if not isinstance(uri, str) or not 1 <= len(uri) <= 2048:
        return False
    try:
        if not uri.isascii() or any(c.isspace() or ord(c) < 32 or ord(c) == 127 for c in uri):
            return False
        if (any(c in uri for c in ("\\", "*", "#")) or re.search(r"%(?![0-9A-Fa-f]{2})", uri)
                or re.search(r"%(?:0[0-9A-Fa-f]|1[0-9A-Fa-f]|7[fF]|5[cC])", uri)):
            return False
        parsed = urlparse(uri)
        host = parsed.hostname
        port = parsed.port
        if not host or not parsed.netloc or parsed.username is not None or parsed.password is not None:
            return False
        if "%" in parsed.netloc or parsed.netloc.endswith(":") or (port is not None and not 1 <= port <= 65535):
            return False
        if (not parsed.path.startswith("/") or parsed.path.startswith("//")
                or "%2f" in parsed.path.lower()
                or any(segment in {".", ".."} for segment in parsed.path.lower().replace("%2e", ".").split("/"))):
            return False
        try:
            ipaddress.ip_address(host)
        except ValueError:
            if len(host) > 253 or not all(
                re.fullmatch(r"[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?", label)
                for label in host.split(".")
            ):
                return False
        # No pre-existing OAuth response parameter, no ambiguous duplicate keys.
        query_keys = [k for k, _ in parse_qsl(parsed.query, keep_blank_values=True)]
        if len(query_keys) != len(set(query_keys)) or set(query_keys) & {"code", "state", "error", "error_description", "error_uri"}:
            return False
        if uri.endswith("?"):
            return False
        if parsed.scheme == "https":
            return True
        return parsed.scheme == "http" and host in {"127.0.0.1", "localhost", "::1"} and port is not None
    except (ValueError, UnicodeError):
        return False


def _native_loopback_callback(uri: str) -> bool:
    # Native Codex uses /callback (issuer-bound) or a 12-character
    # URL-safe ID (first nine SHA-256 bytes of the MCP server URL).
    # Explicit port, literal IPv4 loopback, exact unencoded path only.
    return _is_valid_redirect_uri(uri) and bool(re.fullmatch(
        r"http://127[.]0[.]0[.]1:[1-9][0-9]{0,4}/callback(?:/[A-Za-z0-9_-]{12})?", uri
    ))


def _authorization_headers(redirect: str) -> dict[str, str]:
    # A browser may enforce form-action across the owner's POST->303.
    # Permit only the previously validated transaction's exact origin.
    # Never include callback IDs, raw query data, or arbitrary origins.
    if not _is_valid_redirect_uri(redirect):
        return SECURITY_HEADERS
    parsed = urlparse(redirect)
    origin = f"{parsed.scheme}://{parsed.netloc}"
    return {**SECURITY_HEADERS, "Content-Security-Policy":
            SECURITY_HEADERS["Content-Security-Policy"].replace(
                "form-action 'self'", f"form-action 'self' {origin}", 1)}


class OAuth21Store:
    """Single-owner OAuth 2.1 state store (clients, auth codes, hashed tokens)."""

    def __init__(
        self,
        owner_secret: str,
        static_mcp_token: str,
        state_path: Path | None = None,
        public_base_url: str = "",
        allowed_redirect_uris: list[str] | None = None,
        allow_native_loopback_callbacks: bool = False,
    ) -> None:
        self._owner_secret_bytes = owner_secret.encode("utf-8")
        self._static_token_bytes = static_mcp_token.encode("utf-8")
        self._state_path = state_path
        self._public_base_url = public_base_url.rstrip("/")
        self._redirect_allowlist = set(allowed_redirect_uris if allowed_redirect_uris is not None else (
            uri.strip() for uri in os.getenv("OAUTH_ALLOWED_REDIRECT_URIS", "").split(",") if uri.strip()
        ))
        if any(not _is_valid_redirect_uri(uri) for uri in self._redirect_allowlist):
            raise ValueError("Invalid OAUTH_ALLOWED_REDIRECT_URIS")
        if type(allow_native_loopback_callbacks) is not bool:
            raise ValueError("Invalid allow_native_loopback_callbacks")
        self._allow_native_loopback_callbacks = allow_native_loopback_callbacks
        self._allow_gemini_dcr = os.getenv("OAUTH_ALLOW_GEMINI_DCR", "").strip() == "1"
        self.pending: dict[str, dict[str, Any]] = {}
        self.rate: dict[str, deque] = {
            "register": deque(), "authorize_get": deque(), "authorize_post": deque(), "token": deque()
        }

        self.clients: dict[str, dict[str, Any]] = {}
        self.auth_codes: dict[str, dict[str, Any]] = {}
        self.access_tokens: dict[str, dict[str, Any]] = {}
        self.refresh_tokens: dict[str, dict[str, Any]] = {}
        self.used_refresh: dict[str, dict[str, Any]] = {}
        self._load()

    def redirect_allowed(self, uri: str) -> bool:
        if not _is_valid_redirect_uri(uri):
            return False
        return uri in self._redirect_allowlist or (
            self._allow_native_loopback_callbacks and _native_loopback_callback(uri)
        ) or (
            self._allow_gemini_dcr and
            bool(re.fullmatch(r"https://oauth-redirect(?:-sandbox|-test)?[.]googleusercontent[.]com/[ra]/[A-Za-z0-9_-]{1,512}", uri))
        )

    def _client_redirects_allowed(self, client_id: str) -> bool:
        client = self.clients.get(client_id)
        redirects = client.get("redirect_uris", []) if client else []
        return bool(redirects) and all(self.redirect_allowed(uri) for uri in redirects)

    def _load(self) -> None:
        if self._state_path and self._state_path.is_symlink():
            raise ValueError("OAuth state path is a symlink")
        if not self._state_path or not self._state_path.is_file():
            return
        try:
            data = json.loads(self._state_path.read_text(encoding="utf-8"))
            self.clients = data.get("clients", {})
            self.access_tokens = data.get("access_tokens", {})
            self.refresh_tokens = data.get("refresh_tokens", {})
            self.used_refresh = data.get("used_refresh", {})
            self._prune()
        except Exception as exc:
            raise ValueError("OAuth state unreadable; refusing to start") from exc

    def _save(self) -> None:
        if not self._state_path:
            return
        self._state_path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        if self._state_path.is_symlink():
            raise ValueError("OAuth state path is a symlink")
        payload = json.dumps({"clients": self.clients, "access_tokens": self.access_tokens,
                              "refresh_tokens": self.refresh_tokens, "used_refresh": self.used_refresh})
        fd, name = tempfile.mkstemp(prefix=".oauth-", dir=self._state_path.parent)
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                os.fchmod(f.fileno(), 0o600)
                f.write(payload)
                f.flush()
                os.fsync(f.fileno())
            os.replace(name, self._state_path)
        finally:
            if os.path.exists(name):
                os.unlink(name)

    def limited(self, key: str, count: int, span: int = 60) -> bool:
        q = self.rate[key]
        now = time.monotonic()
        while q and q[0] < now - span:
            q.popleft()
        if len(q) >= count:
            return True
        q.append(now)
        return False

    def _prune(self) -> None:
        now = time.time()
        self.clients = {k:v for k,v in self.clients.items() if v.get("approved") or v.get("created_at", 0) > now - 900}
        self.pending = {k:v for k,v in self.pending.items() if v["exp"] > now}
        self.used_refresh = {k:v for k,v in self.used_refresh.items() if v["exp"] > now}
        self.auth_codes = {k: v for k, v in self.auth_codes.items() if v["exp"] > now}
        self.access_tokens = {
            k: v for k, v in self.access_tokens.items() if v["exp"] > now
        }
        self.refresh_tokens = {
            k: v for k, v in self.refresh_tokens.items() if v["exp"] > now
        }

    def base_url(self, headers: Headers, scheme: str = "http") -> str:
        if self._public_base_url:
            return self._public_base_url
        host = headers.get("host", "127.0.0.1:8787")
        if not re.fullmatch(r"(?:localhost|127\.0\.0\.1)(?::[0-9]+)?", host):
            raise ValueError("PUBLIC_BASE_URL is required for non-loopback hosts")
        return f"http://{host}"

    def is_valid_bearer(self, raw_token: bytes, allow_static: bool = True) -> bool:
        """Accept either static MCP_AUTH_TOKEN or an active OAuth 2.1 access token."""
        if hmac.compare_digest(raw_token, self._static_token_bytes):
            return allow_static
        self._prune()
        try:
            key = _sha256_hex(raw_token.decode("utf-8"))
        except UnicodeDecodeError:
            return False
        record = self.access_tokens.get(key)
        return bool(record and self._client_redirects_allowed(record.get("client_id", "")) and record["exp"] > time.time() and record.get("resource") == self._public_base_url + "/mcp" and record.get("scope") == "mcp")

    def register_client(self, body: dict[str, Any]) -> tuple[int, dict[str, Any]]:
        if not isinstance(body, dict):
            return 400, {"error": "invalid_request"}
        self._prune()
        if len(self.clients) >= MAX_CLIENTS:
            return 429, {"error": "temporarily_unavailable"}
        redirect_uris = body.get("redirect_uris", [])
        if not isinstance(redirect_uris, list) or not redirect_uris or len(redirect_uris) > 8:
            return 400, {"error": "invalid_redirect_uri", "error_description": "redirect_uris required"}
        for uri in redirect_uris:
            if not isinstance(uri, str) or not self.redirect_allowed(uri):
                # Minimal diagnostic: no request bodies, query strings, tokens or client secrets.
                if isinstance(uri, str):
                    try:
                        parsed = urlparse(uri)
                        host = parsed.hostname or ""
                        safe_path = parsed.path[:512] if host.endswith((".googleusercontent.com", ".google.com")) and re.fullmatch(r"/[A-Za-z0-9_./~-]{1,512}", parsed.path) else "[not recorded]"
                        logging.getLogger("gemini-mac-mcp").warning("DCR redirect rejected: %s", json.dumps({"scheme": parsed.scheme, "host": host[:253], "path": safe_path, "has_query":bool(parsed.query), "has_fragment":bool(parsed.fragment), "port":parsed.port}))
                    except (ValueError, UnicodeError):
                        logging.getLogger("gemini-mac-mcp").warning("DCR redirect rejected: malformed URI")
                return 400, {
                    "error": "invalid_redirect_uri",
                    "error_description": "Disallowed redirect_uri",
                }

        client_id = f"gmc_{secrets.token_urlsafe(16)}"
        token_auth_method = body.get("token_endpoint_auth_method", "none")
        if token_auth_method not in ("none", "client_secret_post"):
            return 400, {"error": "invalid_client_metadata"}
        if body.get("grant_types", ["authorization_code", "refresh_token"]) not in (
            ["authorization_code"], ["authorization_code", "refresh_token"], ["refresh_token", "authorization_code"]
        ) or body.get("response_types", ["code"]) != ["code"]:
            return 400, {"error": "invalid_client_metadata"}
        client_secret = (
            f"gms_{secrets.token_urlsafe(24)}"
            if token_auth_method != "none"
            else None
        )
        now = int(time.time())
        record: dict[str, Any] = {
            "client_id": client_id,
            "client_name": str(body.get("client_name", "MCP Client"))[:120],
            "redirect_uris": redirect_uris,
            "token_endpoint_auth_method": token_auth_method,
            "client_secret_hash": _sha256_hex(client_secret) if client_secret else None,
            "created_at": now,
        }
        self.clients[client_id] = record
        self._save()

        resp: dict[str, Any] = {
            "client_id": client_id,
            "client_id_issued_at": now,
            "client_name": record["client_name"],
            "redirect_uris": redirect_uris,
            "grant_types": ["authorization_code", "refresh_token"],
            "response_types": ["code"],
            "token_endpoint_auth_method": token_auth_method,
        }
        if client_secret:
            resp["client_secret"] = client_secret
            resp["client_secret_expires_at"] = 0
        return 201, resp

    def verify_owner_secret(self, provided: str) -> bool:
        return hmac.compare_digest(
            provided.strip().encode("utf-8"), self._owner_secret_bytes
        )

    def create_auth_code(
        self,
        client_id: str,
        redirect_uri: str,
        code_challenge: str,
        scope: str,
        resource: str,
    ) -> str:
        self._prune()
        code = secrets.token_urlsafe(32)
        self.clients[client_id]["approved"] = True
        self.auth_codes[_sha256_hex(code)] = {
            "client_id": client_id,
            "redirect_uri": redirect_uri,
            "code_challenge": code_challenge,
            "scope": scope or "mcp",
            "resource": resource,
            "exp": time.time() + AUTH_CODE_TTL,
        }
        return code

    def _mint_tokens(self, client_id: str, scope: str, resource: str, family: str | None = None) -> dict[str, Any]:
        now = time.time()
        family = family or secrets.token_urlsafe(24)
        access_token = f"gma_{secrets.token_urlsafe(32)}"
        refresh_token = f"gmr_{secrets.token_urlsafe(32)}"
        self.access_tokens[_sha256_hex(access_token)] = {
            "client_id": client_id,
            "scope": scope,
            "resource": resource,
            "family": family,
            "exp": now + ACCESS_TOKEN_TTL,
        }
        self.refresh_tokens[_sha256_hex(refresh_token)] = {
            "client_id": client_id,
            "scope": scope,
            "resource": resource,
            "family": family,
            "exp": now + REFRESH_TOKEN_TTL,
        }
        self._save()
        return {
            "access_token": access_token,
            "token_type": "Bearer",
            "expires_in": ACCESS_TOKEN_TTL,
            "refresh_token": refresh_token,
            "scope": scope,
        }

    def exchange_token(self, form: dict[str, str]) -> tuple[int, dict[str, Any]]:
        self._prune()
        grant_type = form.get("grant_type", "")
        client_id = form.get("client_id", "")
        client_secret = form.get("client_secret", "")

        client = self.clients.get(client_id)
        if not client or not self._client_redirects_allowed(client_id):
            return 401, {"error": "invalid_client"}
        if client.get("client_secret_hash") and not hmac.compare_digest(
            _sha256_hex(client_secret), client["client_secret_hash"]
        ):
            return 401, {"error": "invalid_client"}
        resource = form.get("resource", self._public_base_url + "/mcp")
        if resource != self._public_base_url + "/mcp":
            return 400, {"error": "invalid_target"}

        if grant_type == "authorization_code":
            code, verifier, redirect_uri = (form.get(k, "") for k in ("code", "code_verifier", "redirect_uri"))
            if not code or not PKCE_VERIFIER.fullmatch(verifier) or not self.redirect_allowed(redirect_uri):
                return 400, {"error": "invalid_request"}
            key = _sha256_hex(code)
            record = self.auth_codes.get(key)
            if not record or record["client_id"] != client_id or record["redirect_uri"] != redirect_uri or record["resource"] != resource:
                return 400, {"error": "invalid_grant"}
            if not hmac.compare_digest(_pkce_s256(verifier), record["code_challenge"]):
                return 400, {"error": "invalid_grant"}
            self.auth_codes.pop(key)
            return 200, self._mint_tokens(client_id, record["scope"], resource)

        if grant_type == "refresh_token":
            key = _sha256_hex(form.get("refresh_token", ""))
            record = self.refresh_tokens.get(key)
            if not record:
                replay = self.used_refresh.get(key)
                if replay and replay["client_id"] == client_id and replay["resource"] == resource:
                    family = replay["family"]
                    self.access_tokens = {k:v for k,v in self.access_tokens.items() if v.get("family") != family}
                    self.refresh_tokens = {k:v for k,v in self.refresh_tokens.items() if v.get("family") != family}
                    self._save()
                return 400, {"error": "invalid_grant"}
            if record["client_id"] != client_id or record.get("resource") != resource or form.get("scope", "mcp") != "mcp":
                return 400, {"error": "invalid_grant"}
            self.refresh_tokens.pop(key)
            self.used_refresh[key] = record
            return 200, self._mint_tokens(client_id, record["scope"], resource, record["family"])

        return 400, {"error": "unsupported_grant_type"}

    def render_authorize_page(
        self,
        params: dict[str, str],
        error: str = "",
    ) -> str:
        client = self.clients.get(params.get("client_id", ""), {})
        client_name = html.escape(client.get("client_name", params.get("client_id", "MCP Client")))
        err_html = (
            f'<p style="color:#c52824;background:#faf1f1;padding:10px 12px;border-radius:10px;font-size:14px;">{html.escape(error)}</p>'
            if error
            else ""
        )
        hidden = "\n".join(
            f'<input type="hidden" name="{html.escape(k)}" value="{html.escape(v)}">'
            for k, v in params.items()
            if k != "owner_secret"
        )
        return f"""<!doctype html>
<html lang="ru">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Authorize gemini-mac-mcp</title>
<style>
body{{margin:0;background:#faf9f9;color:#111;font-family:-apple-system,BlinkMacSystemFont,Roboto,sans-serif;display:flex;min-height:100vh;align-items:center;justify-content:center;padding:20px}}
.card{{width:100%;max-width:400px;background:#fff;border-radius:24px;padding:28px;box-shadow:0 2px 16px rgba(0,0,0,.06)}}
h1{{font-size:20px;margin:0 0 8px;font-weight:500}}
p{{font-size:14px;line-height:20px;color:#444;margin:0 0 16px}}
label{{display:block;font-size:13px;font-weight:500;margin-bottom:6px}}
input[type=password]{{width:100%;box-sizing:border-box;padding:11px 12px;border-radius:12px;border:1px solid #d4d4d4;font-size:15px;margin-bottom:14px}}
button{{width:100%;padding:12px;border:0;border-radius:12px;background:#111;color:#fff;font-size:15px;font-weight:500;cursor:pointer}}
</style>
</head>
<body>
<div class="card">
  <h1>Подключение к gemini-mac-mcp</h1>
  <p>Клиент <strong>{client_name}</strong> запрашивает подключение к Mac (MCP). Для нового клиента права на инструменты и приглашение на доску назначаются владельцем отдельно. Возврат: {html.escape(params.get("redirect_uri", ""))}.</p>
  {err_html}
  <form method="post" action="/authorize">
    {hidden}
    <label for="owner_secret">Пароль владельца (OAUTH_OWNER_PASSWORD)</label>
    <input id="owner_secret" name="owner_secret" type="password" autocomplete="current-password" required>
    <button type="submit">Разрешить доступ</button>
  </form>
</div>
</body>
</html>"""


OAUTH_PATHS = {
    "/.well-known/oauth-protected-resource",
    "/.well-known/oauth-protected-resource/mcp",
    "/.well-known/oauth-authorization-server",
    "/register",
    "/authorize",
    "/token",
    "/revoke",
}


async def _read_body(request: Request) -> bytes:
    result = bytearray()
    async for chunk in request.stream():
        result.extend(chunk)
        if len(result) > MAX_BODY:
            raise ValueError("body too large")
    return bytes(result)


async def _read_form(request: Request) -> dict[str, str]:
    if request.headers.get("content-type", "").split(";")[0].strip() != "application/x-www-form-urlencoded":
        raise ValueError("invalid content type")
    pairs = parse_qsl((await _read_body(request)).decode("utf-8"), keep_blank_values=True, max_num_fields=32)
    if len({k for k,v in pairs}) != len(pairs):
        raise ValueError("duplicate field")
    return dict(pairs)


async def handle_oauth_request(store: OAuth21Store, request: Request) -> Response:
    path = request.url.path
    base = store.base_url(request.headers, request.url.scheme)
    if not store._public_base_url and request.url.hostname in ("localhost", "127.0.0.1"):
        store._public_base_url = base
    resource = base + "/mcp"

    def json_reply(payload, status=200):
        return JSONResponse(payload, status_code=status, headers=SECURITY_HEADERS)

    if path in {"/.well-known/oauth-protected-resource", "/.well-known/oauth-protected-resource/mcp"} and request.method == "GET":
        return json_reply({"resource": resource, "authorization_servers": [base],
                           "bearer_methods_supported": ["header"], "scopes_supported": ["mcp"]})
    if path == "/.well-known/oauth-authorization-server" and request.method == "GET":
        return json_reply({"issuer": base, "authorization_endpoint": base + "/authorize",
                           "token_endpoint": base + "/token", "registration_endpoint": base + "/register",
                           "revocation_endpoint": base + "/revoke", "revocation_endpoint_auth_methods_supported": ["none", "client_secret_post"],
                           "response_types_supported": ["code"], "grant_types_supported": ["authorization_code", "refresh_token"],
                           "code_challenge_methods_supported": ["S256"], "token_endpoint_auth_methods_supported": ["none", "client_secret_post"],
                           "authorization_response_iss_parameter_supported": True, "scopes_supported": ["mcp"]})

    if path == "/register" and request.method == "POST":
        if store.limited("register", 12):
            return json_reply({"error": "temporarily_unavailable"}, 429)
        try:
            body = json.loads(await _read_body(request))
        except (ValueError, UnicodeError):
            return json_reply({"error": "invalid_request"}, 400)
        status, payload = store.register_client(body)
        return json_reply(payload, status)

    if path == "/authorize" and request.method == "GET":
        store._prune()
        if store.limited("authorize_get", 30) or len(store.pending) >= MAX_PENDING:
            return json_reply({"error": "temporarily_unavailable"}, 429)
        if len(request.url.query) > MAX_BODY or len(request.query_params.multi_items()) != len(request.query_params):
            return json_reply({"error": "invalid_request"}, 400)
        params = dict(request.query_params)
        client = store.clients.get(params.get("client_id", ""))
        redirect = params.get("redirect_uri", "")
        if not client or redirect not in client["redirect_uris"] or not store.redirect_allowed(redirect):
            return json_reply({"error": "invalid_request"}, 400)
        if (params.get("response_type") != "code" or params.get("code_challenge_method") != "S256"
                or not PKCE_CHALLENGE.fullmatch(params.get("code_challenge", "")) or params.get("scope", "mcp") != "mcp"
                or params.get("resource", resource) != resource
                or (store._allow_native_loopback_callbacks and _native_loopback_callback(redirect) and not params.get("state"))):
            return json_reply({"error": "invalid_request"}, 400)
        nonce = secrets.token_urlsafe(32)
        params["resource"] = resource
        store.pending[nonce] = {"params": params, "exp": time.time() + AUTH_CODE_TTL}
        page = HTMLResponse(store.render_authorize_page({"nonce": nonce, "client_id": params["client_id"], "redirect_uri": redirect}), headers=_authorization_headers(redirect))
        page.set_cookie("oauth_tx", nonce, max_age=AUTH_CODE_TTL, path="/authorize", httponly=True, secure=base.startswith("https://"), samesite="strict")
        return page

    if path == "/authorize" and request.method == "POST":
        if store.limited("authorize_post", 12):
            return json_reply({"error": "temporarily_unavailable"}, 429)
        try:
            form = await _read_form(request)
        except (ValueError, UnicodeError):
            return json_reply({"error": "invalid_request"}, 400)
        nonce = form.get("nonce", "")
        if not re.fullmatch(r"[A-Za-z0-9_-]{43}", nonce) or not hmac.compare_digest(nonce.encode(), request.cookies.get("oauth_tx", "").encode()) or request.headers.get("origin", base) != base:
            return json_reply({"error": "invalid_request"}, 400)
        store._prune()
        transaction = store.pending.get(nonce)
        if not transaction:
            return json_reply({"error": "invalid_request"}, 400)
        params = transaction["params"]
        if not store.verify_owner_secret(form.get("owner_secret", "")):
            return HTMLResponse(store.render_authorize_page({"nonce": nonce, "client_id": params["client_id"], "redirect_uri": params["redirect_uri"]}, error="Неверный пароль владельца."), status_code=403, headers=_authorization_headers(params["redirect_uri"]))
        store.pending.pop(nonce)
        code = store.create_auth_code(params["client_id"], params["redirect_uri"], params["code_challenge"], "mcp", resource)
        qs = {"code": code, "iss": base}
        if params.get("state"):
            qs["state"] = params["state"]
        response = RedirectResponse(_append_query_params(params["redirect_uri"], qs), status_code=303, headers=SECURITY_HEADERS)
        response.delete_cookie("oauth_tx", path="/authorize")
        return response

    if path == "/revoke" and request.method == "POST":
        if store.limited("token", 60):
            return json_reply({"error": "temporarily_unavailable"}, 429)
        try:
            form = await _read_form(request)
        except (ValueError, UnicodeError):
            return json_reply({"error": "invalid_request"}, 400)
        client_id = form.get("client_id", "")
        client = store.clients.get(client_id)
        if not client or (client.get("client_secret_hash") and not hmac.compare_digest(
            _sha256_hex(form.get("client_secret", "")), client["client_secret_hash"]
        )):
            return json_reply({"error": "invalid_client"}, 401)
        key = _sha256_hex(form.get("token", ""))
        record = store.access_tokens.get(key) or store.refresh_tokens.get(key) or store.used_refresh.get(key)
        if record and record.get("client_id") == client_id and record.get("family"):
            family = record["family"]
            store.access_tokens = {k:v for k,v in store.access_tokens.items() if v.get("family") != family}
            store.refresh_tokens = {k:v for k,v in store.refresh_tokens.items() if v.get("family") != family}
            store._save()
        return Response(status_code=200, headers=SECURITY_HEADERS)

    if path == "/token" and request.method == "POST":
        if store.limited("token", 60):
            return json_reply({"error": "temporarily_unavailable"}, 429)
        try:
            form = await _read_form(request)
        except (ValueError, UnicodeError):
            return json_reply({"error": "invalid_request"}, 400)
        status, payload = store.exchange_token(form)
        return json_reply(payload, status)

    return json_reply({"error": "method_not_allowed"}, 405)
