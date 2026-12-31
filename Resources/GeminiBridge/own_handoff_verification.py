"""Pure durable handoff verifier. No execution, file IO, or Board mutation.

Only actual authenticated Board handoff events and adapter-verified checkout,
policy, resource lease, and budget observations are admissible. The integrator
must persist returned intent under Board + verification CAS before dispatch.
An intent of 'dispatching' is an at-most-once admission, NOT proof of launch.
After uncertain transport/crash never resend; reconcile exact dispatch with
verified terminal evidence. Result is acceptance evidence, never task completion.
"""
from __future__ import annotations

from copy import deepcopy
import hashlib
import json
import math
import re
import uuid

MAX_JOBS = 100
MAX_BYTES = 128 * 1024
KINDS = {"git_diff_check": 120, "registered_test_suite": 1800}
STATES = {"planned","dispatching","uncertain","cancelled","stale",
          "ready_for_acceptance","return_to_author"}


class VerificationError(ValueError):
    pass


def _require(ok, code):
    if not ok:
        raise VerificationError(code)


def _int(v, lo=0, hi=10**12):
    return type(v) is int and lo <= v <= hi


def _time(v):
    return type(v) in (float,int) and math.isfinite(v) and 0 <= v <= 10**12


def _hex(v,n):
    return isinstance(v,str) and bool(re.fullmatch(r"[0-9a-f]{"+str(n)+"}",v))


def _actor(v):
    return v=="owner" or _hex(v,24)


def _uuid(v):
    if not isinstance(v,str):
        return False
    try:
        u=uuid.UUID(v)
        return str(u)==v and u.version==4
    except ValueError:
        return False


def _job_id(task_id,revision):
    return hashlib.sha256(f"handoff-v1:{task_id}:{revision}".encode()).hexdigest()[:32]


def _dispatch_id(job_id,revision):
    return hashlib.sha256(f"dispatch-v1:{job_id}:{revision}".encode()).hexdigest()[:32]


def _keys(v, keys):
    return isinstance(v,dict) and set(v)==set(keys.split())


def initial_verification_state():
    return {"version":1,"revision":0,"observed_at":0,"jobs":{}}


def _valid_spec(s):
    return (_keys(s,"task_id task_revision handoff_actor checkout_id device_id recipe_id recipe_revision kind timeout_seconds units integration_owner")
            and _hex(s["task_id"],32) and _int(s["task_revision"],1) and _actor(s["handoff_actor"])
            and _uuid(s["checkout_id"]) and _uuid(s["device_id"]) and _uuid(s["recipe_id"])
            and _int(s["recipe_revision"],1) and isinstance(s["kind"],str) and s["kind"] in KINDS
            and _int(s["timeout_seconds"],1,KINDS[s["kind"]]) and _int(s["units"],1)
            and _actor(s["integration_owner"]))


def _valid_outcome(actual):
    # No raw stderr, paths, command text, arbitrary messages or log excerpts.
    if not _keys(actual,"kind exit_code duration_ms checks_failed checks_total artifact_sha256"):
        return False
    kind=actual["kind"]
    code=actual["exit_code"]
    return (kind in ("passed","failed","timeout","cancelled") and
            (code is None or _int(code,0,255)) and _int(actual["duration_ms"],0,10**9)
            and _int(actual["checks_failed"],0,10**6) and _int(actual["checks_total"],0,10**6)
            and actual["checks_failed"] <= actual["checks_total"]
            and (actual["artifact_sha256"] is None or _hex(actual["artifact_sha256"],64))
            and (kind!="passed" or (code==0 and actual["checks_failed"]==0))
            and (kind!="failed" or (code not in (None,0) or actual["checks_failed"]>0)))


