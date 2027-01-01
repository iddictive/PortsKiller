"""OWN board race, persistence and authenticated MCP/loopback route fixtures."""
from __future__ import annotations
import hashlib
import json
import logging
import os
import re
import socket
import stat
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import uuid
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from urllib.parse import parse_qs, urlparse

import httpx
import uvicorn

from bridge_activity import client_alias
from own_board import OWNBoard, OWNHostIdentity, BoardError, BoardPrincipal
from test_server import _pick_free_port, _parse_mcp_response, _pkce_pair
import server


_IDENTITY_FIXTURE_KEY=b"own-host-identity-fixture-only-key-0123456789"


class HostIdentityTests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory(prefix="own-host-id-")
        self.folder=Path(self.temp.name).resolve()
        self.path=self.folder/"own_host_identity.json"
    def tearDown(self):
        self.temp.cleanup()
    def test_private_persistent_identity_and_board_untouched(self):
        legacy=self.folder/"own_board.json"
        legacy.write_bytes(b"legacy-board-bytes")
        original=legacy.read_bytes()
        host=OWNHostIdentity(self.path,_IDENTITY_FIXTURE_KEY)
        identity=host.get()
        self.assertEqual(set(identity),{"version","device_id","board_id"})
        self.assertEqual(identity["version"],1)
        for key in ("device_id","board_id"):
            self.assertEqual(uuid.UUID(identity[key]).version,4)
            self.assertEqual(str(uuid.UUID(identity[key])),identity[key])
        self.assertNotEqual(identity["device_id"],identity["board_id"])
        self.assertEqual(stat.S_IMODE(self.path.stat().st_mode),0o600)
        first=self.path.read_bytes()
        self.assertNotIn(_IDENTITY_FIXTURE_KEY,first)
        self.assertEqual(host.get(),identity)
        self.assertEqual(OWNHostIdentity(self.path,_IDENTITY_FIXTURE_KEY).get(),identity)
        self.assertEqual(self.path.read_bytes(),first)
        self.assertEqual(legacy.read_bytes(),original)
        # Credential mismatch/tampered IDs are not accepted or re-issued.
        with self.assertRaises(BoardError):
            OWNHostIdentity(self.path,b"different-installation-fixture-key").get()
        bad=json.loads(first)
        bad["board_id"]=str(uuid.uuid4())
        self.path.write_text(json.dumps(bad))
        with self.assertRaises(BoardError):
            OWNHostIdentity(self.path,_IDENTITY_FIXTURE_KEY).get()
    def test_atomic_competing_process_creation(self):
        marker=self.folder/"start-fixture"
        child="""import json,sys,time
from pathlib import Path
from own_board import OWNHostIdentity
from test_own_board import _IDENTITY_FIXTURE_KEY
path,marker=map(Path,sys.argv[1:])
deadline=time.monotonic()+8
while not marker.exists():
    if time.monotonic()>=deadline:raise SystemExit(2)
    time.sleep(.005)
print(json.dumps(OWNHostIdentity(path,_IDENTITY_FIXTURE_KEY).get()))
"""
        jobs=[]
        try:
            for _ in range(4):
                jobs.append(subprocess.Popen([sys.executable,"-c",child,str(self.path),str(marker)],
                           cwd=Path(__file__).resolve().parent,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True))
            marker.touch()
            values=[]
            for job in jobs:
                stdout,stderr=job.communicate(timeout=12)
                self.assertEqual(job.returncode,0,"Identity creation fixture failed")
                values.append(json.loads(stdout))
            marker.unlink()
            self.assertTrue(all(isinstance(v,dict) for v in values),values)
            self.assertTrue(all(v==values[0] for v in values))
            self.assertEqual(OWNHostIdentity(self.path,_IDENTITY_FIXTURE_KEY).get(),values[0])
            self.assertEqual(list(self.folder.iterdir()),[self.path])
        finally:
            for job in jobs:
                if job.poll() is None:job.kill()
                job.communicate(timeout=2)
    def test_refuse_replacement_missing_symlink_and_malformed(self):
        host=OWNHostIdentity(self.path,_IDENTITY_FIXTURE_KEY)
        identity=host.get()
        previous=self.path.read_bytes()
        replacement=self.folder/"replacement"
        replacement.write_bytes(previous);replacement.chmod(0o600)
        os.replace(replacement,self.path)
        with self.assertRaises(BoardError):
            host.get()
        # Restart accepts exactly the same sealed identity, not arbitrary new IDs.
        restarted=OWNHostIdentity(self.path,_IDENTITY_FIXTURE_KEY)
        self.assertEqual(restarted.get(),identity)
        self.path.unlink()
        with self.assertRaises(BoardError):
            restarted.get()
        self.assertFalse(self.path.exists())
        other=self.folder/"other"; other.write_text("preserve")
        self.path.symlink_to(other)
        with self.assertRaises(BoardError):
            OWNHostIdentity(self.path,_IDENTITY_FIXTURE_KEY).get()
        self.assertEqual(other.read_text(),"preserve")
        self.path.unlink()
        self.path.write_text("{}");self.path.chmod(0o600)
        with self.assertRaises(BoardError):
            OWNHostIdentity(self.path,_IDENTITY_FIXTURE_KEY).get()
        self.assertEqual(self.path.read_text(),"{}")
        self.path.unlink()
        outside=self.folder/"outside";outside.mkdir(mode=0o700)
        symlink=self.folder/"state-link";symlink.symlink_to(outside,target_is_directory=True)
        with self.assertRaises(BoardError):
            OWNHostIdentity(symlink/"own_host_identity.json",_IDENTITY_FIXTURE_KEY).get()
        self.assertFalse((outside/"own_host_identity.json").exists())


class BoardUnitTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="own-board-unit-")
        self.path = Path(self.tmp.name).resolve() / "own_board.json"
        self.now = 1000.0
        self.owner = BoardPrincipal("owner",True,("owner-fixture-password-0123456789",))
        self.alias = "a"*24
        self.remote = BoardPrincipal(self.alias,False,("remote-fixture-token-0123456789",))
        self.board = OWNBoard(self.path,forbidden=("static-fixture-token-0123456789",),clock=lambda:self.now)
    def tearDown(self):
        self.tmp.cleanup()
    def configure(self, enabled=True, alias=None):
        return self.board.manage(self.owner,{"action":"configure","expected_revision":self.board.list(self.owner)["revision"],
                    "project_name":"Fixture","enabled":enabled,"client_alias":self.alias if enabled and alias is None else alias},{self.alias})
    def create(self,title="Task"):
        return self.board.manage(self.owner,{"action":"create","expected_revision":self.board.list(self.owner)["revision"],"title":title,"detail":"Small task"})
    def op(self,actor,action,task,**extra):
        return self.board.manage(actor,{"action":action,"expected_revision":task["revision"],"task_id":task["id"],**extra})
    def test_private_board_invite_race_expiry_and_restart(self):
        self.assertFalse(self.path.exists())
        self.assertFalse(self.board.list(self.owner)["enabled"])
        self.assertFalse(self.path.exists()) # read-only
        private=self.configure(False)
        created=self.create()
        task=created["tasks"][0]
        with self.assertRaises(BoardError):
            self.board.list(self.remote)
        self.configure()
        task=self.board.list(self.owner)["tasks"][0]
        barrier=threading.Barrier(2)
        def attempt(actor):
            barrier.wait()
            try:
                return self.op(actor,"claim",task,lease_seconds=30)["tasks"][0]
            except BoardError as exc:
                return exc.code
        with ThreadPoolExecutor(max_workers=2) as executor:
            outcomes=list(executor.map(attempt,[self.owner,self.remote]))
        self.assertEqual(sum(isinstance(r,dict) for r in outcomes),1)
        self.assertIn("conflict",outcomes)
        claimed=self.board.list(self.owner)["tasks"][0]
        new=OWNBoard(self.path,clock=lambda:self.now)
        self.assertEqual(new.list(self.owner)["tasks"][0],claimed)
        self.now+=31
        expired=new.list(self.owner)["tasks"][0]
        self.assertEqual(expired["status"],"todo")
        self.assertEqual(expired["revision"],claimed["revision"])
        self.assertEqual(json.loads(self.path.read_text())["tasks"][0]["status"],"claimed")
        reclaimed=self.op(self.remote,"claim",expired,lease_seconds=30)["tasks"][0]
        self.assertEqual(reclaimed["claimed_by"],self.alias)
        completed=self.op(self.remote,"complete",reclaimed,note="Finished")["tasks"][0]
        self.assertEqual(completed["status"],"done")
        self.assertEqual(completed["completed_by"],self.alias)
        self.assertEqual(stat.S_IMODE(self.path.stat().st_mode),0o600)
    def test_revisions_metadata_and_symlink(self):
        with self.assertRaises(BoardError):
            self.board.manage(self.owner,{"action":"configure","expected_revision":0,"project_name":"Fixture","enabled":True,"client_alias":None},set())
        before=self.configure(False)
        same=self.configure(False)
        self.assertEqual(before["revision"],same["revision"])
        for unsafe in ("static-fixture-token-0123456789","owner-fixture-password-0123456789",
                       "Authorization: Bearer hidden-value","/Users/test/.env","password=unsafe","gma_plain_unlabeled_fixture_value"):
            with self.assertRaises(BoardError):
                self.create(unsafe)
        valid=self.create()
        task=valid["tasks"][0]
        same=self.op(self.owner,"update",task,title=task["title"])
        self.assertEqual(same["revision"],valid["revision"])
        self.assertNotIn("fixture-token",self.path.read_text())
        self.path.unlink()
        other=self.path.parent/"other"
        other.write_text("preserve")
        self.path.symlink_to(other)
        with self.assertRaises(BoardError):
            self.board.list(self.owner)
        self.assertEqual(other.read_text(),"preserve")
    def test_assignment_block_and_handoff(self):
        self.configure()
        task=self.create()["tasks"][0]
        assigned=self.op(self.owner,"assign",task,assignee=self.alias)["tasks"][0]
        with self.assertRaises(BoardError):
            self.op(self.owner,"claim",assigned)
        claimed=self.op(self.remote,"claim",assigned)["tasks"][0]
        blocked=self.op(self.remote,"block",claimed,note="Blocked on review")["tasks"][0]
        self.assertEqual(blocked["status"],"blocked")
        reopened=self.op(self.owner,"reopen",blocked)["tasks"][0]
        claimed=self.op(self.remote,"claim",reopened)["tasks"][0]
        handed=self.op(self.remote,"handoff",claimed,note="Owner review")["tasks"][0]
        self.assertEqual(handed["status"],"todo")
        self.assertIsNone(handed["assigned_to"])
        self.assertIsNone(handed["claimed_by"])


    def test_v1_lazy_migration_multiple_invites_and_removal(self):
        second_alias="b"*24
        second=BoardPrincipal(second_alias,False)
        self.configure()
        first=self.create("First task")["tasks"][0]
        first=self.op(self.owner,"assign",first,assignee=self.alias)["tasks"][0]
        first=self.op(self.remote,"claim",first)["tasks"][0]
        old=json.loads(self.path.read_text())
        old["version"]=1
        old.pop("client_aliases")
        for t in old["tasks"]:t.pop("comments",None)
        self.path.write_text(json.dumps(old))
        migrated=OWNBoard(self.path,clock=lambda:self.now)
        snapshot=migrated.list(self.owner)
        self.assertEqual(snapshot["version"],2)
        self.assertEqual(snapshot["client_aliases"],[self.alias])
        self.assertEqual(snapshot["client_alias"],self.alias)
        self.assertEqual(snapshot["revision"],old["revision"])
        self.assertEqual(snapshot["tasks"][0],first)
        self.assertEqual(json.loads(self.path.read_text())["version"],1)
        self.assertEqual(migrated.list(self.remote)["tasks"][0],first)
        with self.assertRaises(BoardError):
            migrated.manage(self.owner,{"action":"invite","expected_revision":snapshot["revision"],"client_alias":second_alias},{self.alias})
        invited=migrated.manage(self.owner,{"action":"invite","expected_revision":snapshot["revision"],"client_alias":second_alias},{self.alias,second_alias})
        self.assertEqual(invited["client_aliases"],[self.alias,second_alias])
        self.assertEqual(invited["client_alias"],self.alias)
        self.assertEqual(invited["tasks"][0],first)
        self.assertEqual(json.loads(self.path.read_text())["version"],2)
        self.assertEqual(migrated.list(second)["tasks"][0],first)
        # The previous UI's single-choice configure must never remove the new client.
        with self.assertRaises(BoardError):
            migrated.manage(self.owner,{"action":"configure","expected_revision":invited["revision"],
                    "project_name":"Fixture","enabled":True,"client_alias":self.alias},{self.alias,second_alias})
        self.assertEqual(migrated.list(second)["revision"],invited["revision"])
        parent=migrated.manage(second,{"action":"create","expected_revision":invited["revision"],"title":"Second task"})
        t=parent["tasks"][1]
        assigned=migrated.manage(self.owner,{"action":"assign","expected_revision":t["revision"],"task_id":t["id"],"assignee":second_alias})
        t=assigned["tasks"][1]
        with self.assertRaises(BoardError):
            migrated.manage(self.remote,{"action":"claim","expected_revision":t["revision"],"task_id":t["id"]})
        claimed=migrated.manage(second,{"action":"claim","expected_revision":t["revision"],"task_id":t["id"]})
        second_task=claimed["tasks"][1]
        # Preserve historical attribution for already completed tasks.
        created=migrated.manage(second,{"action":"create","expected_revision":claimed["revision"],"title":"Completed second"})
        done=created["tasks"][2]
        started=migrated.manage(second,{"action":"claim","expected_revision":done["revision"],"task_id":done["id"]})
        done=started["tasks"][2]
        completed=migrated.manage(second,{"action":"complete","expected_revision":done["revision"],"task_id":done["id"],"note":"Finished"})
        historical=completed["tasks"][2]
        restarted=OWNBoard(self.path,clock=lambda:self.now)
        self.assertEqual(restarted.list(self.owner),completed)
        removed=restarted.manage(self.owner,{"action":"remove_invite","expected_revision":completed["revision"],"client_alias":second_alias})
        self.assertEqual(removed["client_aliases"],[self.alias])
        self.assertEqual(removed["tasks"][0],first)
        self.assertEqual(removed["tasks"][1]["status"],"todo")
        self.assertIsNone(removed["tasks"][1]["assigned_to"])
        self.assertIsNone(removed["tasks"][1]["claimed_by"])
        self.assertIsNone(removed["tasks"][1]["lease_until"])
        self.assertEqual(removed["tasks"][1]["revision"],second_task["revision"]+1)
        self.assertEqual(removed["tasks"][2],historical)
        with self.assertRaises(BoardError):
            restarted.list(second)
        self.assertEqual(restarted.list(self.remote)["client_aliases"],[self.alias])
        last=restarted.manage(self.owner,{"action":"remove_invite","expected_revision":removed["revision"],"client_alias":self.alias})
        self.assertFalse(last["enabled"])
        self.assertEqual(last["client_aliases"],[])
        self.assertIsNone(last["client_alias"])
        self.assertEqual(last["tasks"][0]["status"],"todo")
        with self.assertRaises(BoardError):
            restarted.list(self.remote)
        self.assertEqual(last["tasks"][2]["created_by"],second_alias)
        self.assertEqual(last["tasks"][2]["completed_by"],second_alias)

    def test_multi_member_exact_approval_bounds_and_private_invite(self):
        private=self.configure(False)
        second_alias="b"*24
        second=BoardPrincipal(second_alias,False)
        invalid_lists = ([self.alias,self.alias],[self.alias,"not-an-alias"],[self.alias,second_alias],
                         [format(n,"024x") for n in range(17)])
        for members in invalid_lists:
            with self.assertRaises(BoardError):
                self.board.manage(self.owner,{"action":"configure","expected_revision":private["revision"],
                    "project_name":"Fixture","enabled":True,"client_aliases":members},{self.alias})
        invite=self.board.manage(self.owner,{"action":"invite","expected_revision":private["revision"],"client_alias":second_alias},{second_alias})
        self.assertFalse(invite["enabled"])
        self.assertEqual(invite["client_aliases"],[second_alias])
        with self.assertRaises(BoardError):
            self.board.list(second)
        enabled=self.board.manage(self.owner,{"action":"configure","expected_revision":invite["revision"],
                    "project_name":"Fixture","enabled":True,"client_aliases":[second_alias,self.alias]},{second_alias,self.alias})
        self.assertEqual(enabled["client_alias"],second_alias)
        self.assertTrue(self.board.list(second)["enabled"])
        self.assertTrue(self.board.list(self.remote)["enabled"])
        with self.assertRaises(BoardError):
            self.board.manage(second,{"action":"remove_invite","expected_revision":enabled["revision"],"client_alias":self.alias})
        with self.assertRaises(BoardError):
            self.board.manage(self.owner,{"action":"configure","expected_revision":enabled["revision"],
                    "project_name":"Fixture","enabled":True,"client_aliases":[second_alias,self.alias],"client_alias":self.alias},{second_alias,self.alias})


    def test_comment_append_idempotency_and_cooperative_lease_unchanged(self):
        self.configure()
        task=self.create()["tasks"][0]
        task=self.op(self.owner,"assign",task,assignee=self.alias)["tasks"][0]
        task=self.op(self.remote,"claim",task)["tasks"][0]
        previous=self.board.list(self.owner)
        self.now+=1
        nonce=str(uuid.uuid4())
        def append(actor,text,nonce_value=nonce,**extra):
            return self.board.manage(actor,{"action":"comment","task_id":task["id"],
                                            "nonce":nonce_value,"text":text,**extra})
        commented=append(self.owner,"  Owner comment  ")
        item=commented["tasks"][0]["comments"][0]
        self.assertEqual(item["author"],"owner")
        self.assertEqual(item["nonce"],nonce)
        self.assertEqual(item["text"],"Owner comment")
        self.assertEqual(commented["revision"],previous["revision"]+1)
        self.assertEqual(commented["updated_at"],self.now)
        self.assertEqual(commented["tasks"][0]["revision"],task["revision"])
        self.assertEqual(commented["tasks"][0]["updated_at"],task["updated_at"])
        self.assertEqual(commented["tasks"][0]["status"],task["status"])
        self.assertEqual(commented["tasks"][0]["lease_until"],task["lease_until"])
        self.assertEqual(commented["tasks"][0]["assigned_to"],task["assigned_to"])
        self.assertEqual(commented["tasks"][0]["claimed_by"],task["claimed_by"])
        self.assertEqual(commented["tasks"][0]["handoff_note"],task["handoff_note"])
        disk=self.path.read_bytes()
        self.assertEqual(append(self.owner,"Owner comment",expected_revision=0),commented)
        self.assertEqual(self.path.read_bytes(),disk)
        with self.assertRaises(BoardError) as conflict:
            append(self.owner,"Different content")
        self.assertEqual(conflict.exception.code,"conflict")
        other=append(self.remote,"Remote comment")
        self.assertEqual(other["revision"],commented["revision"]+1)
        self.assertEqual(other["tasks"][0]["comments"][1]["author"],self.alias)
        self.assertNotEqual(other["tasks"][0]["comments"][0]["id"],other["tasks"][0]["comments"][1]["id"])
        # Active agent can complete with its pre-comment task revision.
        completed=self.op(self.remote,"complete",task,note="Finished")["tasks"][0]
        self.assertEqual(completed["status"],"done")
        self.assertEqual(len(completed["comments"]),2)
        latest=append(self.owner,"After completion",str(uuid.uuid4()))
        self.assertEqual(latest["tasks"][0]["revision"],completed["revision"])
        self.assertEqual(latest["tasks"][0]["status"],"done")
        restarted=OWNBoard(self.path,clock=lambda:self.now)
        self.assertEqual(restarted.list(self.owner),latest)
        removed=restarted.manage(self.owner,{"action":"remove_invite","expected_revision":latest["revision"],"client_alias":self.alias})
        self.assertEqual(removed["tasks"][0]["comments"][1]["author"],self.alias)
        with self.assertRaises(BoardError):
            restarted.manage(self.remote,{"action":"comment","task_id":task["id"],"nonce":str(uuid.uuid4()),"text":"Not allowed"})

    def test_comment_legacy_normalization_bounds_and_race(self):
        self.configure()
        task=self.create()["tasks"][0]
        legacy=json.loads(self.path.read_text())
        legacy["tasks"][0].pop("comments")
        self.path.write_text(json.dumps(legacy))
        disk=self.path.read_bytes()
        self.assertEqual(self.board.list(self.owner)["tasks"][0]["comments"],[])
        self.assertEqual(self.path.read_bytes(),disk)
        for text,nonce in (("x"*1201,str(uuid.uuid4())),("   ",str(uuid.uuid4())),
                           ("token=private",str(uuid.uuid4())),("valid","not-a-nonce"),
                           ("valid",str(uuid.uuid4()).upper())):
            with self.assertRaises(BoardError):
                self.board.manage(self.owner,{"action":"comment","task_id":task["id"],"nonce":nonce,"text":text})
        self.assertEqual(self.path.read_bytes(),disk)
        payload={"action":"comment","task_id":task["id"],"nonce":"a"*32,"text":"Race"}
        barrier=threading.Barrier(2)
        def append(_):
            barrier.wait()
            return self.board.manage(self.owner,payload)
        with ThreadPoolExecutor(max_workers=2) as executor:
            results=list(executor.map(append,range(2)))
        self.assertEqual(results[0],results[1])
        race=results[0]
        self.assertEqual(len(race["tasks"][0]["comments"]),1)
        self.assertEqual(race["revision"],legacy["revision"]+1)
        self.assertEqual(race["tasks"][0]["revision"],task["revision"])
        for index in range(31):
            self.board.manage(self.owner,{"action":"comment","task_id":task["id"],"nonce":format(index,"032x"),"text":"Bounded"})
        full=self.board.list(self.owner)
        self.assertEqual(len(full["tasks"][0]["comments"]),32)
        with self.assertRaises(BoardError):
            self.board.manage(self.owner,{"action":"comment","task_id":task["id"],"nonce":"f"*32,"text":"Overflow"})
        self.assertEqual(self.board.list(self.owner),full)
        # A replay at the cap is still idempotent.
        self.assertEqual(self.board.manage(self.owner,payload),full)
        # Build a valid bounded historical snapshot to probe the global limit
        # without 96 additional fsyncs in the fixture.
        for i in range(4):
            self.create("Extra "+str(i))
        historical=self.board.list(self.owner)
        for task_index in range(1,4):
            target=historical["tasks"][task_index]
            target["comments"]=[{"id":format(task_index*100+i,"032x"),"author":"owner",
                                  "created_at":self.now,"text":"History","nonce":format(i,"032x")}
                                 for i in range(32)]
        historical["revision"]+=96
        self.path.write_text(json.dumps(historical))
        self.assertEqual(sum(len(t["comments"]) for t in self.board.list(self.owner)["tasks"]),128)
        raw=self.path.read_bytes()
        with self.assertRaises(BoardError):
            self.board.manage(self.owner,{"action":"comment","task_id":historical["tasks"][4]["id"],"nonce":"b"*32,"text":"Global overflow"})
        self.assertEqual(self.path.read_bytes(),raw)


class BoardHTTPTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory(prefix="own-board-http-")
        base=Path(self.tmp.name).resolve()
        self.state=base/"state"; self.state.mkdir(mode=0o700)
        workspace=base/"workspace"; workspace.mkdir()
        self.workspace=workspace
        self.owner="owner-fixture-only-credential_0123456789"
        self.static="static-fixture-only-credential_0123456789"
        self.callback="http://127.0.0.1:44219/callback"
        self.port=_pick_free_port(); self.base=f"http://127.0.0.1:{self.port}"
        cfg={
            "auth_token":self.static,"oauth_enabled":True,"oauth_owner_password":self.owner,
            "oauth_state_path":self.state/"oauth_state.json","oauth_allowed_redirect_uris":[self.callback],
            "public_base_url":self.base,"host":"127.0.0.1","port":self.port,
            "allowed_roots":[workspace],"command_profile":"restricted",
            "allowed_hosts":["127.0.0.1:*","localhost:*","board.example.test"],
            "max_output_bytes":4096,"max_file_read_bytes":4096,"max_command_timeout":5,
            "enable_gui":False,"stateless_http":self._testMethodName != "test_stateful_session_never_inherits_owner_identity","healthz_public":False,
            "audit_log_path":self.state/"audit.jsonl","git_status_cwd":"","agy_bin":"never-run-fixture",
        }
        self.config=cfg
        app,_=server.build_app(cfg)
        self.uv=uvicorn.Server(uvicorn.Config(app,host="127.0.0.1",port=self.port,log_level="error",access_log=False))
        self.thread=threading.Thread(target=self.uv.run,daemon=True);self.thread.start()
        end=time.monotonic()+5
        while time.monotonic()<end:
            try:
                with socket.create_connection(("127.0.0.1",self.port),timeout=.2): break
            except OSError: time.sleep(.05)
        else: raise RuntimeError("Fixture unavailable")
        self.client=httpx.Client(timeout=5)
    def tearDown(self):
        self.client.close(); self.uv.should_exit=True; self.thread.join(timeout=5);self.tmp.cleanup()
    def headers(self,token):
        return {"Authorization":"Bearer "+token,"Accept":"application/json, text/event-stream","Content-Type":"application/json"}
    def mint(self,name="Same client name"):
        reg=self.client.post(self.base+"/register",json={"client_name":name,"redirect_uris":[self.callback],"token_endpoint_auth_method":"none"})
        self.assertEqual(reg.status_code,201)
        cid=reg.json()["client_id"]
        verifier,challenge=_pkce_pair()
        page=self.client.get(self.base+"/authorize",params={"response_type":"code","client_id":cid,"redirect_uri":self.callback,
                "code_challenge":challenge,"code_challenge_method":"S256","resource":self.base+"/mcp","state":"fixture"})
        self.assertEqual(page.status_code,200)
        nonce=re.search(r'name="nonce" value="([^"]+)"',page.text).group(1)
        approved=self.client.post(self.base+"/authorize",data={"nonce":nonce,"owner_secret":self.owner},follow_redirects=False)
        self.assertEqual(approved.status_code,303)
        code=parse_qs(urlparse(approved.headers["location"]).query)["code"][0]
        r=self.client.post(self.base+"/token",data={"grant_type":"authorization_code","client_id":cid,
                   "redirect_uri":self.callback,"code":code,"code_verifier":verifier,"resource":self.base+"/mcp"})
        self.assertEqual(r.status_code,200)
        return cid,r.json()["access_token"]
    def rpc(self,token,name,args):
        response=self.client.post(self.base+"/mcp",headers=self.headers(token),json={"jsonrpc":"2.0","id":1,"method":"tools/call",
                                    "params":{"name":name,"arguments":args}})
        self.assertEqual(response.status_code,200)
        result=_parse_mcp_response(response)["result"]
        return result.get("structuredContent") or json.loads(result["content"][0]["text"])
    def endpoint(self,data=None,token=None,headers=None):
        h=self.headers(token or self.static)
        h.update(headers or {})
        if data is None:return self.client.get(self.base+"/own/board",headers=h)
        return self.client.post(self.base+"/own/board",headers=h,json=data)
    def test_actual_request_identity_owner_endpoint_and_oauth(self):
        self.assertEqual(self.client.get(self.base+"/own/board").status_code,401)
        self.assertEqual(self.endpoint(headers={"Host":"board.example.test"}).status_code,401)
        self.assertIn(self.endpoint(headers={"X-Forwarded-Proto":"https"}).status_code,(401,403))
        c1,t1=self.mint();c2,t2=self.mint()
        alias1=client_alias(self.static.encode(),b"oauth",c1.encode())
        alias2=client_alias(self.static.encode(),b"oauth",c2.encode())
        self.assertNotEqual(alias1,alias2)
        state=self.endpoint().json()
        self.assertTrue(state["ok"])
        self.assertEqual({x["alias"] for x in state["eligible_clients"]},{alias1,alias2})
        self.assertNotIn(c1,json.dumps(state))
        configured=self.endpoint({"action":"configure","expected_revision":0,"project_name":"Fixture","enabled":False,"client_alias":None})
        self.assertEqual(configured.status_code,200)
        board=configured.json()["board"]
        created=self.endpoint({"action":"create","expected_revision":board["revision"],"title":"Work"})
        self.assertEqual(created.status_code,200)
        board=created.json()["board"]
        self.assertEqual(self.rpc(t1,"board_list",{})["code"],"denied")
        shared=self.endpoint({"action":"configure","expected_revision":board["revision"],"project_name":"Fixture","enabled":True,"client_alias":alias1})
        self.assertEqual(shared.status_code,200)
        self.assertEqual(self.endpoint(token=t1).status_code,403)
        self.assertEqual(self.rpc(t2,"board_list",{})["code"],"denied")
        self.assertEqual(self.rpc(t2,"board_manage",{"action":"create","expected_revision":shared.json()["board"]["revision"],"title":"Not invited"})["code"],"denied")
        remote=self.rpc(t1,"board_list",{})
        self.assertTrue(remote["ok"],remote)
        task=remote["board"]["tasks"][0]
        claimed=self.rpc(t1,"board_manage",{"action":"claim","expected_revision":task["revision"],"task_id":task["id"],"lease_seconds":60})
        self.assertTrue(claimed["ok"],claimed)
        task=claimed["board"]["tasks"][0]
        self.assertEqual(task["claimed_by"],alias1)
        conflict=self.endpoint({"action":"claim","task_id":task["id"],"expected_revision":task["revision"]})
        self.assertEqual(conflict.status_code,409)
        completed=self.rpc(t1,"board_manage",{"action":"complete","task_id":task["id"],"expected_revision":task["revision"],"note":"Done"})
        self.assertTrue(completed["ok"])
        self.assertEqual(completed["board"]["tasks"][0]["completed_by"],alias1)
        raw=(self.state/"own_board.json").read_text()
        for secret in (self.static,self.owner,c1,c2,t1,t2):
            self.assertNotIn(secret,raw)
        self.assertEqual(stat.S_IMODE((self.state/"own_board.json").stat().st_mode),0o600)
        logs=(self.state/"audit.jsonl").read_text()
        self.assertNotIn("Not invited",logs)
        self.assertNotIn("Done",logs)
        activity=json.loads((self.state/"bridge_activity.json").read_text())
        self.assertEqual({a["tool"] for a in activity["recent"] if a["tool"].startswith("board_")},{"board_list","board_manage"})
        # Disabling sharing keeps the owner board usable and denies the same
        # previously invited active bearer on its next actual request.
        board=completed["board"]
        disabled=self.endpoint({"action":"configure","expected_revision":board["revision"],"project_name":"Fixture","enabled":False,"client_alias":alias1})
        self.assertEqual(disabled.status_code,200)
        self.assertEqual(self.rpc(t1,"board_list",{})["code"],"denied")
        owner_created=self.endpoint({"action":"create","expected_revision":disabled.json()["board"]["revision"],"title":"Private"})
        self.assertEqual(owner_created.status_code,200)
        self.client.post(self.base+"/revoke",data={"token":t1,"token_type_hint":"access_token","client_id":c1})
        rejected=self.client.post(self.base+"/mcp",headers=self.headers(t1),json={"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"board_list","arguments":{}}})
        self.assertEqual(rejected.status_code,401)

    def test_local_project_registry_actual_git_worktree_and_remote_isolation(self):
        # Real disposable Git fixtures, no user config/hook/network or real checkout.
        fixture_env={**os.environ,"GIT_CONFIG_NOSYSTEM":"1","GIT_CONFIG_GLOBAL":"/dev/null",
                     "GIT_TERMINAL_PROMPT":"0","GIT_CONFIG_SYSTEM":"/dev/null"}
        def git(*args):
            subprocess.run(["/usr/bin/git","-c","core.hooksPath=/dev/null",*map(str,args)],
                           env=fixture_env,capture_output=True,check=True,timeout=10)
        main=self.workspace/"main"; main.mkdir()
        git("-C",main,"init","--template=")
        git("-C",main,"-c","user.name=Fixture","-c","user.email=fixture@example.test","commit","--allow-empty","-m","Fixture")
        linked=self.workspace/"linked"
        git("-C",main,"worktree","add","--detach",linked)
        clone=self.workspace/"other";clone.mkdir()
        git("-C",clone,"init","--template=")
        outside=self.state/"outside";outside.mkdir()
        git("-C",outside,"init","--template=")
        aliaspath=self.workspace/"alias";aliaspath.symlink_to(main,target_is_directory=True)
        c1,t1=self.mint("Invited fixture")
        alias=client_alias(self.static.encode(),b"oauth",c1.encode())
        self.assertEqual(self.endpoint({"action":"configure","expected_revision":0,"project_name":"Fixture","enabled":True,"client_aliases":[alias]}).status_code,200)
        created=self.endpoint({"action":"create","expected_revision":1,"title":"Work"})
        task=created.json()["board"]["tasks"][0]
        oldbytes=(self.state/"own_board.json").read_bytes()
        # Legacy v2 remains exactly unchanged until explicit owner mutation.
        self.assertNotIn("project_registry",self.endpoint().json()["board"])
        self.assertEqual((self.state/"own_board.json").read_bytes(),oldbytes)
        p1,p2,cmain,clink,cother=map(str,(uuid.uuid4(),uuid.uuid4(),uuid.uuid4(),uuid.uuid4(),uuid.uuid4()))
        def op(action,**fields):
            current=self.endpoint().json()["board"]
            return self.endpoint({"action":action,"expected_revision":current["revision"],
                "registry_revision":current.get("project_registry",{}).get("revision",0),**fields})
        self.assertEqual(self.endpoint({"action":"register_project","expected_revision":2,"registry_revision":0,"project_id":p1,"name":"Fixture"},token=t1).status_code,403)
        self.assertEqual(op("register_project",project_id=p1,name="Fixture").status_code,200)
        self.assertEqual(op("register_project",project_id=p2,name="Fixture").status_code,200)
        before=(self.state/"own_board.json").read_bytes()
        for root in (outside,aliaspath,self.workspace):
            self.assertIn(op("register_checkout",project_id=p1,checkout_id=cmain,root=str(root)).status_code,(400,409))
        bad=op("register_checkout",project_id=p1,checkout_id=cmain,root=str(main),verified=True)
        self.assertEqual(bad.status_code,400)
        self.assertEqual((self.state/"own_board.json").read_bytes(),before)
        a=op("register_checkout",project_id=p1,checkout_id=cmain,root=str(main))
        self.assertEqual(a.status_code,200,a.text)
        b=op("register_checkout",project_id=p1,checkout_id=clink,root=str(linked))
        self.assertEqual(b.status_code,200,b.text)
        c=op("register_checkout",project_id=p2,checkout_id=cother,root=str(clone))
        self.assertEqual(c.status_code,200,c.text)
        registry=c.json()["board"]["project_registry"]
        self.assertEqual(registry["checkouts"][cmain]["project_id"],p1)
        self.assertNotEqual(registry["checkouts"][cmain]["worktree_id"],registry["checkouts"][clink]["worktree_id"])
        self.assertEqual(registry["checkouts"][cother]["project_id"],p2)
        self.assertNotIn("project_registry",self.rpc(t1,"board_list",{})["board"])
        self.assertNotIn(str(main),json.dumps(self.rpc(t1,"board_list",{})))
        attach=op("attach_checkout",task_id=task["id"],task_revision=task["revision"],checkout_id=cmain)
        self.assertEqual(attach.status_code,200,attach.text)
        current=attach.json()["board"]
        task=current["tasks"][0]
        self.assertEqual(task["revision"],2)
        self.assertEqual(current["project_registry"]["links"][task["id"]],cmain)
        # Every independent revision is enforced and failed writes don't mutate.
        before=(self.state/"own_board.json").read_bytes()
        for req in (
            {"expected_revision":current["revision"]-1,"registry_revision":current["project_registry"]["revision"],"task_revision":task["revision"]},
            {"expected_revision":current["revision"],"registry_revision":current["project_registry"]["revision"]-1,"task_revision":task["revision"]},
            {"expected_revision":current["revision"],"registry_revision":current["project_registry"]["revision"],"task_revision":task["revision"]-1}
        ):
            denied=self.endpoint({"action":"unlink_checkout","task_id":task["id"],"checkout_id":cmain,**req})
            self.assertEqual(denied.status_code,409)
        self.assertEqual((self.state/"own_board.json").read_bytes(),before)
        claim=self.rpc(t1,"board_manage",{"action":"claim","task_id":task["id"],"expected_revision":task["revision"]})
        self.assertTrue(claim["ok"])
        task=claim["board"]["tasks"][0]
        self.assertNotIn("project_registry",claim["board"])
        self.assertEqual(op("unlink_checkout",task_id=task["id"],task_revision=task["revision"],checkout_id=cmain).status_code,409)
        handoff=self.rpc(t1,"board_manage",{"action":"handoff","task_id":task["id"],"expected_revision":task["revision"],"note":"Ready"})
        self.assertTrue(handoff["ok"])
        task=handoff["board"]["tasks"][0]
        unlinked=op("unlink_checkout",task_id=task["id"],task_revision=task["revision"],checkout_id=cmain)
        self.assertEqual(unlinked.status_code,200,unlinked.text)
        self.assertEqual([x["action"] for x in unlinked.json()["board"]["project_registry"]["history"]],["attach","unlink"])
        task=unlinked.json()["board"]["tasks"][0]
        # Same path replacement has different inode and cannot relink old ID.
        main.rename(self.workspace/"moved")
        main.mkdir();git("-C",main,"init","--template=")
        before=(self.state/"own_board.json").read_bytes()
        self.assertEqual(op("attach_checkout",task_id=task["id"],task_revision=task["revision"],checkout_id=cmain).status_code,409)
        self.assertEqual((self.state/"own_board.json").read_bytes(),before)
        self.assertNotIn("project_registry",self.rpc(t1,"board_list",{})["board"])
        self.assertEqual(stat.S_IMODE((self.state/"own_board.json").stat().st_mode),0o600)

    def test_comments_actual_authenticated_mcp_idempotency_and_scope(self):
        c1,t1=self.mint("First");c2,t2=self.mint("Second");_,uninvited=self.mint("Uninvited")
        a1=client_alias(self.static.encode(),b"oauth",c1.encode())
        a2=client_alias(self.static.encode(),b"oauth",c2.encode())
        configured=self.endpoint({"action":"configure","expected_revision":0,"project_name":"Fixture","enabled":True,"client_aliases":[a1,a2]})
        identity=configured.json()["identity"]
        created=self.endpoint({"action":"create","expected_revision":configured.json()["board"]["revision"],"title":"Work"})
        task=created.json()["board"]["tasks"][0]
        claimed=self.rpc(t1,"board_manage",{"action":"claim","expected_revision":task["revision"],"task_id":task["id"]})
        task=claimed["board"]["tasks"][0]
        payload={"action":"comment","task_id":task["id"],"nonce":str(uuid.uuid4()),"text":"Fixture note"}
        denied=self.rpc(uninvited,"board_manage",payload)
        self.assertEqual(denied["code"],"denied")
        self.assertNotIn("identity",denied)
        commented=self.rpc(t2,"board_manage",payload)
        self.assertTrue(commented["ok"],commented)
        self.assertEqual(commented["identity"],identity)
        self.assertEqual(commented["board"]["tasks"][0]["comments"][0]["author"],a2)
        self.assertEqual(commented["board"]["tasks"][0]["revision"],task["revision"])
        self.assertEqual(commented["board"]["tasks"][0]["updated_at"],task["updated_at"])
        self.assertEqual(self.rpc(t2,"board_manage",payload),commented)
        dup=self.rpc(t2,"board_manage",{**payload,"text":"Different"})
        self.assertEqual(dup["code"],"conflict")
        self.assertEqual(self.endpoint(payload,token=t1).status_code,403)
        owner=self.endpoint({**payload,"text":"Local note"})
        self.assertEqual(owner.status_code,200)
        items=owner.json()["board"]["tasks"][0]["comments"]
        self.assertEqual([x["author"] for x in items],[a2,"owner"])
        self.assertEqual(owner.json()["identity"],identity)
        # Optional expected revision in the MCP schema does not weaken
        # mandatory task/board optimistic revision on non-comment actions.
        self.assertEqual(self.rpc(t1,"board_manage",{"action":"complete","task_id":task["id"]})["code"],"invalid")
        completed=self.rpc(t1,"board_manage",{"action":"complete","task_id":task["id"],"expected_revision":task["revision"]})
        self.assertTrue(completed["ok"])
        self.assertEqual(completed["board"]["tasks"][0]["status"],"done")
        self.assertEqual(len(completed["board"]["tasks"][0]["comments"]),2)
        audit=(self.state/"audit.jsonl").read_text()
        telemetry=(self.state/"bridge_activity.json").read_text()
        for text in ("Fixture note","Local note","Different"):
            self.assertNotIn(text,audit)
            self.assertNotIn(text,telemetry)

    def test_host_identity_authorized_scope_and_fail_closed_mutation(self):
        identity_path=self.state/"own_host_identity.json"
        board_path=self.state/"own_board.json"
        self.assertEqual(self.client.get(self.base+"/own/board").status_code,401)
        self.assertFalse(identity_path.exists())
        cid,invited_token=self.mint("Invited")
        _,uninvited_token=self.mint("Uninvited")
        denied=self.rpc(uninvited_token,"board_list",{})
        self.assertEqual(denied["code"],"denied")
        self.assertNotIn("identity",denied)
        self.assertFalse(identity_path.exists())
        # Legacy board bytes survive authorized GET and identity enrollment.
        legacy={"version":1,"revision":1,"updated_at":time.time(),"project_name":"Fixture",
                "enabled":False,"client_alias":None,"tasks":[]}
        board_path.write_text(json.dumps(legacy));board_path.chmod(0o600)
        before=board_path.read_bytes()
        owner=self.endpoint().json()
        self.assertTrue(owner["ok"])
        identity=owner["identity"]
        self.assertEqual(set(identity),{"version","device_id","board_id"})
        self.assertEqual(uuid.UUID(identity["device_id"]).version,4)
        self.assertEqual(uuid.UUID(identity["board_id"]).version,4)
        self.assertEqual(board_path.read_bytes(),before)
        self.assertEqual(self.endpoint().json()["identity"],identity)
        alias=client_alias(self.static.encode(),b"oauth",cid.encode())
        configured=self.endpoint({"action":"configure","expected_revision":legacy["revision"],"project_name":"Fixture",
                    "enabled":True,"client_aliases":[alias]})
        self.assertEqual(configured.status_code,200)
        self.assertEqual(configured.json()["identity"],identity)
        admitted=self.rpc(invited_token,"board_list",{})
        self.assertEqual(admitted["identity"],identity)
        denied=self.rpc(uninvited_token,"board_list",{})
        self.assertEqual(denied["code"],"denied")
        self.assertNotIn("identity",denied)
        owner_denied=self.endpoint(token=invited_token)
        self.assertEqual(owner_denied.status_code,403)
        self.assertNotIn("identity",owner_denied.json())
        created=self.rpc(invited_token,"board_manage",{"action":"create","expected_revision":admitted["board"]["revision"],"title":"Fixture task"})
        self.assertTrue(created["ok"])
        self.assertEqual(created["identity"],identity)
        # A same-byte atomic replacement changes the pinned file identity and
        # prevents both owner and MCP writes, even with valid credentials.
        previous=identity_path.read_bytes()
        replacement=self.state/"replacement"
        replacement.write_bytes(previous);replacement.chmod(0o600)
        os.replace(replacement,identity_path)
        board_before=board_path.read_bytes()
        failed=self.endpoint({"action":"create","expected_revision":created["board"]["revision"],"title":"No write"})
        self.assertEqual(failed.status_code,503)
        self.assertNotIn("identity",failed.json())
        failed=self.rpc(invited_token,"board_manage",{"action":"create","expected_revision":created["board"]["revision"],"title":"No write"})
        self.assertEqual(failed["code"],"storage")
        self.assertNotIn("identity",failed)
        self.assertEqual(board_path.read_bytes(),board_before)
        denied=self.rpc(uninvited_token,"board_list",{})
        self.assertEqual(denied["code"],"denied")
        self.assertNotIn("identity",denied)

    def test_second_invite_exact_identity_removal_and_oauth_revoke(self):
        c1,t1=self.mint("Same label");c2,t2=self.mint("Same label");c3,t3=self.mint("Same label")
        a1=client_alias(self.static.encode(),b"oauth",c1.encode())
        a2=client_alias(self.static.encode(),b"oauth",c2.encode())
        a3=client_alias(self.static.encode(),b"oauth",c3.encode())
        registered=self.client.post(self.base+"/register",json={"client_name":"Same label","redirect_uris":[self.callback],"token_endpoint_auth_method":"none"})
        self.assertEqual(registered.status_code,201)
        not_approved=client_alias(self.static.encode(),b"oauth",registered.json()["client_id"].encode())
        configured=self.endpoint({"action":"configure","expected_revision":0,"project_name":"Fixture","enabled":True,"client_aliases":[a1]})
        self.assertEqual(configured.status_code,200)
        board=configured.json()["board"]
        self.assertNotIn(not_approved,{x["alias"] for x in configured.json()["eligible_clients"]})
        self.assertEqual(self.endpoint({"action":"invite","expected_revision":board["revision"],"client_alias":not_approved}).status_code,400)
        self.assertEqual(self.endpoint({"action":"invite","expected_revision":board["revision"],"client_alias":a2},token=t1).status_code,403)
        self.assertEqual(self.rpc(t2,"board_list",{})["code"],"denied")
        invited=self.endpoint({"action":"invite","expected_revision":board["revision"],"client_alias":a2})
        self.assertEqual(invited.status_code,200)
        board=invited.json()["board"]
        self.assertEqual(board["client_aliases"],[a1,a2])
        self.assertTrue(self.rpc(t1,"board_list",{})["ok"])
        self.assertTrue(self.rpc(t2,"board_list",{})["ok"])
        self.assertEqual(self.rpc(t3,"board_list",{})["code"],"denied")
        created=self.rpc(t2,"board_manage",{"action":"create","expected_revision":board["revision"],"title":"Second member"})
        task=created["board"]["tasks"][0]
        assigned=self.endpoint({"action":"assign","expected_revision":task["revision"],"task_id":task["id"],"assignee":a2})
        task=assigned.json()["board"]["tasks"][0]
        self.assertEqual(self.rpc(t1,"board_manage",{"action":"claim","expected_revision":task["revision"],"task_id":task["id"]})["code"],"denied")
        claimed=self.rpc(t2,"board_manage",{"action":"claim","expected_revision":task["revision"],"task_id":task["id"]})
        self.assertTrue(claimed["ok"])
        task=claimed["board"]["tasks"][0]
        self.assertEqual(task["claimed_by"],a2)
        removed=self.endpoint({"action":"remove_invite","expected_revision":claimed["board"]["revision"],"client_alias":a2})
        self.assertEqual(removed.status_code,200)
        board=removed.json()["board"]
        self.assertEqual(board["client_aliases"],[a1])
        self.assertEqual(board["tasks"][0]["status"],"todo")
        self.assertIsNone(board["tasks"][0]["assigned_to"])
        self.assertIsNone(board["tasks"][0]["claimed_by"])
        self.assertEqual(self.rpc(t2,"board_list",{})["code"],"denied")
        # Board membership or removal never grants a separate host capability.
        self.assertFalse(self.rpc(t2,"system_status",{})["ok"])
        invited=self.endpoint({"action":"invite","expected_revision":board["revision"],"client_alias":a2})
        self.assertEqual(invited.status_code,200)
        self.client.post(self.base+"/revoke",data={"token":t2,"token_type_hint":"access_token","client_id":c2})
        rejected=self.client.post(self.base+"/mcp",headers=self.headers(t2),json={"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"board_list","arguments":{}}})
        self.assertEqual(rejected.status_code,401)
        self.assertTrue(self.rpc(t1,"board_list",{})["ok"])
        self.assertEqual(self.rpc(t3,"board_list",{})["code"],"denied")

    def test_stateful_session_never_inherits_owner_identity(self):
        c1,t1=self.mint("Invited")
        c2,t2=self.mint("Second invited")
        _,t3=self.mint("Not invited")
        alias=client_alias(self.static.encode(),b"oauth",c1.encode())
        second=client_alias(self.static.encode(),b"oauth",c2.encode())
        configured=self.endpoint({"action":"configure","expected_revision":0,"project_name":"Fixture","enabled":True,"client_aliases":[alias,second]})
        self.assertEqual(configured.status_code,200)
        init=self.client.post(self.base+"/mcp",headers=self.headers(self.static),json={"jsonrpc":"2.0","id":1,"method":"initialize",
               "params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"Fixture","version":"1"}}})
        self.assertEqual(init.status_code,200)
        sid=init.headers.get("Mcp-Session-Id")
        self.assertIsNotNone(sid)
        def session_headers(token):
            return {**self.headers(token),"Mcp-Session-Id":sid,"MCP-Protocol-Version":"2025-06-18"}
        ready=self.client.post(self.base+"/mcp",headers=session_headers(self.static),json={"jsonrpc":"2.0","method":"notifications/initialized"})
        self.assertEqual(ready.status_code,202)
        def call(token,name="board_list",args=None):
            result=self.client.post(self.base+"/mcp",headers=session_headers(token),json={"jsonrpc":"2.0","id":2,"method":"tools/call",
                   "params":{"name":name,"arguments":args or {}}})
            self.assertEqual(result.status_code,200)
            obj=_parse_mcp_response(result)["result"]
            return obj.get("structuredContent") or json.loads(obj["content"][0]["text"])
        self.assertEqual(call(t3)["code"],"denied")
        self.assertTrue(call(t1)["ok"])
        self.assertTrue(call(t2)["ok"])
        self.assertTrue(call(self.static)["ok"])
        self.assertFalse(call(t1,"run_command",{"cmd":"echo no grant"})["ok"])
        self.assertFalse(call(t2,"read_file",{"path":"not-allowed.txt"})["ok"])
        self.assertTrue(call(self.static,"run_command",{"cmd":"echo owner"})["ok"])
        removed=self.endpoint({"action":"remove_invite","expected_revision":configured.json()["board"]["revision"],"client_alias":second})
        self.assertEqual(removed.status_code,200)
        self.assertEqual(call(t2)["code"],"denied")
        self.assertTrue(call(t1)["ok"])
        self.assertEqual(call(t3)["code"],"denied")


class TaskGraphMetaHarnessTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="own-meta-graph-")
        self.folder = Path(self.temp.name).resolve()
        self.board = OWNBoard(self.folder / "own_board.json")
        self.owner = BoardPrincipal("owner", True)
        self.guest = BoardPrincipal("a" * 24, False)
        self.board.manage(
            self.owner,
            {"action": "configure", "expected_revision": 0, "project_name": "OWN", "enabled": False},
        )

    def tearDown(self):
        self.temp.cleanup()

    def test_bulk_create_dependencies_and_cycle_rejection(self):
        current = self.board.list(self.owner)
        res = self.board.manage(
            self.owner,
            {
                "action": "bulk_create",
                "expected_revision": current["revision"],
                "tasks": [
                    {"temp_id": "t1", "title": "Plan architecture", "detail": "Spec", "priority": "high", "target_provider": "antigravity"},
                    {"temp_id": "t2", "title": "Implement engine", "detail": "Code", "priority": "urgent", "target_provider": "codex", "depends_on": ["t1"]},
                ],
            },
        )
        self.assertEqual(len(res["tasks"]), 2)
        t1, t2 = res["tasks"]
        self.assertEqual(t1["priority"], "high")
        self.assertEqual(t1["target_provider"], "antigravity")
        self.assertEqual(t2["depends_on"], [t1["id"]])
        self.assertEqual(t2["stage"], "backlog")

        # Attempt to introduce a cycle t1 -> t2 -> t1 must fail
        with self.assertRaises(BoardError) as ctx:
            self.board.manage(
                self.owner,
                {"action": "set_meta", "expected_revision": t1["revision"], "task_id": t1["id"], "depends_on": [t2["id"]]},
            )
        self.assertEqual(ctx.exception.code, "invalid")

    def test_stage_move_session_attach_approve_and_request_changes(self):
        rev = self.board.list(self.owner)["revision"]
        res = self.board.manage(
            self.owner,
            {"action": "create", "expected_revision": rev, "title": "Build Kanban", "detail": "Drag and drop", "priority": "high", "target_provider": "codex"},
        )
        task = res["tasks"][0]

        # Attach provider session (Task != Chat)
        s_res = self.board.manage(
            self.owner,
            {
                "action": "upsert_session",
                "task_id": task["id"],
                "provider": "codex",
                "external_session_id": "thr_abc123",
                "branch": "feat/kanban",
                "worktree_id": "wt_slot1",
                "state": "running",
                "summary": "Implementing drag and drop",
            },
        )
        sessions = s_res["tasks"][0]["sessions"]
        self.assertEqual(len(sessions), 1)
        self.assertEqual(sessions[0]["external_session_id"], "thr_abc123")
        self.assertEqual(sessions[0]["state"], "running")

        # Upsert same external_session_id updates in place
        s_res2 = self.board.manage(
            self.owner,
            {
                "action": "upsert_session",
                "task_id": task["id"],
                "provider": "codex",
                "external_session_id": "thr_abc123",
                "state": "completed",
                "summary": "Done and tested",
            },
        )
        self.assertEqual(len(s_res2["tasks"][0]["sessions"]), 1)
        self.assertEqual(s_res2["tasks"][0]["sessions"][0]["state"], "completed")

        # Move to review, then request changes, then approve
        task = s_res2["tasks"][0]
        r1 = self.board.manage(self.owner, {"action": "move_stage", "expected_revision": task["revision"], "task_id": task["id"], "stage": "review", "note": "Built cleanly"})
        self.assertEqual(r1["tasks"][0]["stage"], "review")
        task = r1["tasks"][0]

        r2 = self.board.manage(
            self.owner,
            {
                "action": "request_changes",
                "expected_revision": task["revision"],
                "task_id": task["id"],
                "nonce": str(uuid.uuid4()),
                "text": "Also add keyboard shortcut",
                "target_provider": "antigravity",
            },
        )
        task = r2["tasks"][0]
        self.assertEqual(task["stage"], "backlog")
        self.assertEqual(task["target_provider"], "antigravity")
        self.assertEqual(len(task["comments"]), 1)

        r3 = self.board.manage(self.owner, {"action": "approve", "expected_revision": task["revision"], "task_id": task["id"], "note": "Looks great"})
        self.assertEqual(r3["tasks"][0]["stage"], "done")
        self.assertEqual(r3["tasks"][0]["status"], "done")
        self.assertEqual(r3["tasks"][0]["completed_by"], "owner")

        # Persistence check after reload
        reloaded = OWNBoard(self.folder / "own_board.json").list(self.owner)
        self.assertEqual(reloaded["tasks"][0]["stage"], "done")
        self.assertEqual(len(reloaded["tasks"][0]["sessions"]), 1)

        # Guest cannot use owner-only meta actions
        with self.assertRaises(BoardError) as ctx:
            self.board.manage(self.guest, {"action": "approve", "expected_revision": r3["tasks"][0]["revision"], "task_id": task["id"]})
        self.assertEqual(ctx.exception.code, "denied")


if __name__=="__main__":
    logging.disable(logging.CRITICAL)
    unittest.main()
