import json
import unittest
import uuid

from own_project_registry import (
    RegistryError, initial_registry, register_project, register_checkout,
    match_checkout, attach_task, unlink_task, task_association, MAX_HISTORY
)


def uid(n):
    return str(uuid.UUID(int=n, version=4))

P1,P2,C1,C2,D1,D2 = map(uid,range(1,7))
T1,T2 = "1"*32,"2"*32
REMOTE="9"*64


def evidence(**kw):
    e = dict(device_id=D1,root="/fixtures/repo",cwd="/fixtures/repo/src",
             root_id="a"*64,worktree_id="b"*64,remote_id=REMOTE,
             observed_at=100,verified_until=220,verified=True)
    return dict(e,**kw)


class RegistryTests(unittest.TestCase):
    def setUp(self):
        self.s=initial_registry()
        self.now=101
        self.s=register_project(self.s,expected_revision=0,project_id=P1,name="Project",remote_id=REMOTE)

    def register(self, checkout=C1, project=P1, ev=None):
        self.s=register_checkout(self.s,expected_revision=self.s["revision"],checkout_id=checkout,
                                 project_id=project,evidence=ev or evidence(),now=self.now)

    def attach(self, task=T1, checkout=C1, ev=None, ids=None):
        self.s=attach_task(self.s,expected_revision=self.s["revision"],task_id=task,
                           checkout_id=checkout,board_task_ids={T1,T2} if ids is None else ids,
                           evidence=ev or evidence(),now=self.now)

    def match(self, ev=None):
        return match_checkout(self.s,ev or evidence(),now=self.now)

    def error(self, code, action):
        with self.assertRaisesRegex(RegistryError,"^"+code+"$"):
            action()

    def test_legacy_default_and_exact_association_json_roundtrip(self):
        self.assertIsNone(task_association(initial_registry(),T1))
        self.assertEqual(self.match()["reason"],"owner_selection_required")
        before=json.dumps(self.s)
        self.register()
        self.assertNotEqual(before,json.dumps(self.s))
        self.assertEqual(self.match(),dict(reason="exact_match",checkout_id=C1,project_id=P1,suggested_project_ids=[]))
        self.attach()
        self.s=json.loads(json.dumps(self.s))
        self.assertEqual(task_association(self.s,T1),{"checkout_id":C1,"project_id":P1})
        self.assertNotIn("/fixtures",json.dumps(task_association(self.s,T1)))
        rev=self.s["revision"];self.attach();self.assertEqual(self.s["revision"],rev)
        self.s=unlink_task(self.s,expected_revision=rev,task_id=T1,checkout_id=C1)
        self.assertIsNone(task_association(self.s,T1))
        self.assertEqual([x["action"] for x in self.s["history"]],["attach","unlink"])
        self.assertEqual(self.s["history"][0]["checkout_id"],C1)
        self.attach()
        self.assertEqual([x["action"] for x in self.s["history"]],["attach","unlink","attach"])

    def test_distinct_clones_same_remote_and_same_name_no_merge(self):
        self.register()
        self.s=register_project(self.s,expected_revision=self.s["revision"],project_id=P2,name="Project",remote_id=REMOTE)
        other=evidence(root="/fixtures/other",cwd="/fixtures/other",root_id="c"*64,worktree_id="d"*64)
        match=self.match(other)
        self.assertEqual(match["reason"],"owner_selection_required")
        self.assertEqual(match["suggested_project_ids"],sorted([P1,P2]))
        self.assertIsNone(match["checkout_id"])
        self.error("checkout_evidence_mismatch",lambda:self.attach(ev=other))
        self.register(C2,P2,other)
        self.assertEqual(self.match(other)["checkout_id"],C2)
        self.assertEqual(self.match()["checkout_id"],C1)

    def test_exact_identity_conflicts_and_cross_device(self):
        self.register()
        for changed in (evidence(root_id="c"*64),evidence(worktree_id="c"*64),
                        evidence(root="/fixtures/moved",cwd="/fixtures/moved"),
                        evidence(root="/FIXTURES/REPO",cwd="/FIXTURES/REPO")):
            self.assertEqual(self.match(changed)["reason"],"checkout_identity_conflict")
            self.error("duplicate_checkout_identity",lambda:self.register(C2,P1,changed))
        self.error("duplicate_checkout_identity",lambda:self.register(C2,P1,evidence()))
        # Identical path on another verified device is a distinct checkout.
        second=evidence(device_id=D2)
        self.assertEqual(self.match(second)["reason"],"owner_selection_required")
        self.register(C2,P1,second)
        self.assertEqual(self.match(second)["checkout_id"],C2)

    def test_fresh_verified_cwd_and_no_path_guess(self):
        self.register()
        for invalid in (evidence(verified=False),evidence(cwd="/fixtures/repository"),
                        evidence(cwd="/fixtures/repo/../outside"),evidence(root="/fixtures/./repo"),
                        evidence(root_id="something"),evidence(observed_at=102),
                        evidence(verified_until=101),evidence(observed_at=0,verified_until=500)):
            if invalid["observed_at"]==0:
                self.now=130
            self.assertEqual(self.match(invalid)["reason"],"unverified_evidence")
            self.now=101
        self.assertEqual(self.match(evidence(cwd="/fixtures/repo/sub"))["reason"],"exact_match")
        self.assertEqual(self.match(evidence(remote_id=None))["reason"],"exact_match")
        self.assertEqual(self.match(evidence(root="/fixtures/new",cwd="/fixtures/new",
                    root_id="c"*64,worktree_id="d"*64,remote_id=None))["reason"],"unregistered_checkout")

    def test_cas_explicit_unlink_before_move_and_board_task_ids(self):
        self.register()
        other=evidence(root="/fixtures/other",cwd="/fixtures/other",root_id="c"*64,worktree_id="d"*64)
        self.register(C2,P1,other)
        self.error("unknown_task",lambda:self.attach(ids={T2}))
        self.attach()
        self.error("task_already_linked",lambda:self.attach(checkout=C2,ev=other))
        old=self.s["revision"]-1
        self.error("revision_conflict",lambda:unlink_task(self.s,expected_revision=old,task_id=T1,checkout_id=C1))
        self.error("link_conflict",lambda:unlink_task(self.s,expected_revision=self.s["revision"],task_id=T1,checkout_id=C2))
        self.s=unlink_task(self.s,expected_revision=self.s["revision"],task_id=T1,checkout_id=C1)
        self.attach(checkout=C2,ev=other)
        self.assertEqual(task_association(self.s,T1)["checkout_id"],C2)

    def test_reject_tampered_history_and_credential_remote(self):
        self.register();self.attach()
        corrupt=json.loads(json.dumps(self.s));corrupt["links"][T1]=C2
        self.error("invalid_links",lambda:task_association(corrupt,T1))
        self.error("invalid_project",lambda:register_project(self.s,expected_revision=self.s["revision"],
                   project_id=P2,name="Other",remote_id="https://user:secret@example.com/path"))
        self.assertEqual(self.match(evidence(remote_id="https://user:secret@example.com/path"))["reason"],"unverified_evidence")

    def test_reserved_unlink_capacity(self):
        self.register()
        for _ in range(MAX_HISTORY//2):
            self.attach()
            self.s=unlink_task(self.s,expected_revision=self.s["revision"],task_id=T1,checkout_id=C1)
        self.assertEqual(len(self.s["history"]),MAX_HISTORY)
        self.error("link_capacity",lambda:self.attach())

if __name__ == "__main__":
    unittest.main()
