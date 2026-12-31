import json
import unittest
import uuid

from own_handoff_verification import (
    VerificationError,initial_verification_state,plan_handoff,prepare_dispatch,
    mark_uncertain,cancel_job,record_outcome,verification_projection
)


def uid(n):
    return str(uuid.UUID(int=n,version=4))


AUTHOR="a"*24
INTEGRATOR="b"*24
TASK="1"*32
RECIPE=uid(1)
CHECKOUT=uid(2)
DEVICE=uid(3)
LEASE="2"*32


class VerificationTests(unittest.TestCase):
    def setUp(self):
        self.s=initial_verification_state()
        self.now=100
        self.task=dict(id=TASK,revision=7,status="todo",last_handoff={"revision":7,"actor":AUTHOR})
        self.recipe=dict(checkout_id=CHECKOUT,device_id=DEVICE,recipe_id=RECIPE,recipe_revision=1,
                         kind="git_diff_check",timeout_seconds=30,units=2,integration_owner=INTEGRATOR)
        self.access={k:self.recipe[k] for k in ("checkout_id","device_id","recipe_id","recipe_revision","integration_owner")}
        self.access.update(lease_id=LEASE,verified_until=200,scope_verified=True,
                           resource_conflict=False,remaining_units=4)
        self.outcome=dict(kind="passed",exit_code=0,duration_ms=300,checks_failed=0,
                          checks_total=2,artifact_sha256="f"*64)
    def err(self,code,action):
        with self.assertRaisesRegex(VerificationError,"^"+code+"$"):
            action()
    def plan(self,**overrides):
        args=dict(expected_revision=self.s["revision"],task=self.task,recipe=self.recipe,
                  access=self.access,now=self.now);args.update(overrides)
        self.s,self.jid=plan_handoff(self.s,**args)
    def dispatch(self,**overrides):
        args=dict(expected_revision=self.s["revision"],job_id=self.jid,task=self.task,recipe=self.recipe,
                  access=self.access,actor=INTEGRATOR,now=self.now);args.update(overrides)
        self.s,self.dispatch_info=prepare_dispatch(self.s,**args)
        self.did=self.dispatch_info["dispatch_id"]
    def record(self,**overrides):
        args=dict(expected_revision=self.s["revision"],job_id=self.jid,dispatch_id=self.did,lease_id=LEASE,actor=INTEGRATOR,
                  task=self.task,outcome=self.outcome,verified_terminal=True,now=self.now)
        args.update(overrides);self.s=record_outcome(self.s,**args)
    def projection(self,task=None):
        return verification_projection(self.s,self.jid,self.task if task is None else task,now=self.now)

    def test_idempotent_and_cas_pass_not_completion(self):
        original=self.task.copy();self.plan();first=self.jid
        rev=self.s["revision"];self.plan();self.assertEqual(first,self.jid);self.assertEqual(rev,self.s["revision"])
        self.err("revision_conflict",lambda:self.plan(expected_revision=0))
        self.dispatch();self.assertEqual(self.dispatch_info["lease_id"],LEASE)
        self.err("dispatch_not_admissible",lambda:self.dispatch())
        self.s=json.loads(json.dumps(self.s));self.now=101
        self.record()
        self.assertEqual(self.projection()["state"],"ready_for_acceptance")
        self.assertEqual(self.task,original)
        rev=self.s["revision"];self.record();self.assertEqual(self.s["revision"],rev)
        self.assertEqual(self.projection(dict(self.task,revision=8))["state"],"stale")

    def test_reject_unverified_and_stale_owner_scope(self):
        self.err("not_current_handoff",lambda:self.plan(task=dict(self.task,revision=8)))
        self.err("task_not_ready",lambda:self.plan(task=dict(self.task,status="cancelled")))
        for bad in (dict(self.access,verified_until=99),dict(self.access,checkout_id=uid(9)),
                    dict(self.access,device_id=uid(9)),dict(self.access,recipe_revision=2)):
            self.err("unverified_access",lambda:self.plan(access=bad))
        self.err("scope_or_resource_conflict",lambda:self.plan(access=dict(self.access,scope_verified=False)))
        self.err("scope_or_resource_conflict",lambda:self.plan(access=dict(self.access,resource_conflict=True)))
        self.err("budget_unavailable",lambda:self.plan(access=dict(self.access,remaining_units=None)))
        self.err("invalid_recipe",lambda:self.plan(recipe=dict(self.recipe,command="arbitrary")))
        self.plan()
        self.err("stale_or_wrong_owner",lambda:self.dispatch(actor=AUTHOR))
        self.err("lease_too_short",lambda:self.dispatch(access=dict(self.access,verified_until=110)))
        self.err("task_not_ready",lambda:self.dispatch(task=dict(self.task,status="blocked")))
        self.err("scope_or_resource_conflict",
                 lambda:self.dispatch(access=dict(self.access,resource_conflict=True)))

    def test_failure_returns_same_handoff_author_not_integrator(self):
        self.plan();self.dispatch();self.now=102
        outcome=dict(self.outcome,kind="failed",exit_code=1,checks_failed=1)
        self.record(outcome=outcome)
        self.assertEqual(self.projection()["state"],"return_to_author")
        self.assertEqual(self.projection()["recipient"],AUTHOR)
        self.err("result_conflict",lambda:self.record())

    def test_uncertain_no_retry_and_verified_reconcile(self):
        self.plan();self.dispatch();self.now=131
        self.assertEqual(self.projection()["state"],"uncertain")
        self.s=mark_uncertain(self.s,expected_revision=self.s["revision"],job_id=self.jid,
                              dispatch_id=self.did,actor=INTEGRATOR,now=self.now)
        self.err("dispatch_not_admissible",lambda:self.dispatch())
        self.err("unverified_result",lambda:self.record(verified_terminal=False))
        self.err("unverified_result",lambda:self.record(dispatch_id="3"*32))
        self.err("unverified_result",lambda:self.record(lease_id="3"*32))
        self.err("unverified_result",lambda:self.record(actor=AUTHOR))
        new_task=dict(self.task,revision=8,last_handoff={"revision":8,"actor":AUTHOR})
        self.err("unresolved_prior_verifier",lambda:self.plan(task=new_task))
        self.record(outcome=dict(self.outcome,kind="timeout",exit_code=None))
        self.assertEqual(self.projection()["state"],"return_to_author")
        self.plan(task=new_task)
        self.assertEqual(self.s["jobs"][self.jid]["state"],"planned")

    def test_cancelled_or_stale_outcome_never_acceptance(self):
        self.plan();self.dispatch()
        self.s=cancel_job(self.s,expected_revision=self.s["revision"],job_id=self.jid,actor=AUTHOR,now=self.now)
        self.assertEqual(self.projection()["state"],"uncertain")
        self.record()
        self.assertEqual(self.projection()["state"],"stale")
        self.s=initial_verification_state();self.plan();self.dispatch()
        self.record(task=dict(self.task,status="cancelled"))
        self.assertEqual(self.projection()["state"],"stale")
        self.s=initial_verification_state();self.plan();self.dispatch()
        self.now=131;self.record()
        self.assertEqual(self.projection()["state"],"stale")

    def test_bounded_result_and_cancel_before_dispatch(self):
        self.plan()
        self.s=cancel_job(self.s,expected_revision=self.s["revision"],job_id=self.jid,actor="owner",now=self.now)
        self.err("dispatch_not_admissible",lambda:self.dispatch())
        self.s=initial_verification_state();self.plan();self.dispatch()
        self.err("invalid_outcome",lambda:self.record(outcome=dict(self.outcome,stderr="/private/token")))
        self.err("invalid_outcome",lambda:self.record(outcome=dict(self.outcome,exit_code=1)))
        self.err("invalid_outcome",lambda:self.record(outcome=dict(self.outcome,checks_total=10**7)))
        self.err("clock_regression",lambda:self.record(now=99))

if __name__=="__main__":
    unittest.main()
