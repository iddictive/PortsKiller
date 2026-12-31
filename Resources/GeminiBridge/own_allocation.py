"""Pure OWN allocation governor.

Inputs are authoritative Board projections, verified local workspace identity and
provider observations, not MCP caller declarations. Caller persists resulting
state using the Board lock/CAS before dispatch. No IO, execution or automatic
lease release. Filesystem adapter must enforce resolved scopes at operation time;
lexical claims are not a sandbox or proof of process termination.
"""
from __future__ import annotations

from copy import deepcopy
import hashlib
import math
import re
import unicodedata

ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9_-]{0,95}\Z")
STATUSES = {"todo", "claimed", "blocked", "done", "cancelled", "approval_pending"}
MAX_TASKS = 500
MAX_LEASES = 500
MAX_TTL = 3600


class AllocationError(ValueError):
    """Input or transition inadmissible; caller must not dispatch."""


def _require(ok, code):
    if not ok:
        raise AllocationError(code)


def _id(v):
    return isinstance(v, str) and bool(ID.fullmatch(v))


def _int(v, lo=0, hi=10**12):
    return type(v) is int and lo <= v <= hi


def _time(v):
    return type(v) in (int, float) and math.isfinite(v) and 0 <= v <= 10**12


def _path(p):
    # Conservative case-insensitive Unicode matching works on default APFS;
    # may overlock on case-sensitive volumes, but never deliberately underlock.
    _require(isinstance(p, str) and len(p) <= 2048 and "\\" not in p and
             not any(ord(c) < 32 or ord(c) == 127 for c in p), "invalid_path")
    if p == ".":
        return ()
    parts = p.split("/")
    _require(all(x and x not in (".", "..") and not x.startswith("~") for x in parts),
             "invalid_path")
    return tuple(unicodedata.normalize("NFD", x).casefold() for x in parts)


def _overlap(a, b):
    return a[:len(b)] == b or b[:len(a)] == a


def _branch(v):
    return isinstance(v, str) and 0 < len(v) <= 256 and not v.startswith("-") and all(
        _id(part.replace(".", "_")) and not part.endswith(".lock") and ".." not in part
        for part in v.split("/"))


def _strings(seq):
    return isinstance(seq, list) and len(seq) <= 100 and all(_id(x) for x in seq) and len(set(seq)) == len(seq)


def _scopes(seq):
    _require(isinstance(seq, list) and len(seq) <= 100, "invalid_scopes")
    paths = [_path(x) for x in seq]
    _require(len(set(paths)) == len(paths), "duplicate_scopes")
    return paths


def _scope_record(r):
    _require(_id(r["workspace"]) and _branch(r["branch"]), "invalid_workspace_or_branch")
    read, write = _scopes(r["read"]), _scopes(r["write"])
    _require(bool(read or write), "empty_scopes")
    _require(type(r["integration"]) is bool and (not r["integration"] or bool(write)),
             "invalid_integration")
    return read, write


def _conflict(a, b):
    if a["workspace"] != b["workspace"]:
        return False
    ar, aw = _scope_record(a)
    br, bw = _scope_record(b)
    if not aw and not bw:
        return False
    if a["integration"] or b["integration"] or a["branch"] == b["branch"]:
        return True
    return any(_overlap(x, y) for x in aw for y in br + bw) or any(
        _overlap(x, y) for x in bw for y in ar)


def initial_state():
    return {"version": 1, "revision": 0, "observed_at": 0, "leases": []}