def _validate(state):
    _require(_keys(state,"version revision observed_at jobs") and type(state["version"]) is int
             and state["version"]==1 and _int(state["revision"]) and _time(state["observed_at"])
             and isinstance(state["jobs"],dict) and len(state["jobs"])<=MAX_JOBS,"invalid_state")
    for jid,j in state["jobs"].items():
        _require(_keys(j,"spec state planned_at dispatch_id dispatch_revision lease_id deadline outcome recipient cancel_requested")
                 and _valid_spec(j["spec"]) and jid==_job_id(j["spec"]["task_id"],j["spec"]["task_revision"])
                 and isinstance(j["state"],str) and j["state"] in STATES and _time(j["planned_at"])
                 and type(j["cancel_requested"]) is bool,"invalid_job")
        if j["dispatch_id"] is None:
            _require(j["dispatch_revision"] is None and j["lease_id"] is None and j["deadline"] is None
                     and j["state"] in ("planned","cancelled","stale") and j["outcome"] is None
                     and j["recipient"] is None and (not j["cancel_requested"] or j["state"]=="cancelled"),"invalid_job")
        else:
            _require(_hex(j["dispatch_id"],32) and _int(j["dispatch_revision"],1,state["revision"])
                     and j["dispatch_id"]==_dispatch_id(jid,j["dispatch_revision"])
                     and _hex(j["lease_id"],32) and _time(j["deadline"]) and j["state"]!="planned","invalid_job")
            if j["state"] in ("dispatching","uncertain"):
                _require(j["outcome"] is None and j["recipient"] is None,"invalid_job")
            else:
                _require(_valid_outcome(j["outcome"]),"invalid_outcome")
                expected=("ready_for_acceptance" if j["outcome"]["kind"]=="passed" else
                          "cancelled" if j["outcome"]["kind"]=="cancelled" else "return_to_author")
                _require(j["state"] in (expected,"stale") and
                         j["recipient"]==(j["spec"]["handoff_actor"] if j["state"]=="return_to_author" else None),
                         "invalid_outcome")
    _require(len(json.dumps(state,separators=(",",":")).encode())<=MAX_BYTES,"state_capacity")


def _cas(state,expected_revision,now):
    _validate(state)
    _require(_int(expected_revision) and expected_revision==state["revision"],"revision_conflict")
    _require(_time(now) and now>=state["observed_at"],"clock_regression")
    return deepcopy(state)


def _bump(s,now):
    s["revision"]+=1
    s["observed_at"]=now
    _validate(s)
    return s


def _spec(task, recipe):
    # last_handoff is captured by actual Board mutation adapter; current Board
    # v2's handoff_note alone is not provenance. Do not reconstruct an event.
    _require(_keys(task,"id revision status last_handoff") and _hex(task["id"],32)
             and _int(task["revision"],1) and _keys(task["last_handoff"],"revision actor")
             and _int(task["last_handoff"]["revision"],1) and task["last_handoff"]["revision"]==task["revision"]
             and _actor(task["last_handoff"]["actor"]),"not_current_handoff")
    _require(task["status"]=="todo","task_not_ready")
    _require(_keys(recipe,"checkout_id device_id recipe_id recipe_revision kind timeout_seconds units integration_owner"),
             "invalid_recipe")
    spec={**recipe,"task_id":task["id"],"task_revision":task["revision"],"handoff_actor":task["last_handoff"]["actor"]}
    _require(_valid_spec(spec),"invalid_recipe")
    return spec


def _authorize(spec, access, now):
    # All access fields are authoritative local adapter outputs, not remote
    # caller parameters. Explicit recipe approval means no arbitrary command.
    _require(_keys(access,"checkout_id device_id recipe_id recipe_revision integration_owner lease_id verified_until scope_verified resource_conflict remaining_units")
             and all(access[k]==spec[k] for k in ("checkout_id","device_id","recipe_id","recipe_revision","integration_owner"))
             and _hex(access["lease_id"],32) and _time(access["verified_until"]) and now<access["verified_until"],
             "unverified_access")
    _require(access["scope_verified"] is True and access["resource_conflict"] is False,"scope_or_resource_conflict")
    _require(_int(access["remaining_units"]) and access["remaining_units"]>=spec["units"],"budget_unavailable")


def plan_handoff(state, *, expected_revision, task, recipe, access, now):
    s=_cas(state,expected_revision,now)
    spec=_spec(task,recipe)
    _authorize(spec,access,now)
    jid=_job_id(spec["task_id"],spec["task_revision"])
    if jid in s["jobs"]:
        _require(s["jobs"][jid]["spec"]==spec,"handoff_conflict")
        return s,jid
    # A new handoff cannot bypass a possibly still-running verifier.
    _require(not any(j["spec"]["task_id"]==spec["task_id"] and j["state"] in ("planned","dispatching","uncertain")
                     for j in s["jobs"].values()),"unresolved_prior_verifier")
    _require(len(s["jobs"])<MAX_JOBS,"job_capacity")
    s["jobs"][jid]={"spec":spec,"state":"planned","planned_at":now,"dispatch_id":None,
                    "dispatch_revision":None,"lease_id":None,"deadline":None,"outcome":None,"recipient":None,"cancel_requested":False}
    return _bump(s,now),jid


