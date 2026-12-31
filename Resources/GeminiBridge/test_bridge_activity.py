"""Isolated telemetry tests: no real OAuth state, credentials, or AGY invocation."""
from __future__ import annotations

import asyncio
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import tempfile
import types
import unittest
from urllib.parse import parse_qs, urlparse

from bridge_activity import BridgeActivity, MAX_REQUEST_COPY, _safe_name


class BridgeActivityTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name).resolve()
        self.path = self.root / "bridge_activity.json"
        self.token = "static-credential-for-activity-test-only"
        self.oauth = b"gma_activity-test-bearer-never-written"
        self.client_id = "oauth-client-raw-id-fixture"
        self.store = types.SimpleNamespace(
            access_tokens={hashlib.sha256(self.oauth).hexdigest(): {"client_id": self.client_id}},
            clients={self.client_id: {"approved": True, "client_name": "Codex CLI"}},
        )
        self.activity = BridgeActivity(self.path, self.token)

    async def asyncTearDown(self):
        self.temp.cleanup()

    async def request(self, tool="read_file", result=None, bearer=None, sse=False, payload=None, gate=None):
        if result is None:
            result = {"jsonrpc":"2.0", "id":17, "result":{"structuredContent":{"ok":True, "private":"DO_NOT_PERSIST_RESULT"}, "isError":False}}
        body = payload or json.dumps({"jsonrpc":"2.0", "id":17, "method":"tools/call", "params":{"name":tool,"arguments":{"path":"DO_NOT_PERSIST_PATH","prompt":"DO_NOT_PERSIST_PROMPT"}}}).encode()
        body_parts = [body[:8], body[8:]]
        out = []
        async def receive():
            part = body_parts.pop(0)
            return {"type":"http.request", "body":part, "more_body":bool(body_parts)}
        async def send(message):
            out.append(message)
        async def app(scope, recv, sender):
            forwarded = bytearray()
            while True:
                msg = await recv(); forwarded.extend(msg["body"])
                if not msg.get("more_body"): break
            self.assertEqual(forwarded, body)
            if gate:
                gate[0].set()
                await gate[1].wait()
            response = json.dumps(result).encode()
            if sse:
                response = b"event: message\ndata: " + response + b"\n\n"
            await sender({"type":"http.response.start", "status":200, "headers":[(b"content-type", b"text/event-stream" if sse else b"application/json")]})
            await sender({"type":"http.response.body", "body":response[:10], "more_body":True})
            await sender({"type":"http.response.body", "body":response[10:]})
        await self.activity.observe(app, {"type":"http","method":"POST","path":"/mcp"}, receive, send, self.store, bearer or self.oauth)
        return out

    def snapshot(self):
        return json.loads(self.path.read_text())

    async def test_inflight_and_success_no_sensitive_values(self):
        gate = (asyncio.Event(), asyncio.Event())
        task = asyncio.create_task(self.request(sse=True, gate=gate))
        await asyncio.wait_for(gate[0].wait(), 2)
        current = self.snapshot()
        self.assertEqual(len(current["active"]), 1)
        client = current["clients"][0]
        self.assertEqual(client["name"], "Codex CLI")
        self.assertEqual(client["kind"], "oauth")
        self.assertEqual(current["active"][0]["client_id"], client["id"])
        self.assertEqual(current["active"][0]["tool"], "read_file")
        gate[1].set()
        await task
        data = self.snapshot()
        self.assertEqual(data["active"], [])
        self.assertEqual(data["recent"][0]["outcome"], "success")
        self.assertGreaterEqual(data["recent"][0]["duration_ms"], 0)
        text = self.path.read_text()
        for private in (self.token, self.oauth.decode(), self.client_id, "DO_NOT_PERSIST"):
            self.assertNotIn(private, text)
        self.assertEqual(stat.S_IMODE(self.path.stat().st_mode), 0o600)
        self.assertEqual(self.activity._identity(self.store, self.oauth)[0], client["id"])

    async def test_concurrent_clients_failure_and_unknown(self):
        result = {"jsonrpc":"2.0", "id":17, "result":{"structuredContent":{"ok":False}}}
        unknown = {"jsonrpc":"2.0", "id":17, "result":{"content":[]}}
        gates = [(asyncio.Event(), asyncio.Event()) for _ in range(2)]
        tasks = [asyncio.create_task(self.request("run_command", result, self.oauth, gate=gates[0])),
                 asyncio.create_task(self.request("system_status", unknown, self.token.encode(), gate=gates[1]))]
        await asyncio.wait_for(asyncio.gather(*(g[0].wait() for g in gates)), 2)
        self.assertEqual(len(self.snapshot()["active"]), 2)
        for gate in gates: gate[1].set()
        await asyncio.gather(*tasks)
        data = self.snapshot()
        self.assertEqual({c["kind"] for c in data["clients"]}, {"oauth", "local"})
        self.assertEqual({r["tool"]:r["outcome"] for r in data["recent"]}, {"run_command":"failure", "system_status":"unknown"})

    async def test_unknown_name_large_request_and_cancel(self):
        await self.request("sk-private-injected-as-tool")
        self.assertEqual(self.snapshot()["recent"][0]["tool"], "unknown_tool")
        huge = json.dumps({"jsonrpc":"2.0","id":17,"method":"tools/call","params":{"name":"write_file","arguments":{"content":"x"*(MAX_REQUEST_COPY+1)}}}).encode()
        await self.request(payload=huge)
        self.assertEqual(len(self.snapshot()["recent"]), 1)
        gate = (asyncio.Event(), asyncio.Event())
        task = asyncio.create_task(self.request(gate=gate))
        await asyncio.wait_for(gate[0].wait(), 2)
        task.cancel()
        with self.assertRaises(asyncio.CancelledError): await task
        data = self.snapshot()
        self.assertEqual(data["active"], [])
        self.assertEqual(data["recent"][0]["outcome"], "unknown")
        for name in (self.oauth.decode(), self.token, "key@private.com", "password secret", "/private/path"):
            self.assertEqual(_safe_name(name, (self.token, self.oauth.decode())), "Custom MCP client")

    async def test_symlink_not_overwritten(self):
        target = self.root / "unrelated.txt"
        target.write_text("unrelated sentinel")
        self.path.unlink()
        self.path.symlink_to(target)
        await self.request()
        self.assertTrue(self.path.is_symlink())
        self.assertEqual(target.read_text(), "unrelated sentinel")