def _state(state):
    _require(isinstance(state, dict) and set(state) == {"version", "revision", "observed_at", "leases"}
             and type(state["version"]) is int and state["version"] == 1 and _int(state["revision"])
             and _time(state["observed_at"]) and isinstance(state["leases"], list) and len(state["leases"]) <= MAX_LEASES,
             "invalid_state")
    seen_task, seen_lease = set(), set()
    for lease in state["leases"]:
        _require(isinstance(lease, dict) and set(lease) == {
            "id", "task", "workspace", "root", "branch", "read", "write", "integration",
            "provider", "units", "until", "cancel_requested"
        }, "invalid_lease")
        _require(_id(lease["id"]) and _id(lease["task"]) and _id(lease["provider"]) and
                 _int(lease["units"], 1) and _time(lease["until"]) and
                 type(lease["cancel_requested"]) is bool and lease["task"] not in seen_task
                 and lease["id"] not in seen_lease, "invalid_lease")
        _scope_record(lease)
        _require(isinstance(lease["root"], str) and lease["root"].startswith("/") and lease["root"] != "/", "invalid_root")
        _path(lease["root"][1:])
        seen_task.add(lease["task"]); seen_lease.add(lease["id"])
    # Corrupt overlapping durable leases are not silently repaired.
    leases = state["leases"]
    _require(not any(_conflict(a, b) for i, a in enumerate(leases) for b in leases[i+1:]),
             "overlapping_persisted_leases")


def _inputs(tasks, workspaces, providers, state, now):
    _state(state)
    _require(_time(now) and now >= state["observed_at"], "clock_regression")
    _require(isinstance(tasks, list) and len(tasks) <= MAX_TASKS
             and isinstance(workspaces, dict) and len(workspaces) <= 100
             and isinstance(providers, dict) and len(providers) <= 100, "invalid_inputs")
    # Each registered workspace is one verified physical root, never an alias.
    # Registration must refuse nested/symlink aliases; compare canonical
    # absolute path here as defense in depth, no filesystem IO.
    roots = []
    for key, w in workspaces.items():
        _require(_id(key) and isinstance(w, dict) and set(w) == {
            "root", "verified_until", "enabled", "takeover", "integration_owner",
            "read", "write"
        }, "invalid_workspace")
        root = w["root"]
        _require(isinstance(root, str) and root.startswith("/") and root != "/", "invalid_root")
        parts = _path(root[1:])
        _require(not any(_overlap(parts, other) for other in roots), "overlapping_workspaces")
        roots.append(parts)
        _require(_time(w["verified_until"]) and type(w["enabled"]) is bool and
                 type(w["takeover"]) is bool and (w["integration_owner"] is None or _id(w["integration_owner"])),
                 "invalid_workspace")
        _scopes(w["read"]); _scopes(w["write"])
    for key, p in providers.items():
        _require(_id(key) and isinstance(p, dict) and set(p) == {
            "capabilities", "workspaces", "verified_until", "available",
            "remaining_units", "slots", "priority"
        }, "invalid_provider")
        _require(_strings(p["capabilities"]) and _strings(p["workspaces"])
                 and _time(p["verified_until"]) and type(p["available"]) is bool
                 and (p["remaining_units"] is None or _int(p["remaining_units"]))
                 and _int(p["slots"], 0, 100) and _int(p["priority"], 0, 1000),
                 "invalid_provider")
    by_id = {}
    for task in tasks:
        _require(isinstance(task, dict) and set(task) == {
            "id", "status", "depends", "workspace", "branch", "read", "write",
            "integration", "capabilities", "units", "priority", "provider"
        }, "invalid_task")
        _require(_id(task["id"]) and task["id"] not in by_id and isinstance(task["status"], str) and task["status"] in STATUSES
                 and _strings(task["depends"]) and _strings(task["capabilities"])
                 and _int(task["units"], 1) and _int(task["priority"], 0, 1000)
                 and (task["provider"] is None or _id(task["provider"])), "invalid_task")
        _scope_record(task)
        by_id[task["id"]] = task
    # Deterministic Kahn check rejects cycle even if currently blocked/done.
    outstanding = {k: set(t["depends"]) for k, t in by_id.items()}
    _require(all(d <= by_id.keys() for d in outstanding.values()), "unknown_dependency")
    while outstanding:
        ready = {k for k, d in outstanding.items() if not d}
        _require(bool(ready), "dependency_cycle")
        outstanding = {k: d-ready for k, d in outstanding.items() if k not in ready}
    return by_id


