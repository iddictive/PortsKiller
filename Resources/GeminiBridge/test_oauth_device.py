"""Isolated RFC 8628 candidate checks. Uses fixture-only credentials and state.

The production server does not yet enable/provision device clients. These
checks intentionally mount the candidate store, never the live host.
"""
from __future__ import annotations

import re
import tempfile
import time
import unittest
from pathlib import Path

import httpx
from starlette.requests import Request

from bridge_activity import authenticated_identity, eligible_oauth_clients
from oauth_proxy import DEVICE_GRANT, OAuth21Store, handle_oauth_request


class OAuthDeviceCandidateTests(unittest.IsolatedAsyncioTestCase):
    origin = "https://fixture.example.test"
    owner = "fixture-owner-only-not-a-live-secret"
    static = "fixture-static-only-not-a-live-secret"

    async def asyncSetUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="own-device-fixture-")
        self.state = Path(self.tmp.name) / "oauth.json"
        self.store = self.new_store(True)
        async def application(scope, receive, send):
            response = await handle_oauth_request(self.store, Request(scope, receive))
            await response(scope, receive, send)
        self.client = httpx.AsyncClient(transport=httpx.ASGITransport(app=application), base_url=self.origin)

    async def asyncTearDown(self):
        await self.client.aclose()
        self.tmp.cleanup()

    def new_store(self, enabled):
        return OAuth21Store(self.owner, self.static, self.state, self.origin,
                            allowed_redirect_uris=[], allow_device_authorization=enabled)

    def provision(self, label="Fixture cloud client"):
        status, registration = self.store.provision_device_client(label)
        self.assertEqual(status, 201)
        return {k:registration[k] for k in ("client_id", "client_secret")}

    async def start(self, client):
        result = await self.client.post("/device_authorization", data={**client, "resource": self.origin+"/mcp"})
        self.assertEqual(result.status_code, 200)
        return result.json()

    async def poll(self, client, device, *, ready=True):
        # Avoid a real wait. The production monotonic interval check itself is
        # exercised separately with the unmodified initial next_poll.
        if ready:
            from oauth_proxy import _sha256_hex
            record = self.store.device_pending.get(_sha256_hex(device["device_code"]))
            if record is not None:
                record["next_poll"] = time.monotonic() - 1
        return await self.client.post("/token", data={**client, "grant_type": DEVICE_GRANT,
                                                        "device_code": device["device_code"]})

    def nonce(self, page):
        match = re.search(r"name='nonce' value='([^']+)'", page.text)
        self.assertIsNotNone(match)
        return match.group(1)

    async def lookup(self, device):
        page = await self.client.get("/device")
        self.assertEqual(page.status_code, 200)
        cookie = page.headers.get("set-cookie", "").lower()
        self.assertTrue(all(x in cookie for x in ("secure", "httponly", "samesite=strict", "path=/device")))
        self.assertEqual(page.headers["cache-control"], "no-store")
        self.assertEqual(page.headers["referrer-policy"], "no-referrer")
        response = await self.client.post("/device", data={"stage":"lookup", "nonce":self.nonce(page),
            "user_code":device["user_code"], "owner_secret":self.owner}, headers={"Origin":self.origin})
        self.assertEqual(response.status_code, 200)
        self.assertIn("Fixture cloud client", response.text)
        self.assertIn(device["user_code"], response.text)
        return response

    async def decide(self, page, action):
        return await self.client.post("/device", data={"stage":"decision", "nonce":self.nonce(page),
            "decision":action}, headers={"Origin":self.origin})

    async def test_disabled_default_and_non_tls_origin(self):
        self.store=self.new_store(False)
        self.assertEqual(self.store.provision_device_client("Fixture")[0], 403)
        metadata=(await self.client.get("/.well-known/oauth-authorization-server")).json()
        self.assertNotIn("device_authorization_endpoint", metadata)
        self.assertNotIn(DEVICE_GRANT,metadata["grant_types_supported"])
        self.assertEqual((await self.client.get("/device")).status_code,404)
        with self.assertRaises(ValueError):
            OAuth21Store(self.owner,self.static,public_base_url="http://127.0.0.1:12345",allow_device_authorization=True)

    async def test_exact_confidential_client_and_one_time_owner_decision(self):
        client=self.provision()
        other=self.provision("Fixture other client")
        self.assertFalse(eligible_oauth_clients(self.store,self.static.encode()))
        meta=(await self.client.get("/.well-known/oauth-authorization-server")).json()
        self.assertEqual(meta["device_authorization_endpoint"],self.origin+"/device_authorization")
        self.assertEqual((await self.client.post("/register",json={"client_name":"remote", "redirect_uris":[]})).status_code,400)
        self.assertEqual((await self.client.post("/device_authorization",data={**client,"client_secret":"wrong"})).status_code,401)
        self.assertEqual((await self.client.post("/device_authorization",data={**client,"resource":"https://wrong.test/mcp"})).status_code,400)
        device=await self.start(client)
        self.assertEqual((await self.client.post("/device_authorization",data=client)).status_code,429)
        self.assertEqual((await self.poll(other,device,ready=False)).json()["error"],"invalid_grant")
        self.assertEqual((await self.poll(client,device,ready=False)).json()["error"],"slow_down")
        self.assertEqual((await self.poll(client,device)).json()["error"],"authorization_pending")
        page=await self.lookup(device)
        self.assertEqual((await self.poll(client,device)).json()["error"],"authorization_pending")
        approved=await self.decide(page,"approve")
        self.assertEqual(approved.status_code,200)
        result=await self.poll(client,device)
        self.assertEqual(result.status_code,200)
        tokens=result.json()
        self.assertEqual((await self.poll(client,device)).json()["error"],"invalid_grant")
        self.assertEqual((await self.decide(page,"approve")).status_code,400)
        self.assertTrue(self.store.is_valid_bearer(tokens["access_token"].encode(),allow_static=False))
        identity=authenticated_identity(self.store,tokens["access_token"].encode(),self.static.encode())
        self.assertEqual(identity[2],"oauth")
        self.assertEqual([x["alias"] for x in eligible_oauth_clients(self.store,self.static.encode())],[identity[0]])
        persisted=self.state.read_text()
        for secret in (client["client_secret"],device["device_code"],tokens["access_token"],tokens["refresh_token"],self.owner,self.static):
            self.assertNotIn(secret,persisted)
        self.assertEqual(self.state.stat().st_mode & 0o777,0o600)
        self.store=self.new_store(True)
        self.assertTrue(self.store.is_valid_bearer(tokens["access_token"].encode(),allow_static=False))
        refresh=await self.client.post("/token",data={**client,"grant_type":"refresh_token","refresh_token":tokens["refresh_token"]})
        self.assertEqual(refresh.status_code,200)
        new=refresh.json()
        self.assertTrue(self.store.is_valid_bearer(new["access_token"].encode(),allow_static=False))
        replay=await self.client.post("/token",data={**client,"grant_type":"refresh_token","refresh_token":tokens["refresh_token"]})
        self.assertEqual(replay.status_code,400)
        self.assertFalse(self.store.is_valid_bearer(tokens["access_token"].encode(),allow_static=False))
        self.assertFalse(self.store.is_valid_bearer(new["access_token"].encode(),allow_static=False))
        self.assertTrue(self.store.disconnect_client(client["client_id"]))
        self.assertFalse(self.store.is_device_client(client["client_id"]))
        self.assertEqual((await self.client.post("/device_authorization",data=client)).status_code,401)

    async def test_host_origin_password_nonce_and_denial(self):
        client=self.provision()
        device=await self.start(client)
        self.assertEqual((await self.client.get("https://wrong.test/device")).status_code,400)
        self.assertEqual((await self.client.get("/device?user_code=x")).status_code,400)
        page=await self.client.get("/device")
        payload={"stage":"lookup","nonce":self.nonce(page),"user_code":device["user_code"],"owner_secret":self.owner}
        self.assertEqual((await self.client.post("/device",data=payload)).status_code,400)
        self.assertEqual((await self.client.post("/device",data={**payload,"owner_secret":"wrong"},headers={"Origin":self.origin})).status_code,403)
        self.assertEqual((await self.client.post("/device",data=payload,headers={"Origin":self.origin})).status_code,403)
        confirmed=await self.lookup(device)
        self.assertEqual((await self.decide(confirmed,"deny")).status_code,200)
        self.assertEqual((await self.poll(client,device)).json()["error"],"access_denied")
        self.assertFalse(eligible_oauth_clients(self.store,self.static.encode()))

    async def test_expiration_revocation_and_default_off_after_restart(self):
        from oauth_proxy import _sha256_hex
        client=self.provision()
        other=self.provision("Fixture other client")
        expired=await self.start(client)
        self.store.device_pending[_sha256_hex(expired["device_code"])]["exp"]=time.time()-1
        self.assertEqual((await self.poll(client,expired)).json()["error"],"expired_token")
        device=await self.start(client)
        self.assertEqual((await self.decide(await self.lookup(device),"approve")).status_code,200)
        result=await self.poll(client,device)
        self.assertEqual(result.status_code,200)
        tokens=result.json()
        self.store=self.new_store(False)
        self.assertFalse(self.store.is_valid_bearer(tokens["access_token"].encode(),allow_static=False))
        self.assertFalse(eligible_oauth_clients(self.store,self.static.encode()))
        self.store=self.new_store(True)
        self.assertTrue(self.store.is_valid_bearer(tokens["access_token"].encode(),allow_static=False))
        self.assertEqual((await self.client.post("/revoke",data={**client,"client_secret":"wrong","token":tokens["access_token"]})).status_code,401)
        self.assertEqual((await self.client.post("/revoke",data={**other,"token":tokens["access_token"]})).status_code,200)
        self.assertTrue(self.store.is_valid_bearer(tokens["access_token"].encode(),allow_static=False))
        self.assertEqual((await self.client.post("/revoke",data={**client,"token":tokens["refresh_token"]})).status_code,200)
        self.assertFalse(self.store.is_valid_bearer(tokens["access_token"].encode(),allow_static=False))
        self.assertEqual((await self.client.post("/token",data={**client,"grant_type":"refresh_token","refresh_token":tokens["refresh_token"]})).status_code,400)
        self.store=self.new_store(True)
        self.assertFalse(self.store.is_valid_bearer(tokens["access_token"].encode(),allow_static=False))

    async def test_pending_no_restart_replay(self):
        client=self.provision()
        device=await self.start(client)
        self.store=self.new_store(True)
        self.assertEqual((await self.poll(client,device)).json()["error"],"invalid_grant")
        self.assertFalse(eligible_oauth_clients(self.store,self.static.encode()))