class RealMCPActivityTest(unittest.TestCase):
    def test_authorized_oauth_request_observed_in_actual_fastmcp(self):
        import test_server
        fixture = test_server.GeminiMacMcpTests("test_oauth21_discovery_dcr_pkce_flow")
        fixture.setUp()
        try:
            os.chmod(fixture.outside, 0o700)
            path = fixture.outside / "bridge_activity.json"
            unauthorized = fixture.client.post(fixture.base_url, headers=fixture._headers(None), json={"jsonrpc":"2.0","id":11,"method":"tools/call","params":{"name":"system_status"}})
            self.assertEqual(unauthorized.status_code, 401)
            if path.exists():
                initial = json.loads(path.read_text())
                self.assertEqual(initial["clients"], [])
                self.assertEqual(initial["active"], [])
                self.assertEqual(initial["recent"], [])
            redirect = fixture.custom_callback
            reg = fixture.client.post(f"{fixture.base_http}/register",json={"client_name":"Codex Test", "redirect_uris":[redirect],"token_endpoint_auth_method":"none"})
            self.assertEqual(reg.status_code, 201)
            cid = reg.json()["client_id"]
            verifier, challenge = test_server._pkce_pair()
            page = fixture.client.get(f"{fixture.base_http}/authorize",params={"response_type":"code","client_id":cid,"redirect_uri":redirect,"code_challenge":challenge,"code_challenge_method":"S256","resource":fixture.base_url})
            nonce = re.search(r'name="nonce" value="([^"]+)"', page.text).group(1)
            approved = fixture.client.post(f"{fixture.base_http}/authorize",data={"nonce":nonce,"owner_secret":fixture.owner_pw},follow_redirects=False)
            code = parse_qs(urlparse(approved.headers["location"]).query)["code"][0]
            grant = fixture.client.post(f"{fixture.base_http}/token",data={"grant_type":"authorization_code","code":code,"client_id":cid,"redirect_uri":redirect,"code_verifier":verifier,"resource":fixture.base_url})
            token = grant.json()["access_token"]
            result = fixture._rpc("tools/call",{"name":"run_command","arguments":{"cmd":"echo TELEMETRY_PRIVATE_ARGUMENT"}}, token=token, req_id=1234)
            self.assertIn("result", result)
            # OAuth authentication alone is no longer host command permission.
            self.assertFalse(result["result"]["structuredContent"]["ok"])
            # Request completion is finalized after the last response body is
            # sent; wait briefly for atomic snapshot (without rerunning tool).
            import time
            for _ in range(50):
                data = json.loads(path.read_text())
                if data["recent"]: break
                time.sleep(.01)
            self.assertEqual(data["clients"][0]["name"], "Codex Test")
            self.assertEqual(data["recent"][0]["tool"], "run_command")
            self.assertEqual(data["recent"][0]["outcome"], "failure")
            text = path.read_text()
            for forbidden in (token, cid, code, fixture.token, fixture.owner_pw, "TELEMETRY_PRIVATE_ARGUMENT"):
                self.assertNotIn(forbidden,text)
        finally:
            fixture.tearDown()


if __name__ == "__main__":
    unittest.main()