def _reason(task, by_id, workspaces, providers, leases, now, preferred=None):
    t = task
    held = next((l for l in leases if l["task"] == t["id"]), None)
    if held:
        return ("stale_lease" if held["until"] <= now else
                "cancel_requested" if held["cancel_requested"] else "already_leased"), None
    if t["status"] != "todo":
        return "task_" + t["status"], None
    if any(by_id[d]["status"] != "done" or any(l["task"] == d for l in leases) for d in t["depends"]):
        return "dependency_pending", None
    w = workspaces.get(t["workspace"])
    if not w or not w["enabled"] or w["verified_until"] <= now:
        return "workspace_unverified", None
    if w["takeover"]:
        return "owner_takeover", None
    read, write = _scope_record(t)
    for paths, root_scope in ((read, w["read"] + w["write"]), (write, w["write"])):
        roots = [_path(x) for x in root_scope]
        if any(not any(p[:len(r)] == r for r in roots) for p in paths):
            return "scope_denied", None
    for l in leases:
        # A removed/re-registered workspace identity can't silently release
        # outstanding resource claims.
        if l["workspace"] not in workspaces or l["root"] != workspaces[l["workspace"]]["root"]:
            return "unresolved_workspace_lease", None
        if _conflict(t, l):
            return ("stale_conflict" if l["until"] <= now else "resource_conflict"), None
    if preferred is not None and t["provider"] not in (None, preferred):
        return "provider_assignment_conflict", None
    wanted = preferred or t["provider"]
    if t["integration"]:
        owner = w["integration_owner"]
        if not owner or wanted not in (None, owner):
            return "integration_owner_required", None
        wanted = owner
    if wanted and wanted not in providers:
        return "unknown_provider", None
    choices = []
    reasons = set()
    for pid, p in providers.items():
        if wanted and wanted != pid:
            continue
        used = [l for l in leases if l["provider"] == pid]
        if not p["available"] or p["verified_until"] <= now:
            reasons.add("provider_unavailable")
        elif t["workspace"] not in p["workspaces"] or not set(t["capabilities"]) <= set(p["capabilities"]):
            reasons.add("provider_scope_or_capability")
        elif p["remaining_units"] is None:
            reasons.add("unknown_budget")
        elif len(used) >= p["slots"]:
            reasons.add("provider_capacity")
        elif sum(l["units"] for l in used) + t["units"] > p["remaining_units"]:
            reasons.add("budget_exhausted")
        else:
            choices.append((p["priority"], pid))
    if choices:
        return "ready", min(choices)[1]
    order = ("unknown_budget", "budget_exhausted", "provider_capacity",
             "provider_scope_or_capability", "provider_unavailable")
    return next((r for r in order if r in reasons), "unknown_provider"), None


def plan(tasks, workspaces, providers, state, *, now):
    """Ordered candidate decisions from one snapshot, not reservations.
    Recompute with CAS after each reserve before actual dispatch.
    """
    by_id = _inputs(tasks, workspaces, providers, state, now)
    result = []
    for t in sorted(tasks, key=lambda t: (-t["priority"], t["id"])):
        reason, provider = _reason(t, by_id, workspaces, providers, state["leases"], now)
        result.append({"task": t["id"], "reason": reason, "provider": provider})
    return result


def reserve(tasks, workspaces, providers, state, *, task_id, expected_revision,
            now, ttl=300, preferred_provider=None):
    """Pure CAS proposal. Manual override is only preference, never authority."""
    by_id = _inputs(tasks, workspaces, providers, state, now)
    _require(_int(expected_revision) and state["revision"] == expected_revision, "revision_conflict")
    _require(_int(ttl, 30, MAX_TTL) and (preferred_provider is None or _id(preferred_provider)),
             "invalid_reservation")
    _require(task_id in by_id and len(state["leases"]) < MAX_LEASES, "unknown_task_or_capacity")
    t = by_id[task_id]
    reason, provider = _reason(t, by_id, workspaces, providers, state["leases"], now, preferred_provider)
    _require(reason == "ready", reason)
    rev = expected_revision + 1
    lid = hashlib.sha256(f"{task_id}:{provider}:{rev}".encode()).hexdigest()[:32]
    new = deepcopy(state)
    new["revision"] = rev
    new["observed_at"] = now
    lease = {k: deepcopy(t[k]) for k in ("workspace", "branch", "read", "write", "integration", "units")}
    lease.update(id=lid, task=task_id, root=workspaces[t["workspace"]]["root"],
                 provider=provider, until=now+ttl, cancel_requested=False)
    new["leases"].append(lease)
    _state(new)
    return new, deepcopy(lease)


