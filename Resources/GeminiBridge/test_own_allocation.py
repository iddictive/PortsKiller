import json
import unittest

from own_allocation import AllocationError, initial_state, plan, reserve, schedule, transition


def task(id, **kw):
    base = dict(id=id, status="todo", depends=[], workspace="w", branch="main",
                read=[], write=["src"], integration=False, capabilities=["edit"],
                units=3, priority=5, provider=None)
    return dict(base, **kw)


class AllocationTests(unittest.TestCase):
    def setUp(self):
        self.now = 100
        self.w = {"w": dict(root="/fixtures/project", verified_until=1000,
                            enabled=True, takeover=False, integration_owner="p",
                            read=["."], write=["src", "docs"])}
        self.p = {"p": dict(capabilities=["edit"], workspaces=["w"],
                           verified_until=1000, available=True, remaining_units=10,
                           slots=3, priority=1),
                  "q": dict(capabilities=["edit"], workspaces=["w"],
                           verified_until=1000, available=True, remaining_units=20,
                           slots=3, priority=2)}
        self.s = initial_state()

    def reserve(self, tasks, id, **kw):
        return reserve(tasks, self.w, self.p, self.s, task_id=id,
                       expected_revision=self.s["revision"], now=self.now, **kw)

    def decisions(self, tasks):
        return {r["task"]: (r["reason"], r["provider"])
                for r in plan(tasks, self.w, self.p, self.s, now=self.now)}

    def error(self, message, fn):
        with self.assertRaisesRegex(AllocationError, "^"+message+"$"):
            fn()

    def test_deterministic_dag_and_json_roundtrip(self):
        a, b, c = task("a"), task("b", depends=["a"]), task("c", priority=9, write=["docs"])
        tasks = [a,b,c]
        ordered = plan(tasks,self.w,self.p,self.s,now=self.now)
        self.assertEqual([x["task"] for x in ordered], ["c","a","b"])
        self.assertEqual(ordered, plan(list(reversed(tasks)),self.w,self.p,self.s,now=self.now))
        self.assertEqual(self.decisions(tasks)["b"], ("dependency_pending",None))
        new, lease = self.reserve(tasks,"a")
        self.assertEqual(self.s, initial_state())
        self.s = json.loads(json.dumps(new))
        self.assertEqual(self.decisions(tasks)["a"], ("already_leased",None))
        self.assertEqual(self.decisions([dict(a,status="done"),b,c])["b"], ("dependency_pending",None))
        self.now = 101
        self.s = transition(self.s, lease_id=lease["id"], expected_revision=1, now=self.now,
                            action="reconcile", verified_stopped=True)
        self.assertEqual(self.decisions([dict(a,status="done"),b,c])["b"], ("ready","p"))

    def test_conflict_paths_branch_readers_and_manual(self):
        a = task("a",write=["src/É"])
        same_branch = task("b",write=["docs"],provider="q")
        same_path = task("c",branch="dev",write=["src/e\u0301/one"],provider="q")
        reader = task("d",branch="dev",write=[],read=["src/É"])
        other = task("e",branch="dev",write=["docs"])
        tasks = [a,same_branch,same_path,reader,other]
        self.s,_ = self.reserve(tasks,"a")
        self.assertEqual(self.decisions(tasks)["b"][0],"resource_conflict")
        self.assertEqual(self.decisions(tasks)["c"][0],"resource_conflict")
        self.assertEqual(self.decisions(tasks)["d"][0],"resource_conflict")
        self.assertEqual(self.decisions(tasks)["e"][0],"ready")
        self.error("resource_conflict", lambda:self.reserve(tasks,"b",preferred_provider="q"))
        self.s = initial_state()
        readers = [task("r1",read=["src"],write=[]), task("r2",read=["src"],write=[])]
        self.s,_ = self.reserve(readers,"r1")
        self.assertEqual(self.decisions(readers)["r2"],("ready","p"))

    def test_cycles_unknown_and_scope(self):
        self.error("dependency_cycle",lambda:self.decisions([task("a",depends=["b"]),task("b",depends=["a"])]))
        self.error("unknown_dependency",lambda:self.decisions([task("a",depends=["none"])]))
        self.error("invalid_path",lambda:self.decisions([task("a",write=["src/../x"])]))
        self.assertEqual(self.decisions([task("a",write=["secrets"])])["a"][0],"scope_denied")
        self.assertEqual(self.decisions([task("a",workspace="absent")])["a"][0],"workspace_unverified")
        self.w["alias"] = dict(self.w["w"], root="/fixtures/project/src")
        self.error("overlapping_workspaces",lambda:self.decisions([task("a")]))

    def test_budget_unknown_capacity_provider_and_takeover(self):
        tasks=[task("a",provider="p"),task("b",branch="dev",write=["docs"],provider="p")]
        self.p["p"]["remaining_units"]=None
        self.assertEqual(self.decisions(tasks)["a"][0],"unknown_budget")
        self.p["p"]["remaining_units"]=5
        self.s,_ = self.reserve(tasks,"a")
        self.assertEqual(self.decisions(tasks)["b"][0],"budget_exhausted")
        self.p["p"]["remaining_units"]=100
        self.p["p"]["slots"]=1
        self.assertEqual(self.decisions(tasks)["b"][0],"provider_capacity")
        self.assertEqual(self.decisions([task("c",provider="unknown",branch="dev",write=["docs"])])["c"][0],"unknown_provider")
        self.w["w"]["takeover"]=True
        self.assertEqual(self.decisions(tasks)["b"][0],"owner_takeover")

    def test_stale_cancel_heartbeat_and_reconcile(self):
        tasks=[task("a"),task("b")]
        self.s,l=self.reserve(tasks,"a",ttl=30)
        def step(action, **kw):
            return transition(self.s,lease_id=l["id"],expected_revision=self.s["revision"],
                              now=self.now,action=action,**kw)
        self.now=110
        self.error("heartbeat_denied",lambda:step("heartbeat",provider="q"))
        self.error("heartbeat_scope_changed",lambda:step("heartbeat",provider="p",
                  tasks=[dict(tasks[0],status="cancelled"),tasks[1]],workspaces=self.w,providers=self.p))
        self.s=step("heartbeat",provider="p",ttl=30,tasks=tasks,workspaces=self.w,providers=self.p)
        self.now=141
        self.assertEqual(self.decisions(tasks)["a"][0],"stale_lease")
        self.assertEqual(self.decisions(tasks)["b"][0],"stale_conflict")
        self.error("stale_conflict",lambda:self.reserve(tasks,"b"))
        self.error("heartbeat_denied",lambda:step("heartbeat",provider="p"))
        self.s=step("request_cancel")
        self.error("stop_unverified",lambda:step("reconcile"))
        self.s=step("reconcile",verified_stopped=True)
        self.assertEqual(self.decisions([dict(tasks[0],status="cancelled"),tasks[1]])["b"][0],"ready")

    def test_approval_and_integration_owner_and_workspace_changed(self):
        for status in ("blocked","cancelled","approval_pending","done","claimed"):
            self.assertEqual(self.decisions([task("a",status=status)])["a"][0],"task_"+status)
        tasks=[task("a",integration=True),task("b",branch="dev",write=["docs"])]
        self.error("integration_owner_required",lambda:self.reserve(tasks,"a",preferred_provider="q"))
        self.s,l = self.reserve(tasks,"a")
        self.assertEqual(l["provider"],"p")
        self.assertEqual(self.decisions(tasks)["b"][0],"resource_conflict")
        self.w["w"]["root"]="/fixtures/moved"
        self.assertEqual(self.decisions(tasks)["b"][0],"unresolved_workspace_lease")

    def test_batch_schedule_and_clock_regression(self):
        tasks=[task("b"),task("a",priority=9),task("c",branch="dev",write=["docs"])]
        new, outcomes=schedule(tasks,self.w,self.p,self.s,now=100,expected_revision=0)
        self.assertEqual([x["reason"] for x in outcomes],["ready","resource_conflict","ready"])
        self.assertEqual(len(new["leases"]),2)
        self.assertEqual(new["revision"],2)
        self.assertEqual((new,outcomes),schedule(list(reversed(tasks)),self.w,self.p,self.s,now=100,expected_revision=0))
        self.error("clock_regression",lambda:plan(tasks,self.w,self.p,new,now=99))

    def test_cas(self):
        t=[task("a")]
        self.s,_=self.reserve(t,"a")
        self.error("revision_conflict",lambda:reserve(t,self.w,self.p,self.s,task_id="a",expected_revision=0,now=100))


if __name__ == "__main__":
    unittest.main()
