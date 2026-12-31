#!/usr/bin/env python3
"""Smoke, security, OAuth 2.1 PKCE/DCR, and agy wrapper tests for gemini-mac-mcp."""

from __future__ import annotations

import base64
import hashlib
import json
import os
import re
import socket
import stat
import tempfile
import threading
import time
import unittest
from pathlib import Path
from typing import Any
from urllib.parse import parse_qs, urlparse

import httpx
import uvicorn

import server


def _pick_free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return int(s.getsockname()[1])


def _parse_mcp_response(resp: httpx.Response) -> dict[str, Any]:
    ct = resp.headers.get("content-type", "")
    if "text/event-stream" in ct:
        for line in resp.text.splitlines():
            if line.startswith("data:"):
                payload = line[len("data:") :].strip()
                if payload:
                    return json.loads(payload)
        raise AssertionError(f"No SSE data payload found in: {resp.text!r}")
    return resp.json()


def _pkce_pair() -> tuple[str, str]:
    verifier = "v" * 48
    digest = hashlib.sha256(verifier.encode("ascii")).digest()
    challenge = base64.urlsafe_b64encode(digest).rstrip(b"=").decode("ascii")
    return verifier, challenge


class GeminiMacMcpTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmpdir = tempfile.TemporaryDirectory(prefix="gemini_mcp_test_")
        self.root = Path(self.tmpdir.name).resolve() / "workspace"
        self.outside = Path(self.tmpdir.name).resolve() / "outside"
        self.root.mkdir(parents=True)
        self.outside.mkdir(parents=True)
        self.trash_dir = self.outside / "trash"
        self.trash_dir.mkdir(mode=0o700)
        (self.outside / "secret.txt").write_text("TOP_SECRET", encoding="utf-8")

        # Create a fake executable `agy` stub for deterministic wrapper tests.
        self.fake_agy = Path(self.tmpdir.name).resolve() / "fake_agy.py"
        self.fake_agy.write_text(
            "#!/usr/bin/env python3\n"
            "import json, sys\n"
            "args = sys.argv[1:]\n"
            "if args[:2] == ['usage', '--json']:\n"
            "    print(json.dumps({'remaining_percent': 82, 'model': 'gemini-3'}))\n"
            "elif args[:2] == ['conversations', 'list']:\n"
            "    print('conv-1  Corsairs Metal shader\\nconv-2  WhisperKiller v5.1')\n"
            "elif '--conversation' in args:\n"
            "    cid = args[args.index('--conversation') + 1]\n"
            "    p = next(a.split('=',1)[1] for a in args if a.startswith('--print='))\n"
            "    print(json.dumps({'conversation_id': cid, 'status': 'SUCCESS', 'response': f'resumed:{p}'}))\n"
            "elif any(a.startswith('--print=') for a in args):\n"
            "    p = next(a.split('=',1)[1] for a in args if a.startswith('--print='))\n"
            "    print(json.dumps({'conversation_id': 'conv-new-123', 'status': 'SUCCESS', 'response': f'ran:{p}'}))\n"
            "else:\n"
            "    sys.exit(2)\n",
            encoding="utf-8",
        )
        os.chmod(self.fake_agy, stat.S_IRWXU)

        self.token = "test_token_0123456789abcdef_ABCDEF_XYZ98765"
        self.owner_pw = "owner-super-secret-fixture_99_0123456789"
        self.audit_file = self.outside / "audit.jsonl"
        self.oauth_state = self.outside / "oauth_state.json"
        self.port = _pick_free_port()
        self.base_http = f"http://127.0.0.1:{self.port}"
        self.base_url = f"{self.base_http}/mcp"
        self.custom_callback = "http://127.0.0.1:44219/callback"
        self.config = {
            "auth_token": self.token,
            "oauth_enabled": True,
            "oauth_owner_password": self.owner_pw,
            "oauth_state_path": self.oauth_state,
            "oauth_allowed_redirect_uris": ["https://oauth-redirect.googleusercontent.com/r/test-callback", self.custom_callback, "https://client.example.org/oauth/callback"],
            "public_base_url": self.base_http,
            "host": "127.0.0.1",
            "port": self.port,
            "allowed_roots": [self.root],
            "command_profile": ("restricted" if self._testMethodName == "test_restricted_command_profile" else "workspace"),
            "trash_dir": self.trash_dir,
            "allowed_hosts": ["127.0.0.1:*", "localhost:*"],
            "max_output_bytes": 512,
            "max_file_read_bytes": 4096,
            "max_command_timeout": 5,
            "browser_allowed_hosts": ["example.com"],
            "browser_allow_click": False,
            "enable_gui": False,
            "stateless_http": True,
            "healthz_public": False,
            "audit_log_path": self.audit_file,
            "git_status_cwd": "",
            "agy_bin": str(self.fake_agy),
        }
        test_name = self._testMethodName
        if test_name == "test_native_loopback_dcr_exact_pkce":
            self.config["allow_native_loopback_callbacks"] = True
        if test_name == "test_default_trash_permission_denied_preserves_file":
            self.config.pop("trash_dir")
        if test_name.startswith(("test_turbo_", "test_capability_")):
            self.config["command_profile"] = "turbo"
        if test_name == "test_turbo_commands_and_limits":
            self.config.update(max_output_bytes=1024, max_file_read_bytes=1024, max_command_timeout=1)
        if test_name.startswith("test_capability_"):
            caps = {key: True for key in server.CAPABILITY_KEYS}
            if test_name == "test_capability_read_denied":
                caps["file_read"] = False
            elif test_name == "test_capability_write_denied":
                caps["file_write"] = False
            elif test_name == "test_capability_commands_browser_trash_denied":
                caps.update(commands=False, browser=False, trash=False)
            self.config["capabilities"] = caps
        self.app, _ = server.build_app(self.config)
        uv_cfg = uvicorn.Config(self.app, host="127.0.0.1", port=self.port, log_level="error")
        self.uv_server = uvicorn.Server(uv_cfg)
        self.thread = threading.Thread(target=self.uv_server.run, daemon=True)
        self.thread.start()
        self._wait_ready()
        self.client = httpx.Client(timeout=5.0)

    def tearDown(self) -> None:
        self.client.close()
        self.uv_server.should_exit = True
        self.thread.join(timeout=5)
        self.tmpdir.cleanup()

    def _wait_ready(self) -> None:
        deadline = time.monotonic() + 5.0
        while time.monotonic() < deadline:
            try:
                with socket.create_connection(("127.0.0.1", self.port), timeout=0.2):
                    return
            except OSError:
                time.sleep(0.05)
        raise RuntimeError("Test MCP server failed to start.")

    def _headers(self, token: str | None = None) -> dict[str, str]:
        h = {
            "Accept": "application/json, text/event-stream",
            "Content-Type": "application/json",
        }
        if token is not None:
            h["Authorization"] = f"Bearer {token}"
        return h

    def _rpc(
        self,
        method: str,
        params: dict[str, Any] | None = None,
        token: str | None = None,
        req_id: int = 1,
    ) -> dict[str, Any]:
        payload: dict[str, Any] = {"jsonrpc": "2.0", "id": req_id, "method": method}
        if params is not None:
            payload["params"] = params
        resp = httpx.post(
            self.base_url,
            headers=self._headers(token if token is not None else self.token),
            json=payload,
            timeout=10.0,
        )
        self.assertEqual(resp.status_code, 200, resp.text)
        return _parse_mcp_response(resp)

    def _call_tool(self, name: str, arguments: dict[str, Any]) -> dict[str, Any]:
        data = self._rpc("tools/call", {"name": name, "arguments": arguments}, req_id=10)
        self.assertIn("result", data, data)
        result = data["result"]
        if result.get("structuredContent"):
            return result["structuredContent"]
        return json.loads(result["content"][0]["text"])

    def test_validate_auth_token_fails_closed(self) -> None:
        for bad in [None, "", "short", "changeme", "a" * 40]:
            with self.assertRaises(ValueError):
                server.validate_auth_token(bad)
        self.assertEqual(server.validate_auth_token(self.token), self.token)

    def test_auth_rejection_includes_resource_metadata(self) -> None:
        body = {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {}}
        r_no = httpx.post(self.base_url, headers=self._headers(None), json=body, timeout=5.0)
        self.assertEqual(r_no.status_code, 401)
        www = r_no.headers.get("www-authenticate", "")
        self.assertIn("resource_metadata=", www)

        r_bad = httpx.post(self.base_url, headers=self._headers("wrong"), json=body, timeout=5.0)
        self.assertEqual(r_bad.status_code, 401)

    def test_gemini_six_documented_redirects(self) -> None:
        # Gemini DCR supplies all six official Google callback families at once.
        from unittest.mock import patch
        from oauth_proxy import OAuth21Store
        with patch.dict(os.environ, {"OAUTH_ALLOW_GEMINI_DCR":"1"}):
            store=OAuth21Store(self.owner_pw,self.token,public_base_url=self.base_http)
        uris=[f"https://oauth-redirect{env}.googleusercontent.com/{kind}/user_bound_custom-mcp-fixture_123" for env in ("","-sandbox","-test") for kind in ("r","a")]
        status,_=store.register_client({"redirect_uris":uris,"token_endpoint_auth_method":"none"})
        self.assertEqual(status,201)
        for invalid in ("https://oauth-redirect.googleusercontent.com.evil.invalid/r/test", "https://other.googleusercontent.com/r/test", "https://oauth-redirect-test.googleusercontent.com/r/test?x=y", "https://oauth-redirect.googleusercontent.com/r/../test", "https://oauth-redirect.googleusercontent.com:443/r/test"):
            self.assertFalse(store.redirect_allowed(invalid),invalid)

    def test_oauth21_discovery_dcr_pkce_flow(self) -> None:
        prm = httpx.get(f"{self.base_http}/.well-known/oauth-protected-resource", timeout=5.0)
        self.assertEqual(prm.status_code, 200)
        self.assertEqual(prm.json()["resource"], self.base_url)

        asm = httpx.get(f"{self.base_http}/.well-known/oauth-authorization-server", timeout=5.0)
        self.assertEqual(asm.status_code, 200)
        self.assertIn("S256", asm.json()["code_challenge_methods_supported"])

        redirect_uri = "https://oauth-redirect.googleusercontent.com/r/test-callback"
        reg = httpx.post(
            f"{self.base_http}/register",
            json={
                "client_name": "Gemini Web",
                "redirect_uris": [redirect_uri],
                "token_endpoint_auth_method": "none",
            },
            timeout=5.0,
        )
        self.assertEqual(reg.status_code, 201, reg.text)
        client_id = reg.json()["client_id"]

        verifier, challenge = _pkce_pair()
        auth_page = self.client.get(
            f"{self.base_http}/authorize",
            params={
                "response_type": "code",
                "client_id": client_id,
                "redirect_uri": redirect_uri,
                "code_challenge": challenge,
                "code_challenge_method": "S256",
                "state": "xyz123",
            },
            timeout=5.0,
        )
        self.assertEqual(auth_page.status_code, 200)

        # CSRF and bad password fail; browser retains transaction cookie.
        nonce = re.search(r'name="nonce" value="([^"]+)"', auth_page.text).group(1)
        csrf = httpx.post(f"{self.base_http}/authorize", data={"nonce": nonce, "owner_secret": self.owner_pw}, follow_redirects=False)
        self.assertIn(csrf.status_code, (400, 403))
        bad_pw = self.client.post(f"{self.base_http}/authorize", data={"nonce": nonce, "owner_secret": "wrong"}, follow_redirects=False)
        self.assertEqual(bad_pw.status_code, 403)
        # Obtain fresh transaction after a rejected login.
        auth_page = self.client.get(f"{self.base_http}/authorize", params={"response_type":"code", "client_id":client_id, "redirect_uri":redirect_uri, "code_challenge":challenge, "code_challenge_method":"S256", "state":"xyz123", "resource":self.base_url})
        nonce = re.search(r'name="nonce" value="([^"]+)"', auth_page.text).group(1)
        ok_auth = self.client.post(f"{self.base_http}/authorize", data={"nonce":nonce, "owner_secret":self.owner_pw}, follow_redirects=False)
        self.assertEqual(ok_auth.status_code,303,ok_auth.text)
        loc = parse_qs(urlparse(ok_auth.headers["location"]).query)
        self.assertEqual(loc["state"][0],"xyz123")
        self.assertEqual(loc["iss"][0],self.base_http)
        code=loc["code"][0]
        params={"grant_type":"authorization_code","code":code,"client_id":client_id,"redirect_uri":redirect_uri,"resource":self.base_url}
        bad_tok = self.client.post(f"{self.base_http}/token",data={**params,"code_verifier":"b"*48})
        self.assertEqual(bad_tok.status_code,400)
        tok = self.client.post(f"{self.base_http}/token",data={**params,"code_verifier":verifier})
        self.assertEqual(tok.status_code,200,tok.text)
        access_token=tok.json()["access_token"]
        self.assertEqual(self.client.post(f"{self.base_http}/token",data={**params,"code_verifier":verifier}).status_code,400)

        # OAuth access token works against /mcp!
        listed = self._rpc("tools/list", {}, token=access_token)
        names = {t["name"] for t in listed["result"]["tools"]}
        self.assertTrue({"agy_run", "agy_resume", "agy_usage", "agy_conversations", "run_isolated_browser"} <= names)
        refresh=tok.json()["refresh_token"]
        rotated=self.client.post(f"{self.base_http}/token",data={"grant_type":"refresh_token","refresh_token":refresh,"client_id":client_id,"resource":self.base_url})
        self.assertEqual(rotated.status_code,200,rotated.text)
        self.assertNotEqual(rotated.json()["refresh_token"],refresh)
        replay=self.client.post(f"{self.base_http}/token",data={"grant_type":"refresh_token","refresh_token":refresh,"client_id":client_id,"resource":self.base_url})
        self.assertEqual(replay.status_code,400)
        revoked=self.client.post(self.base_url,headers=self._headers(rotated.json()["access_token"]),json={"jsonrpc":"2.0","id":3,"method":"tools/list"})
        self.assertEqual(revoked.status_code,401)
        state=self.oauth_state.read_text()
        for secret in (self.token,self.owner_pw,access_token,refresh,rotated.json()["refresh_token"]):
            self.assertNotIn(secret,state)
        self.assertEqual(stat.S_IMODE(self.oauth_state.stat().st_mode),0o600)


    def test_custom_redirect_dcr_exact_pkce(self) -> None:
        redirect = self.custom_callback
        # Fixtures are intentionally not contacted: only observe the callback Location.
        for rejected in ("http://127.0.0.1:44219/other", "https://other.example.org/oauth/callback",
                         "http://127.0.0.1/callback", "https://client.example.org/oauth/../callback",
                         "https://client.example.org/oauth/callback#fragment"):
            reg = self.client.post(f"{self.base_http}/register", json={"redirect_uris": [rejected]})
            self.assertEqual(reg.status_code, 400, rejected)
        secure = self.client.post(f"{self.base_http}/register", json={"redirect_uris": ["https://client.example.org/oauth/callback"]})
        self.assertEqual(secure.status_code, 201)
        reg = self.client.post(f"{self.base_http}/register", json={"redirect_uris": [redirect], "token_endpoint_auth_method": "none"})
        self.assertEqual(reg.status_code, 201, reg.text)
        verifier, challenge = _pkce_pair()
        cid = reg.json()["client_id"]
        params = {"response_type": "code", "client_id": cid, "redirect_uri": redirect,
                  "code_challenge": challenge, "code_challenge_method": "S256", "resource": self.base_url, "state": "custom-state"}
        wrong = self.client.get(f"{self.base_http}/authorize", params={**params, "redirect_uri": redirect + "x"})
        self.assertEqual(wrong.status_code, 400)
        page = self.client.get(f"{self.base_http}/authorize", params=params)
        self.assertEqual(page.status_code, 200)
        nonce = re.search(r'name="nonce" value="([^"]+)"', page.text).group(1)
        approved = self.client.post(f"{self.base_http}/authorize",
                                    data={"nonce": nonce, "owner_secret": self.owner_pw}, follow_redirects=False)
        self.assertEqual(approved.status_code, 303)
        loc = urlparse(approved.headers["location"])
        self.assertEqual(loc._replace(query="", fragment="").geturl(), redirect)
        values = parse_qs(loc.query)
        self.assertEqual(values["state"], ["custom-state"])
        grant = {"grant_type": "authorization_code", "client_id": cid, "redirect_uri": redirect,
                 "code": values["code"][0], "code_verifier": verifier, "resource": self.base_url}
        self.assertEqual(self.client.post(f"{self.base_http}/token", data={**grant, "redirect_uri": redirect + "x"}).status_code, 400)
        tokens = self.client.post(f"{self.base_http}/token", data=grant)
        self.assertEqual(tokens.status_code, 200)
        self.assertIn("result", self._rpc("tools/list", {}, token=tokens.json()["access_token"]))

    def test_native_loopback_dcr_exact_pkce(self) -> None:
        from oauth_proxy import OAuth21Store
        default = OAuth21Store(self.owner_pw, self.token, public_base_url=self.base_http)
        self.assertFalse(default.redirect_allowed("http://127.0.0.1:57358/callback"))
        invalid = (
            "http://127.0.0.1:57358/other",
            "http://127.0.0.1:57358/callback/not-a-valid-id",
            "http://127.0.0.1:57358/callback?x=y",
            "http://127.0.0.1:57358/callback#fragment",
            "http://localhost:57358/callback",
            "http://127.0.0.2:57358/callback",
            "http://127.0.0.1.evil.invalid:57358/callback",
            "http://user@127.0.0.1:57358/callback",
            "http://127.0.0.1:0/callback",
        )
        for uri in invalid:
            self.assertEqual(self.client.post(f"{self.base_http}/register", json={"redirect_uris":[uri]}).status_code,400,uri)
        for redirect in ("http://127.0.0.1:57358/callback", "http://127.0.0.1:57387/callback/XuuuHAzzHOni"):
            reg = self.client.post(f"{self.base_http}/register", json={"redirect_uris":[redirect], "token_endpoint_auth_method":"none"})
            self.assertEqual(reg.status_code,201,reg.text)
            cid = reg.json()["client_id"]
            verifier, challenge = _pkce_pair()
            params = {"response_type":"code","client_id":cid,"redirect_uri":redirect,
                      "code_challenge":challenge,"code_challenge_method":"S256","state":"native-fixture","resource":self.base_url}
            parsed = urlparse(redirect)
            different = redirect.replace(f":{parsed.port}",":57399")
            for bad in ({**params,"redirect_uri":different}, {**params,"state":""}, {**params,"code_challenge_method":"plain"}):
                self.assertEqual(self.client.get(f"{self.base_http}/authorize",params=bad).status_code,400)
            page = self.client.get(f"{self.base_http}/authorize",params=params)
            self.assertEqual(page.status_code,200)
            csp = page.headers["content-security-policy"]
            self.assertIn(f"form-action 'self' http://127.0.0.1:{parsed.port}",csp)
            self.assertNotIn("http://127.0.0.1:*",csp)
            nonce = re.search(r'name="nonce" value="([^"]+)"',page.text).group(1)
            # DCR alone cannot exchange tokens; owner approval required.
            self.assertEqual(self.client.post(f"{self.base_http}/token",data={
                "grant_type":"authorization_code","code":"unknown","client_id":cid,
                "redirect_uri":redirect,"code_verifier":verifier,"resource":self.base_url}).status_code,400)
            approved = self.client.post(f"{self.base_http}/authorize",data={"nonce":nonce,"owner_secret":self.owner_pw},follow_redirects=False)
            self.assertEqual(approved.status_code,303)
            loc = urlparse(approved.headers["location"])
            self.assertEqual(loc._replace(query="",fragment="").geturl(),redirect)
            vals = parse_qs(loc.query)
            self.assertEqual(vals["state"],["native-fixture"])
            self.assertEqual(vals["iss"],[self.base_http])
            grant = {"grant_type":"authorization_code","client_id":cid,"redirect_uri":redirect,
                     "code":vals["code"][0],"code_verifier":verifier,"resource":self.base_url}
            self.assertEqual(self.client.post(f"{self.base_http}/token",data={**grant,"redirect_uri":different}).status_code,400)
            self.assertEqual(self.client.post(f"{self.base_http}/token",data={**grant,"code_verifier":"z"*43}).status_code,400)
            tokens = self.client.post(f"{self.base_http}/token",data=grant)
            self.assertEqual(tokens.status_code,200)
            access = tokens.json()["access_token"]
            self.assertIn("result",self._rpc("tools/list",{},token=access))
            denied = self._rpc("tools/call",{"name":"system_status","arguments":{}},token=access)
            result = denied["result"]
            payload = result.get("structuredContent") or json.loads(result["content"][0]["text"])
            self.assertFalse(payload["ok"])

    def test_agy_wrappers_end_to_end(self) -> None:
        r_run = self._call_tool("agy_run", {"prompt": "fix shader", "mode": "plan"})
        self.assertTrue(r_run["ok"], r_run)
        self.assertEqual(r_run["result"]["conversation_id"], "conv-new-123")
        self.assertEqual(r_run["result"]["response"], "ran:fix shader")

        r_res = self._call_tool("agy_resume", {"conversation_id": "conv-new-123", "prompt": "continue"})
        self.assertTrue(r_res["ok"], r_res)
        self.assertEqual(r_res["result"]["response"], "resumed:continue")

        r_bad_cid = self._call_tool("agy_resume", {"conversation_id": "--evil-flag", "prompt": "x"})
        self.assertFalse(r_bad_cid["ok"])

        r_usage = self._call_tool("agy_usage", {})
        self.assertTrue(r_usage["ok"], r_usage)
        self.assertEqual(r_usage["usage"]["remaining_percent"], 82)

        r_convs = self._call_tool("agy_conversations", {"limit": 5})
        self.assertTrue(r_convs["ok"], r_convs)
        self.assertEqual(len(r_convs["conversations"]), 1)

    def test_file_rw_and_allowed_roots(self) -> None:
        target = str(self.root / "notes.txt")
        self.assertTrue(self._call_tool("write_file", {"path": target, "content": "a\nb\nc\n"})["ok"])
        self.assertEqual(self._call_tool("read_file", {"path": target, "start_line": 2, "end_line": 2})["content"], "b\n")
        self.assertFalse(self._call_tool("read_file", {"path": "../outside/secret.txt"})["ok"])

        symlink = self.root / "escape.txt"
        os.symlink(self.outside / "secret.txt", symlink)
        self.assertFalse(self._call_tool("read_file", {"path": str(symlink)})["ok"])

    def test_run_command_timeout_truncation_and_audit(self) -> None:
        trunc = self._call_tool("run_command", {"cmd": "echo " + "X" * 2000, "timeout_sec": 5})
        self.assertTrue(trunc["ok"])
        self.assertTrue(trunc["truncated"])
        self.assertFalse(self._call_tool("run_command", {"cmd": "cat ../outside/secret.txt"})["ok"])
        self.assertFalse(self._call_tool("run_command", {"cmd": "pwd; echo test"})["ok"])

        to_res = self._call_tool("run_command", {"cmd": "sleep 10", "timeout_sec": 1})
        self.assertFalse(to_res["ok"])
        self.assertTrue(to_res["timed_out"])

        self._call_tool("run_command", {"cmd": f"echo Bearer {self.token}", "timeout_sec": 5})
        audit_text = self.audit_file.read_text(encoding="utf-8")
        self.assertNotIn(self.token, audit_text)

    def test_tools_discoverable(self) -> None:
        listed = self._rpc("tools/list", {})
        schemas = {t["name"]: t["inputSchema"] for t in listed["result"]["tools"]}
        self.assertTrue({"batch_commands", "edit_file", "search_files", "move_to_trash"} <= schemas.keys())
        self.assertTrue(schemas["edit_file"]["properties"]["dry_run"]["default"])

    def test_batch_commands_stop_and_continue(self) -> None:
        commands = ["echo first", "python3 -c 'print(42)'", "echo third"]
        stopped = self._call_tool("batch_commands", {"commands": commands})
        self.assertFalse(stopped["ok"], stopped)
        self.assertEqual(len(stopped["results"]), 2)
        self.assertTrue(stopped["results"][0]["ok"])
        self.assertIn("first", stopped["results"][0]["stdout"])
        self.assertFalse(stopped["results"][1]["ok"])
        continued = self._call_tool("batch_commands", {"commands": commands, "stop_on_error": False})
        self.assertFalse(continued["ok"], continued)
        self.assertEqual(len(continued["results"]), 3)
        self.assertIn("third", continued["results"][2]["stdout"])
        self.assertFalse(self._call_tool("batch_commands", {"commands": [f"cat {self.outside / 'secret.txt'}"]})["ok"])

    def test_edit_file_preview_and_literal_multifile(self) -> None:
        a, b = self.root / "a.txt", self.root / "b.txt"
        a.write_text("foo. foo.\nkeep\n")
        b.write_text("foo.\nfoobar\n")
        args = {"paths": ["a.txt", "b.txt"], "search": "foo.", "replacement": "new"}
        preview = self._call_tool("edit_file", args)
        self.assertTrue(preview["ok"], preview)
        self.assertTrue(preview["dry_run"])
        self.assertEqual(sum(f["replacements"] for f in preview["files"]), 3)
        self.assertIn("---", preview["files"][0]["diff"])
        self.assertIn("+++", preview["files"][0]["diff"])
        self.assertIn("+new", preview["files"][1]["diff"])
        self.assertEqual(a.read_text(), "foo. foo.\nkeep\n")
        self.assertEqual(b.read_text(), "foo.\nfoobar\n")
        applied = self._call_tool("edit_file", {**args, "dry_run": False})
        self.assertTrue(applied["ok"], applied)
        self.assertEqual(a.read_text(), "new new\nkeep\n")
        self.assertEqual(b.read_text(), "new\nfoobar\n")
        self.assertEqual({p.name for p in self.root.iterdir()}, {"a.txt", "b.txt"})

    def test_edit_regex_and_invalid_input(self) -> None:
        file = self.root / "regex.txt"
        file.write_text("key=123\nkey=456\n")
        res = self._call_tool("edit_file", {"paths": [file.name], "search": r"key=([0-9]+)", "replacement": r"value=\1", "regex": True, "dry_run": False})
        self.assertTrue(res["ok"], res)
        self.assertEqual(file.read_text(), "value=123\nvalue=456\n")
        for args in (
            {"paths": [file.name], "search": "[", "replacement": "x", "regex": True},
            {"paths": [file.name], "search": "", "replacement": "x"},
            {"paths": [file.name, str(self.outside / "secret.txt")], "search": "value", "replacement": "oops", "dry_run": False},
        ):
            with self.subTest(args=args):
                self.assertFalse(self._call_tool("edit_file", args)["ok"])
                self.assertEqual(file.read_text(), "value=123\nvalue=456\n")
        self.assertEqual((self.outside / "secret.txt").read_text(), "TOP_SECRET")
        self.assertEqual({p.name for p in self.root.iterdir()}, {"regex.txt"})

    def test_search_files_secret_and_bounds(self) -> None:
        (self.root / "a.txt").write_text("needle=12\nnone\nneedle=34\n")
        (self.root / "nested").mkdir()
        (self.root / "nested" / "b.txt").write_text("needle=56\n")
        (self.root / ".env").write_text("needle=SECRET_FIXTURE\n")
        (self.root / "link.txt").symlink_to(self.outside / "secret.txt")
        os.link(self.outside / "secret.txt", self.root / "hard.txt")
        found = self._call_tool("search_files", {"query": "needle"})
        self.assertTrue(found["ok"], found)
        self.assertEqual(len(found["matches"]), 3)
        self.assertEqual(sorted(m["line_number"] for m in found["matches"]), [1, 1, 3])
        self.assertNotIn("SECRET_FIXTURE", json.dumps(found))
        escaped = self._call_tool("search_files", {"query": "TOP_SECRET"})
        self.assertTrue(escaped["ok"], escaped)
        self.assertEqual(escaped["matches"], [])
        regex = self._call_tool("search_files", {"query": r"needle=[0-9]+", "regex": True, "max_results": 1})
        self.assertTrue(regex["ok"], regex)
        self.assertEqual(len(regex["matches"]), 1)
        self.assertTrue(regex["truncated"])
        self.assertFalse(self._call_tool("search_files", {"query": "secret", "path": str(self.outside)})["ok"])
        self.assertFalse(self._call_tool("search_files", {"query": "[", "regex": True})["ok"])

    def test_move_to_trash_only_fixture(self) -> None:
        src = self.root / "discard.txt"
        src.write_text("fixture to trash")
        result = self._call_tool("move_to_trash", {"path": str(src)})
        self.assertTrue(result["ok"], result)
        self.assertFalse(src.exists())
        matches = [p for p in self.trash_dir.iterdir() if p.is_file() and p.read_text() == "fixture to trash"]
        self.assertEqual(len(matches), 1)
        src.write_text("second fixture")
        duplicate = self._call_tool("move_to_trash", {"path": str(src)})
        self.assertTrue(duplicate["ok"], duplicate)
        self.assertFalse(src.exists())
        self.assertEqual({p.read_text() for p in self.trash_dir.iterdir() if p.is_file()}, {"fixture to trash", "second fixture"})
        self.assertFalse(self._call_tool("move_to_trash", {"path": str(self.outside / "secret.txt")})["ok"])
        (self.root / "dir").mkdir()
        self.assertFalse(self._call_tool("move_to_trash", {"path": "dir"})["ok"])
        self.assertTrue((self.root / "dir").is_dir())

    def test_default_trash_permission_denied_preserves_file(self) -> None:
        from unittest.mock import patch
        src = self.root / "permission-fixture.txt"
        src.write_text("fixture remains untouched")
        real_mkdir = Path.mkdir
        def deny_system_trash(path, *args, **kwargs):
            if path == Path.home() / ".Trash":
                raise PermissionError(1, "Operation not permitted")
            return real_mkdir(path, *args, **kwargs)
        # Never open or write the real user's Trash during tests.
        with patch.object(Path, "mkdir", deny_system_trash):
            result = self._call_tool("move_to_trash", {"path": str(src)})
        self.assertFalse(result["ok"], result)
        self.assertTrue(result["permission_denied"])
        self.assertEqual(result["destination_type"], "macos_trash")
        self.assertEqual(src.read_text(), "fixture remains untouched")

    def test_workspace_command_profile(self) -> None:
        for cmd in ("mkdir demo", "touch demo/x.txt", "cp demo/x.txt demo/y.txt", "mv demo/y.txt demo/z.txt"):
            self.assertTrue(self._call_tool("run_command", {"cmd": cmd})["ok"], cmd)
        self.assertTrue((self.root / "demo" / "z.txt").is_file())
        self.assertFalse((self.root / "demo" / "y.txt").exists())
        for cmd in ("cp demo/x.txt demo/z.txt", "mv demo/x.txt demo/z.txt",
                    "cp demo/x.txt ../outside/nope", "touch ../outside/nope",
                    "mkdir ../outside/nope", "rm demo/z.txt", "bash -c 'echo no'",
                    "sh -c 'echo no'", "python3 -c 'print(42)'", "pwd; echo ok"):
            with self.subTest(cmd=cmd):
                self.assertFalse(self._call_tool("run_command", {"cmd": cmd})["ok"])
        self.assertFalse((self.outside / "nope").exists())
        # Unquoted shell operators are rejected; quoted operators are literal.
        unquoted = self._call_tool("run_command", {"cmd": "echo marker; touch should_not_exist"})
        self.assertFalse(unquoted["ok"])
        literal = self._call_tool("run_command", {"cmd": "echo 'marker; touch should_not_exist'"})
        self.assertTrue(literal["ok"], literal)
        self.assertEqual(literal["stdout"].strip(), "marker; touch should_not_exist")
        self.assertFalse((self.root / "should_not_exist").exists())


    def test_turbo_commands_and_limits(self) -> None:
        a, b = self.root / "one.txt", self.root / "two.txt"
        a.write_text("z\na\na\n")
        b.write_text("z\nb\n")
        def cmd(command):
            result = self._call_tool("run_command", {"cmd": command})
            self.assertTrue(result["ok"], result)
            return result
        st = json.loads(cmd("stat one.txt")["stdout"])
        self.assertEqual(st["size_bytes"], a.stat().st_size)
        self.assertEqual(cmd("sha256 one.txt")["stdout"].strip(), hashlib.sha256(a.read_bytes()).hexdigest())
        self.assertEqual(cmd("sort one.txt")["stdout"], "a\na\nz\n")
        self.assertEqual(cmd("uniq one.txt")["stdout"], "z\na\n")
        self.assertIn("+b", cmd("diff one.txt two.txt")["stdout"])
        self.assertTrue(cmd("touch writable.txt")["ok"])
        for command in ("stat -f one.txt", "sha256 ../outside/secret.txt", "sort one.txt two.txt",
                        "diff one.txt", "uniq one.txt | cat", "python3 -c 'print(42)'"):
            self.assertFalse(self._call_tool("run_command", {"cmd": command})["ok"], command)
        (self.root / "big.txt").write_text("A" * 1025)
        self.assertFalse(self._call_tool("run_command", {"cmd": "sha256 big.txt"})["ok"])
        result = self._call_tool("run_command", {"cmd": "sleep 2", "timeout_sec": 12})
        self.assertFalse(result["ok"], result)
        self.assertTrue(result["timed_out"], result)
        result = cmd("echo " + "B"*2048)
        self.assertTrue(result["truncated"])
        batch = self._call_tool("batch_commands", {"commands": ["echo " + "B"*700, "echo " + "C"*700]})
        self.assertTrue(batch["ok"], batch)
        self.assertLessEqual(sum(len(r["stdout"].encode()) + len(r["stderr"].encode()) for r in batch["results"]), 1024)

    def test_capability_read_denied(self) -> None:
        f = self.root / "file.txt"
        f.write_text("secret fixture")
        for name, args in (
            ("read_file", {"path": f.name}), ("list_dir", {"path": "."}), ("search_files", {"query": "secret"}),
            ("edit_file", {"paths": [f.name], "search": "secret", "replacement": "changed"}),
            ("agy_run", {"prompt": "fixture"}), ("agy_usage", {}),
        ):
            self.assertFalse(self._call_tool(name, args)["ok"], name)
        for command in ("cat file.txt", "ls", "head file.txt", "tail file.txt", "wc file.txt",
                        "cp file.txt copy.txt", "mv file.txt move.txt", "stat file.txt", "sha256 file.txt",
                        "sort file.txt", "uniq file.txt", "diff file.txt file.txt"):
            self.assertFalse(self._call_tool("run_command", {"cmd": command})["ok"], command)
        self.assertTrue(self._call_tool("write_file", {"path": "new.txt", "content": "allowed"})["ok"])
        self.assertEqual(f.read_text(), "secret fixture")
        self.assertFalse((self.root / "copy.txt").exists())
        self.assertFalse((self.root / "move.txt").exists())

    def test_capability_write_denied(self) -> None:
        f = self.root / "file.txt"
        f.write_text("fixture")
        for name, args in (
            ("write_file", {"path": f.name, "content": "changed"}),
            ("edit_file", {"paths": [f.name], "search": "fixture", "replacement": "changed", "dry_run": False}),
            ("move_to_trash", {"path": f.name}), ("agy_usage", {}),
        ):
            self.assertFalse(self._call_tool(name, args)["ok"], name)
        for command in ("touch new.txt", "mkdir newdir", "cp file.txt copy.txt", "mv file.txt move.txt"):
            self.assertFalse(self._call_tool("run_command", {"cmd": command})["ok"], command)
        self.assertTrue(self._call_tool("read_file", {"path": f.name})["ok"])
        self.assertTrue(self._call_tool("run_command", {"cmd": "sha256 file.txt"})["ok"])
        self.assertEqual(f.read_text(), "fixture")
        self.assertEqual(list(self.trash_dir.iterdir()), [])

    def test_capability_commands_browser_trash_denied(self) -> None:
        f = self.root / "file.txt"
        f.write_text("fixture")
        for name, args in (
            ("run_command", {"cmd": "echo not run"}), ("batch_commands", {"commands": ["echo not run"]}),
            ("system_status", {}), ("agy_usage", {}),
            ("run_isolated_browser", {"url": "https://example.com"}), ("move_to_trash", {"path": f.name}),
        ):
            self.assertFalse(self._call_tool(name, args)["ok"], name)
        self.assertTrue(self._call_tool("read_file", {"path": f.name})["ok"])
        self.assertTrue(self._call_tool("write_file", {"path": f.name, "content": "allowed"})["ok"])
        self.assertEqual(f.read_text(), "allowed")
        self.assertEqual(list(self.trash_dir.iterdir()), [])

    def test_runtime_settings_unknown_keys_and_private_mode(self) -> None:
        from unittest.mock import patch
        runtime = self.outside / "runtime.json"
        good = {"allowed_roots": [str(self.root)], "command_profile": "workspace", "agy_enabled": False}
        runtime.write_text(json.dumps(good))
        runtime.chmod(0o600)
        with patch.object(server, "RUNTIME_SETTINGS", runtime):
            self.assertEqual(server._read_runtime_settings(), good)
            caps = {key: True for key in server.CAPABILITY_KEYS}
            expanded = {**good, "capabilities": caps, "command_profile": "turbo", "max_command_timeout": 1,
                        "max_output_bytes": 1024, "max_file_read_bytes": 10_000_000}
            runtime.write_text(json.dumps(expanded))
            self.assertEqual(server._read_runtime_settings(), expanded)
            for invalid in ({"capabilities": None}, {"capabilities": {"commands": True}},
                            {"capabilities": {**caps, "admin": True}}, {"capabilities": {**caps, "file_read": 1}},
                            {"max_command_timeout": 0}, {"max_command_timeout": True}, {"max_command_timeout": 601},
                            {"max_output_bytes": 1023}, {"max_output_bytes": 1_000_001},
                            {"max_file_read_bytes": 10_000_001}, {"max_file_read_bytes": 1023},
                            {"max_file_read_bytes": "1024"}):
                runtime.write_text(json.dumps({**good, **invalid}))
                with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                    server._read_runtime_settings()
            callbacks = {**good, "allow_native_loopback_callbacks": True, "oauth_redirect_uris": [self.custom_callback, "https://client.example.org/oauth/callback"]}
            runtime.write_text(json.dumps(callbacks))
            self.assertEqual(server._read_runtime_settings(), callbacks)
            unsafe = ["https://*.example.org/callback", "https://user@example.org/callback",
                      "https://example.org/callback#fragment", "https://example.org/callback?foo=1",
                      "https://example.org/a/../callback", "https://example.org/a/%2fcallback",
                      "https://example.org/a/%0Acallback", "http://example.org:44219/callback",
                      "http://127.0.0.1/callback", "http://127.0.0.1:44219", 123]
            for uri in unsafe:
                runtime.write_text(json.dumps({**good, "oauth_redirect_uris": [uri]}))
                with self.subTest(uri=uri), self.assertRaises(ValueError):
                    server._read_runtime_settings()
            for bad in ({**good, "allow_native_loopback_callbacks": 1}, {**good, "unknown_setting": True}, {**good, "agy_enabled": "false"},
                        {**good, "command_profile": "anything"}, {**good, "allowed_roots": ["relative"]}):
                runtime.write_text(json.dumps(bad))
                with self.assertRaises(ValueError):
                    server._read_runtime_settings()
            runtime.write_text(json.dumps(good))
            runtime.chmod(0o644)
            with self.assertRaises(ValueError):
                server._read_runtime_settings()

    def test_invalid_command_profile_rejected(self) -> None:
        with self.assertRaises(ValueError):
            server.build_app({**self.config, "command_profile": "unrecognized-profile"})

    def test_restricted_command_profile(self) -> None:
        self.assertTrue(self._call_tool("run_command", {"cmd": "pwd"})["ok"])
        self.assertFalse(self._call_tool("run_command", {"cmd": "mkdir forbidden"})["ok"])
        self.assertFalse((self.root / "forbidden").exists())

    def test_private_paths_links_and_script_denial(self) -> None:
        secret = self.root / ".env"
        secret.write_text("SENSITIVE_FIXTURE")
        (self.root / ".env.local").write_text("SENSITIVE_FIXTURE")
        git_dir = self.root / ".git"
        git_dir.mkdir()
        (git_dir / "config").write_text("SENSITIVE_FIXTURE")
        (self.root / "symlink").symlink_to(self.outside, target_is_directory=True)
        os.link(self.outside / "secret.txt", self.root / "hard.txt")
        script = self.root / "script.sh"
        script.write_text("#!/bin/sh\necho SHOULD_NOT_RUN\n")
        script.chmod(0o700)
        bridge = Path(server.__file__).resolve().parent
        with self.assertRaises(PermissionError):
            server._resolve_allowed_path(str(Path(server.__file__).resolve()), [self.root])
        self.assertEqual(server._resolve_allowed_path(str(bridge / "server.py"), [bridge]), bridge / "server.py")
        with self.assertRaises(PermissionError):
            server._resolve_allowed_path(str(bridge / "server.py"), [bridge], write=True)
        with self.assertRaises(PermissionError):
            server._resolve_allowed_path(str(bridge / ".env"), [bridge])
        for path in (".env", ".env.local", ".git/config", "symlink/secret.txt", "hard.txt", "../outside/secret.txt"):
            with self.subTest(path=path):
                self.assertFalse(self._call_tool("read_file", {"path": path})["ok"])
                self.assertFalse(self._call_tool("run_command", {"cmd": "cat " + str(path)})["ok"])
                self.assertFalse(self._call_tool("edit_file", {"paths": [path], "search": "TOP", "replacement": "oops", "dry_run": False})["ok"])
                self.assertFalse(self._call_tool("move_to_trash", {"path": path})["ok"])
                self.assertFalse(self._call_tool("write_file", {"path": path, "content": "oops"})["ok"])
        for cmd in ("./script.sh", "sh script.sh", "bash script.sh", "env sh script.sh", "chmod +x script.sh", "source script.sh"):
            self.assertFalse(self._call_tool("run_command", {"cmd": cmd})["ok"], cmd)
        self.assertEqual((self.outside / "secret.txt").read_text(), "TOP_SECRET")
        self.assertEqual(secret.read_text(), "SENSITIVE_FIXTURE")


if __name__ == "__main__":
    unittest.main(verbosity=2)