def schedule(tasks, workspaces, providers, state, *, now, expected_revision, ttl=300):
    """Construct a deterministic non-overlapping batch CAS proposal.
    Persist together with current Board revision before dispatching any lease.
    Candidate statuses may not represent actual process starts.
    """
    by_id = _inputs(tasks, workspaces, providers, state, now)
    _require(_int(expected_revision) and expected_revision == state["revision"], "revision_conflict")
    _require(_int(ttl, 30, MAX_TTL), "invalid_reservation")
    new = deepcopy(state)
    decisions = []
    for t in sorted(tasks, key=lambda t: (-t["priority"], t["id"])):
        reason, provider = _reason(t, by_id, workspaces, providers, new["leases"], now)
        if reason == "ready" and len(new["leases"]) >= MAX_LEASES:
            reason, provider = "lease_capacity", None
        decision = {"task": t["id"], "reason": reason, "provider": provider, "lease": None}
        if reason == "ready":
            new, lease = reserve(tasks, workspaces, providers, new, task_id=t["id"],
                                 expected_revision=new["revision"], now=now, ttl=ttl)
            decision["lease"] = lease["id"]
        decisions.append(decision)
    return new, decisions


def transition(state, *, lease_id, expected_revision, now, action, provider=None,
               ttl=300, verified_stopped=False, tasks=None, workspaces=None, providers=None):
    """Heartbeat/owner cancellation/reconciliation; never launches or stops.
    Caller authenticates provider for heartbeat and owner for other actions.
    Reconciliation requires verified terminal execution evidence; expiration,
    cancellation request and process exit alone are not task completion.
    """
    _state(state)
    _require(_int(expected_revision) and expected_revision == state["revision"], "revision_conflict")
    _require(_time(now) and now >= state["observed_at"], "clock_regression")
    new = deepcopy(state)
    lease = next((l for l in new["leases"] if l["id"] == lease_id), None)
    _require(lease is not None, "unknown_lease")
    if action == "heartbeat":
        _require(provider == lease["provider"] and lease["until"] > now
                 and not lease["cancel_requested"] and _int(ttl, 30, MAX_TTL), "heartbeat_denied")
        # Renew only against fresh, authoritative registration and task
        # input. A stopped/cancelled/changed task needs reconciliation first.
        by_id = _inputs(tasks, workspaces, providers, state, now)
        t = by_id.get(lease["task"])
        _require(t is not None and t["status"] in ("todo", "claimed") and
                 all(t[k] == lease[k] for k in ("workspace", "branch", "read", "write", "integration", "units")) and
                 lease["workspace"] in workspaces and workspaces[lease["workspace"]]["root"] == lease["root"],
                 "heartbeat_scope_changed")
        active_task = dict(t, status="todo")
        reason, selected = _reason(active_task, by_id, workspaces, providers,
                                   [l for l in state["leases"] if l["id"] != lease_id], now, provider)
        _require(reason == "ready" and selected == provider, "heartbeat_" + reason)
        if now + ttl <= lease["until"]:
            return new
        lease["until"] = now + ttl
    elif action == "request_cancel":
        if lease["cancel_requested"]:
            return new
        lease["cancel_requested"] = True
    elif action == "reconcile":
        _require(verified_stopped is True, "stop_unverified")
        new["leases"].remove(lease)
    else:
        raise AllocationError("unknown_transition")
    new["revision"] += 1
    new["observed_at"] = now
    _state(new)
    return new