class PublicDeviceProductionTests(unittest.TestCase):
    """Exercise the actual server app over a disposable loopback connection.

    The public Host simulates a TLS-terminating proxy; no external network.
    The authenticated owner route is the actual production middleware path.
    """
    public_origin="https://board.example.test"
    registration={"client_name":"Fixture Dot Cloud","grant_types":[DEVICE_GRANT,"refresh_token"],
                  "redirect_uris":[],"token_endpoint_auth_method":"none"}

    def setUp(self):
        import socket, threading, uvicorn, server
        from test_own_board import BoardHTTPTests
        self.f=BoardHTTPTests("test_actual_request_identity_owner_endpoint_and_oauth")
        self.f.setUp()
        self.f.uv.should_exit=True;self.f.thread.join(timeout=5)
        self.f.config.update(public_base_url=self.public_origin,allow_device_authorization=True)
        self.app,_=server.build_app(self.f.config)
        self.f.uv=uvicorn.Server(uvicorn.Config(self.app,host="127.0.0.1",port=self.f.port,log_level="error",access_log=False))
        self.f.thread=threading.Thread(target=self.f.uv.run,daemon=True);self.f.thread.start()
        end=time.monotonic()+5
        while time.monotonic()<end:
            try:
                with socket.create_connection(("127.0.0.1",self.f.port),timeout=.2):return
            except OSError:time.sleep(.05)
        self.fail("Fixture service unavailable")

    def tearDown(self):
        self.f.tearDown()

    def owner_request(self,data=None,token=None,headers=None):
        h=self.f.headers(token or self.f.static);h.update(headers or {})
        url=self.f.base+"/own/device-authorization"
        return self.f.client.get(url,headers=h) if data is None else self.f.client.post(url,headers=h,json=data)

    def public(self,path,data=None,json_data=None):
        kwargs={"headers":{"Host":"board.example.test"}}
        if data is not None:kwargs["data"]=data
        if json_data is not None:kwargs["json"]=json_data
        return self.f.client.post(self.f.base+path,**kwargs)

    def public_register(self):
        result=self.public("/register",json_data=self.registration)
        self.assertEqual(result.status_code,201)
        reg=result.json();self.assertNotIn("client_secret",reg)
        return {"client_id":reg["client_id"]}

    def start(self,client):
        result=self.public("/device_authorization",data=client)
        self.assertEqual(result.status_code,200)
        return result.json()

    def pair(self,client,code):
        from oauth_proxy import _sha256_hex
        current=self.owner_request().json();self.assertEqual(len(current["requests"]),1)
        pending=current["requests"][0]
        self.assertEqual(pending["client_id"],client["client_id"])
        self.assertEqual(pending["user_code"],code["user_code"])
        self.assertNotIn(code["device_code"],self.owner_request().text)
        exact={"action":"approve","request_id":pending["id"],"user_code":pending["user_code"],"expected_status":"pending"}
        return pending,exact

    def poll(self,client,device,ready=True):
        from oauth_proxy import _sha256_hex
        if ready:
            record=self.app.oauth_store.device_pending.get(_sha256_hex(device["device_code"]))
            if record is not None:record["next_poll"]=time.monotonic()-1
        return self.public("/token",data={**client,"grant_type":DEVICE_GRANT,"device_code":device["device_code"]})

    def test_public_native_pairing_scoped_access_and_disconnect(self):
        f=self.f
        closed=self.owner_request().json()
        self.assertTrue(closed["enabled"]); self.assertIsNone(closed["pairing_open_until"])
        self.assertEqual(self.public("/register",json_data=self.registration).json()["error"],"pairing_closed")
        self.assertEqual(self.owner_request({"action":"open_pairing"},headers={"Host":"board.example.test"}).status_code,401)
        self.assertEqual(self.owner_request({"action":"open_pairing"},headers={"X-Forwarded-For":"198.51.100.1"}).status_code,401)
        self.assertEqual(f.client.get(f.base+"/own/device-authorization").status_code,401)
        opened=self.owner_request({"action":"open_pairing"}).json()
        self.assertGreater(opened["pairing_open_until"],time.time())
        self.assertLessEqual(opened["pairing_open_until"],time.time()+300)
        bad={**self.registration,"redirect_uris":["https://evil.example"]}
        self.assertEqual(self.public("/register",json_data=bad).status_code,400)
        self.assertEqual(f.client.post(f.base+"/register",json=self.registration).status_code,400)
        client=self.public_register(); other=self.public_register()
        self.assertEqual(self.public("/device_authorization",data={**client,"client_secret":"unexpected"}).status_code,401)
        device=self.start(client)
        self.assertEqual(self.poll(other,device,ready=False).json()["error"],"invalid_grant")
        self.assertEqual(self.poll(client,device,ready=False).json()["error"],"slow_down")
        self.assertEqual(self.poll(client,device).json()["error"],"authorization_pending")
        pending,action=self.pair(client,device)
        self.assertEqual(self.owner_request({**action,"user_code":"BBBBB-BBBBB"}).status_code,409)
        self.assertEqual(self.owner_request({**action,"expected_status":"approved"}).status_code,409)
        self.assertEqual(self.owner_request(action).status_code,200)
        self.assertEqual(self.owner_request(action).status_code,409)
        self.assertEqual(self.owner_request({"action":"close_pairing"}).status_code,200)
        self.assertEqual(self.public("/device_authorization",data=other).json()["error"],"pairing_closed")
        result=self.poll(client,device);self.assertEqual(result.status_code,200)
        tokens=result.json();access=tokens["access_token"]
        self.assertEqual(self.poll(client,device).json()["error"],"invalid_grant")
        self.assertEqual(self.owner_request(token=access).status_code,403)
        allowed=f.workspace/"allowed";allowed.mkdir();first=allowed/"sample.txt";first.write_text("initial")
        otherfile=f.workspace/"outside.txt";otherfile.write_text("private")
        self.assertFalse(f.rpc(access,"board_list",{})["ok"])
        self.assertFalse(f.rpc(access,"read_file",{"path":str(first)})["ok"])
        alias=pending["alias"]
        policy_url=f.base+"/own/client-policy"
        def policy(payload=None):
            return f.client.post(policy_url,headers=f.headers(f.static),json=payload) if payload else f.client.get(policy_url,headers=f.headers(f.static))
        configured=f.endpoint({"action":"configure","expected_revision":0,"project_name":"Fixture","enabled":True,"client_aliases":[alias]})
        self.assertEqual(configured.status_code,200)
        self.assertTrue(f.rpc(access,"board_list",{})["ok"])
        self.assertFalse(f.rpc(access,"read_file",{"path":str(first)})["ok"])
        grant=policy({"action":"set","alias":alias,"capabilities":["metadata","file_read","file_write"],
              "roots":{"file_read":[str(allowed)],"file_write":[str(allowed)]},"expires_at":time.time()+600,"expected_revision":0})
        self.assertEqual(grant.status_code,200)
        self.assertEqual(f.rpc(access,"read_file",{"path":str(first)})["content"],"initial")
        self.assertTrue(f.rpc(access,"write_file",{"path":str(first),"content":"changed"})["ok"])
        self.assertFalse(f.rpc(access,"read_file",{"path":str(otherfile)})["ok"])
        self.assertFalse(f.rpc(access,"run_command",{"cmd":"echo forbidden"})["ok"])
        self.assertFalse(f.rpc(access,"take_screenshot",{})["ok"])
        self.assertEqual(first.read_text(),"changed")
        self.assertEqual(otherfile.read_text(),"private")
        refresh=self.public("/token",data={**client,"grant_type":"refresh_token","refresh_token":tokens["refresh_token"]})
        self.assertEqual(refresh.status_code,200)
        rotated=refresh.json()
        revoked=self.public("/revoke",data={**client,"token":rotated["refresh_token"]})
        self.assertEqual(revoked.status_code,200)
        self.assertFalse(self.app.oauth_store.is_valid_bearer(rotated["access_token"].encode(),allow_static=False))
        state=policy().json()
        disconnected=policy({"action":"disconnect","alias":alias,"expected_revision":state["policy"]["revision"],"board_revision":state["board_revision"]})
        self.assertEqual(disconnected.status_code,200)
        self.assertNotIn(alias,disconnected.json()["board_members"])
        self.assertNotIn(alias,disconnected.json()["policy"]["grants"])

    def test_public_storage_failure_and_bounded_registration(self):
        from unittest.mock import patch
        import oauth_proxy
        self.owner_request({"action":"open_pairing"})
        store=self.app.oauth_store
        # Failed registration leaves no persistent or in-memory client.
        old=set(store.clients)
        with patch.object(store,"_save",side_effect=OSError("fixture failure")):
            self.assertEqual(self.public("/register",json_data=self.registration).status_code,503)
        self.assertEqual(set(store.clients),old)
        client=self.public_register();device=self.start(client)
        pending,action=self.pair(client,device)
        self.assertEqual(self.owner_request(action).status_code,200)
        with patch.object(store,"_save",side_effect=OSError("fixture failure")):
            self.assertEqual(self.poll(client,device).status_code,503)
        self.assertFalse(store.clients[client["client_id"]]["approved"])
        self.assertFalse(store.access_tokens);self.assertFalse(store.refresh_tokens)
        self.assertEqual(self.poll(client,device).json()["error"],"invalid_grant")
        # Pairing expires before any new public authorization; stale public
        # registrations release capacity and never become approved identities.
        store._device_pairing_until=time.time()-1
        self.assertEqual(self.public("/register",json_data=self.registration).status_code,403)
        old_client=store.clients[client["client_id"]];old_client["created_at"]=time.time()-901
        store._prune();self.assertNotIn(client["client_id"],store.clients)
        self.owner_request({"action":"open_pairing"})
        self.assertEqual(self.public("/device_authorization",data=client).status_code,401)
        # Register budget is independently bounded (six attempts / minute).
        for _ in range(8):self.public("/register",json_data=self.registration)
        self.assertEqual(self.public("/register",json_data=self.registration).status_code,429)


if __name__=="__main__":
    unittest.main()