def prepare_dispatch(state, *, expected_revision, job_id, task, recipe, access, actor, now):
    """Persist returned state before sending any actual execution.
    Only returned dispatch admission from the successful CAS is sendable.
    After restart/uncertain acknowledgement, do not reconstruct or resend it.
    """
    s=_cas(state,expected_revision,now)
    j=s["jobs"].get(job_id)
    _require(j is not None and j["state"]=="planned","dispatch_not_admissible")
    spec=_spec(task,recipe)
    _require(j["spec"]==spec and actor==spec["integration_owner"],"stale_or_wrong_owner")
    _authorize(spec,access,now)
    # No execution can be admitted if the verified resource lease/policy is
    # shorter than the entire bounded recipe execution window.
    _require(access["verified_until"]>=now+spec["timeout_seconds"],"lease_too_short")
    revision=s["revision"]+1
    dispatch_id=_dispatch_id(job_id,revision)
    j.update(state="dispatching",dispatch_id=dispatch_id,dispatch_revision=revision,
             lease_id=access["lease_id"],deadline=now+spec["timeout_seconds"])
    s=_bump(s,now)
    return s,{"job_id":job_id,"dispatch_id":dispatch_id,"lease_id":j["lease_id"],
              "deadline":j["deadline"],"spec":deepcopy(spec)}


def mark_uncertain(state, *, expected_revision, job_id, dispatch_id, actor, now):
    s=_cas(state,expected_revision,now)
    j=s["jobs"].get(job_id)
    _require(j is not None and j["state"] in ("dispatching","uncertain")
             and j["dispatch_id"]==dispatch_id
             and actor in ("owner",j["spec"]["integration_owner"]),"unknown_dispatch")
    if j["state"]=="uncertain":
        return s
    j["state"]="uncertain"
    return _bump(s,now)


def cancel_job(state, *, expected_revision, job_id, actor, now):
    """A cancellation request after admission is uncertain until terminal evidence.
    Never reports that a process stopped just because a task was cancelled.
    """
    s=_cas(state,expected_revision,now)
    j=s["jobs"].get(job_id)
    _require(j is not None and actor in ("owner",j["spec"]["integration_owner"],j["spec"]["handoff_actor"]),
             "wrong_owner_or_job")
    _require(j["state"] in ("planned","dispatching","uncertain","cancelled"),"terminal_job")
    if j["cancel_requested"]:
        return s
    j["cancel_requested"]=True
    if j["state"]=="planned":
        j["state"]="cancelled"
    elif j["state"]=="dispatching":
        j["state"]="uncertain"
    return _bump(s,now)


def _same_handoff(task,spec):
    return (isinstance(task,dict) and task.get("id")==spec["task_id"]
            and task.get("revision")==spec["task_revision"] and task.get("status")=="todo"
            and task.get("last_handoff")=={"revision":spec["task_revision"],"actor":spec["handoff_actor"]})


def record_outcome(state, *, expected_revision, job_id, dispatch_id, lease_id, actor, task, outcome,
                   verified_terminal, now):
    """Record bounded trusted terminal evidence, never complete task.
    Adapter must prove exact dispatch/lease/owner and actual terminal process.
    If current task changed, preserve evidence as stale with no routing.
    """
    s=_cas(state,expected_revision,now)
    j=s["jobs"].get(job_id)
    _require(j is not None and j["dispatch_id"]==dispatch_id and j["lease_id"]==lease_id
             and actor==j["spec"]["integration_owner"] and verified_terminal is True,"unverified_result")
    _require(_valid_outcome(outcome),"invalid_outcome")
    if j["outcome"] is not None:
        _require(j["outcome"]==outcome,"result_conflict")
        return s
    _require(j["state"] in ("dispatching","uncertain"),"result_not_admissible")
    stale=not _same_handoff(task,j["spec"]) or (j["cancel_requested"] and outcome["kind"]!="cancelled")
    kind=outcome["kind"]
    # A reported pass after the admitted deadline is not acceptance.
    if kind=="passed" and (now>=j["deadline"] or outcome["duration_ms"]>1000*j["spec"]["timeout_seconds"]):
        stale=True
    status=("stale" if stale else "ready_for_acceptance" if kind=="passed"
            else "cancelled" if kind=="cancelled" else "return_to_author")
    j.update(state=status,outcome=deepcopy(outcome),
             recipient=j["spec"]["handoff_actor"] if status=="return_to_author" else None)
    return _bump(s,now)


def verification_projection(state, job_id, task, *, now):
    """Current status: do not mistake historical evidence for acceptance of
    a revised task. An overdue dispatch is uncertain, not proof of stop.
    Persist mark_uncertain before any reconciliation attempt.
    """
    _validate(state)
    _require(_time(now) and now>=state["observed_at"],"clock_regression")
    j=state["jobs"].get(job_id)
    _require(j is not None,"unknown_job")
    status=j["state"]
    if status=="dispatching" and now>=j["deadline"]:
        status="uncertain"
    if status in ("ready_for_acceptance","return_to_author") and not _same_handoff(task,j["spec"]):
        status="stale"
    return {"job_id":job_id,"state":status,"task_revision":j["spec"]["task_revision"],
            "recipient":j["recipient"] if status=="return_to_author" else None,
            "outcome":deepcopy(j["outcome"])}
