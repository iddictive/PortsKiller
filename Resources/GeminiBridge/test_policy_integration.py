"""Actual HTTP/MCP integration: authenticated OAuth != host tool authorization."""
from __future__ import annotations

import logging
import socket
import threading
import time
import unittest

import uvicorn
import server
import test_own_board as fixture_module
from bridge_activity import client_alias
from own_client_policy import OWNClientPolicy, ClientPrincipal


class MCPPolicyIntegrationTests(unittest.TestCase):
    def setUp(self):
        self.f=fixture_module.BoardHTTPTests("test_actual_request_identity_owner_endpoint_and_oauth")
        self.f.setUp()
    def tearDown(self):
        self.f.tearDown()
    def alias(self,cid):
        return client_alias(self.f.static.encode(),b"oauth",cid.encode())
    def policy(self,data=None,token=None,headers=None):
        h=self.f.headers(token or self.f.static)
        h.update(headers or {})
        url=self.f.base+"/own/client-policy"
        return self.f.client.get(url,headers=h) if data is None else self.f.client.post(url,headers=h,json=data)
    def grant(self,alias,caps,roots,revision=0):
        return self.policy({"action":"set","alias":alias,"capabilities":caps,"roots":roots,
                            "expires_at":time.time()+600,"expected_revision":revision})
    def restart(self,**updates):
        f=self.f
        f.uv.should_exit=True;f.thread.join(timeout=5)
        self.assertFalse(f.thread.is_alive())
        f.config.update(updates)
        app,_=server.build_app(f.config)
        f.uv=uvicorn.Server(uvicorn.Config(app,host="127.0.0.1",port=f.port,log_level="error",access_log=False))
        f.thread=threading.Thread(target=f.uv.run,daemon=True);f.thread.start()
        deadline=time.monotonic()+5
        while time.monotonic()<deadline:
            try:
                with socket.create_connection(("127.0.0.1",f.port),timeout=.2):return
            except OSError:time.sleep(.05)
        self.fail("Fixture service unavailable")

    def test_real_clients_board_membership_and_exact_scoped_file_grant(self):
        f=self.f
        c1,t1=f.mint("Same self-reported name")
        c2,t2=f.mint("Same self-reported name")
        a1,a2=self.alias(c1),self.alias(c2)
        self.assertNotEqual(a1,a2)
        allowed=f.workspace/"allowed"; allowed.mkdir()
        other=f.workspace/"other"; other.mkdir()
        first=allowed/"first.txt"; first.write_text("ALLOWED_MARKER")
        second=other/"second.txt"; second.write_text("OTHER_MARKER")
        static=f.static
        # Static token is never accepted on the public/proxied route.
        self.assertEqual(self.policy(headers={"Host":"board.example.test"}).status_code,401)
        self.assertEqual(self.policy(headers={"X-Forwarded-Proto":"https"}).status_code,401)
        self.assertEqual(self.policy(token=t1).status_code,403)
        policy=self.policy().json()
        self.assertEqual(policy["policy"]["grants"],{})
        self.assertIsNone(policy["legacy_client_alias"])
        self.assertEqual({x["alias"] for x in policy["eligible_clients"]},{a1,a2})
        # Introspection allowed; tool calls, including metadata, not by OAuth alone.
        listed=f.client.post(f.base+"/mcp",headers=f.headers(t1),json={"jsonrpc":"2.0","id":91,"method":"tools/list"})
        self.assertEqual(listed.status_code,200)
        for token in (t1,t2):
            for name,args in (("read_file",{"path":str(first)}),("write_file",{"path":str(first),"content":"bad"}),
                              ("run_command",{"cmd":"echo forbidden"}),("agy_usage",{}),("agy_conversations",{}),
                              ("run_isolated_browser",{"url":"https://example.com"}),("system_status",{}),
                              ("gui_click",{"x":1,"y":1}),("board_list",{})):
                self.assertFalse(f.rpc(token,name,args)["ok"],name)
        self.assertEqual(first.read_text(),"ALLOWED_MARKER")
        # Explicit invitation grants board only, not host authority.
        board=f.endpoint({"action":"configure","expected_revision":0,"project_name":"Fixture","enabled":True,"client_aliases":[a1]})
        self.assertEqual(board.status_code,200)
        self.assertTrue(f.rpc(t1,"board_list",{})["ok"])
        self.assertFalse(f.rpc(t2,"board_list",{})["ok"])
        self.assertFalse(f.rpc(t1,"read_file",{"path":str(first)})["ok"])
        self.assertEqual(self.grant(a1,["commands"],{"commands":[str(allowed)]}).status_code,400)
        self.assertEqual(self.grant("a"*24,["metadata"],{}).status_code,403)
        self.assertEqual(self.grant(a1,["file_read"],{"file_read":[str(f.state)]}).status_code,400)
        payload={"action":"set","alias":a1,"capabilities":["file_read"],"roots":{"file_read":[str(allowed)]},
                 "expires_at":time.time()+600,"expected_revision":0}
        self.assertEqual(self.policy(payload,token=t1).status_code,403)
        granted=self.grant(a1,["metadata","file_read","file_write"],{"file_read":[str(allowed)],"file_write":[str(allowed)]})
        self.assertEqual(granted.status_code,200,granted.text)
        metadata=f.rpc(t1,"system_status",{})
        self.assertTrue(metadata["ok"])
        self.assertIn("disk_root",metadata)
        self.assertTrue({"hostname","python","agy_available","frontmost_app","git"}.isdisjoint(metadata))
        self.assertIn("hostname",f.rpc(static,"system_status",{}))
        self.assertEqual(f.rpc(t1,"read_file",{"path":str(first)})["content"],"ALLOWED_MARKER")
        # The actual descriptor operations receive only the selected root.
        self.assertFalse(f.rpc(t1,"read_file",{"path":str(second)})["ok"])
        self.assertFalse(f.rpc(t1,"read_file",{"path":"../other/second.txt"})["ok"])
        self.assertFalse(f.rpc(t1,"list_dir",{"path":str(f.workspace)})["ok"])
        self.assertFalse(f.rpc(t1,"search_files",{"path":str(f.workspace),"query":"OTHER_MARKER"})["ok"])
        self.assertFalse(f.rpc(t1,"search_files",{"query":"OTHER_MARKER"})["matches"])
        self.assertTrue(f.rpc(t1,"write_file",{"path":str(first),"content":"ALLOWED_NEW"})["ok"])
        self.assertFalse(f.rpc(t1,"write_file",{"path":str(second),"content":"DENIED"})["ok"])
        self.assertFalse(f.rpc(t1,"edit_file",{"paths":[str(first),str(second)],"search":"ALLOWED","replacement":"BAD","dry_run":False})["ok"])
        self.assertEqual(first.read_text(),"ALLOWED_NEW")
        self.assertEqual(second.read_text(),"OTHER_MARKER")
        self.assertFalse(f.rpc(t1,"move_to_trash",{"path":str(first)})["ok"])
        self.assertFalse(f.rpc(t2,"read_file",{"path":str(first)})["ok"])
        self.assertTrue(f.rpc(static,"read_file",{"path":str(second)})["ok"])
        # An out-of-band policy file with unsupported grants still cannot execute
        # commands, AGY, GUI or the shared browser profile.
        store=OWNClientPolicy(f.state/"own_client_policy.json")
        caps={"commands","file_read","file_write","trash","agy","browser"}
        roots={key:[str(allowed)] for key in ("commands","file_read","file_write","trash","agy")}
        store.set_grant(ClientPrincipal("owner",True),a1,caps,roots,time.time()+600,1,
                        eligible_aliases={a1,a2},host_roots=[f.workspace])
        for name,args in (("run_command",{"cmd":"echo forbidden"}),("agy_run",{"prompt":"deny"}),("agy_usage",{}),
                          ("run_isolated_browser",{"url":"https://example.com"}),("take_screenshot",{}),("native_observe",{})):
            self.assertFalse(f.rpc(t1,name,args)["ok"],name)
        revoked=self.policy({"action":"revoke","alias":a1,"expected_revision":2})
        self.assertEqual(revoked.status_code,200)
        self.assertFalse(f.rpc(t1,"read_file",{"path":str(first)})["ok"])
        self.assertTrue(f.rpc(t1,"board_list",{})["ok"])

    def test_client_disconnect_revokes_every_access_layer_and_survives_restart(self):
        f=self.f
        c1,t1=f.mint("Same name"); c2,t2=f.mint("Same name")
        a1,a2=self.alias(c1),self.alias(c2)
        board=f.endpoint({"action":"configure","expected_revision":0,"project_name":"Fixture","enabled":True,"client_aliases":[a1,a2]}).json()["board"]
        self.assertEqual(self.grant(a1,["metadata"],{}).status_code,200)
        self.assertEqual(self.grant(a2,["metadata"],{},revision=1).status_code,200)
        self.restart(own_legacy_client_alias=a1)
        state=self.policy().json(); self.assertEqual(state["board_members"],[a1,a2]); self.assertTrue(state["board_enabled"])
        payload={"action":"disconnect","alias":a1,"expected_revision":state["policy"]["revision"],"board_revision":state["board_revision"]}
        self.assertEqual(self.policy(payload,token=t2).status_code,403)
        self.assertEqual(self.policy({**payload,"board_revision":0}).status_code,409)
        self.assertTrue(f.rpc(t1,"system_status",{})["ok"])
        disconnected=self.policy(payload)
        self.assertEqual(disconnected.status_code,200,disconnected.text)
        read=disconnected.json(); self.assertIsNone(read["legacy_client_alias"])
        self.assertEqual(read["board_members"],[a2]); self.assertNotIn(a1,read["policy"]["grants"])
        self.assertEqual({x["alias"] for x in read["eligible_clients"]},{a2})
        for _ in range(2):
            rejected=f.client.post(f.base+"/mcp",headers=f.headers(t1),json={"jsonrpc":"2.0","id":1,"method":"tools/list"})
            self.assertEqual(rejected.status_code,401)
            self.assertTrue(f.rpc(t2,"board_list",{})["ok"])
            self.assertTrue(f.rpc(t2,"system_status",{})["ok"])
            self.restart(own_legacy_client_alias=a1)
        # An old registration cannot obtain another access token without a new registration and consent.
        self.assertEqual(f.client.post(f.base+"/token",data={"grant_type":"refresh_token","client_id":c1,"refresh_token":"unused"}).status_code,401)

    def test_board_access_management_does_not_change_tool_grant(self):
        f=self.f
        c1,t1=f.mint("Board teammate"); c2,t2=f.mint("Existing teammate")
        a1,a2=self.alias(c1),self.alias(c2)
        f.endpoint({"action":"configure","expected_revision":0,"project_name":"Fixture","enabled":True,"client_aliases":[a2]})
        self.assertEqual(self.grant(a1,["metadata"],{}).status_code,200)
        state=self.policy().json()
        data={"action":"board_access","alias":a1,"enabled":True,"expected_revision":state["policy"]["revision"],"board_revision":state["board_revision"]}
        invited=self.policy(data); self.assertEqual(invited.status_code,200,invited.text)
        self.assertTrue(f.rpc(t1,"board_list",{})["ok"])
        self.assertTrue(f.rpc(t1,"system_status",{})["ok"])
        updated=invited.json()
        removed=self.policy({**data,"enabled":False,"board_revision":updated["board_revision"]})
        self.assertEqual(removed.status_code,200,removed.text)
        self.assertFalse(f.rpc(t1,"board_list",{})["ok"])
        self.assertTrue(f.rpc(t1,"system_status",{})["ok"])
        self.assertTrue(f.rpc(t2,"board_list",{})["ok"])
        self.assertEqual(removed.json()["policy"],state["policy"])

    def test_exact_explicit_legacy_alias_migration_not_same_name(self):
        f=self.f
        c1,t1=f.mint("Same name"); c2,t2=f.mint("Same name")
        a1,a2=self.alias(c1),self.alias(c2)
        self.assertFalse(f.rpc(t1,"run_command",{"cmd":"echo pre-migration"})["ok"])
        self.assertFalse(f.rpc(t2,"run_command",{"cmd":"echo pre-migration"})["ok"])
        # Restart with the exact locally configured previously authorized alias.
        self.restart(own_legacy_client_alias=a1)
        self.assertEqual(self.policy().json()["legacy_client_alias"],a1)
        self.assertTrue(f.rpc(t1,"run_command",{"cmd":"echo legacy"})["ok"])
        self.assertIn("hostname",f.rpc(t1,"system_status",{}))
        self.assertFalse(f.rpc(t2,"run_command",{"cmd":"echo no"})["ok"])
        private=f.workspace/"legacy.txt";private.write_text("legacy fixture")
        self.assertTrue(f.rpc(t1,"read_file",{"path":str(private)})["ok"])
        self.assertFalse(f.rpc(t2,"read_file",{"path":str(private)})["ok"])
        self.assertFalse(f.rpc(t1,"take_screenshot",{})["ok"])
        self.assertFalse(f.rpc(t1,"native_observe",{})["ok"])
        refuse=self.policy({"action":"revoke","alias":a1,"expected_revision":0})
        self.assertEqual(refuse.json()["code"],"legacy_local_config")
        self.assertEqual(self.grant(a2,["metadata"],{}).status_code,200)
        self.assertTrue(f.rpc(t2,"system_status",{})["ok"])
        self.assertFalse(f.rpc(t2,"run_command",{"cmd":"echo still no"})["ok"])
        # Removing the explicit local marker preserves exact OAuth auth but
        # revokes the old unrestricted compatibility surface.
        self.restart(own_legacy_client_alias=None)
        self.assertFalse(f.rpc(t1,"run_command",{"cmd":"echo removed"})["ok"])
        self.assertTrue(f.rpc(t2,"system_status",{})["ok"])


if __name__=="__main__":
    logging.disable(logging.CRITICAL)
    unittest.main()
