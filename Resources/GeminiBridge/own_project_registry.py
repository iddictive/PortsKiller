"""Pure project/checkout identity reducer for the authoritative OWN Board.

No discovery, git, filesystem access or separate persistence. The owner
registers identities from a trusted local adapter; provider evidence must be
authenticated and verified by that adapter, never accepted from MCP arguments.
The integration must commit the returned registry under the Board lock with
both Board and registry revision CAS. This private registry contains local
checkout paths; only opaque IDs / safe labels may be projected to scoped
clients. A link is context, not permission to read/write or launch.
"""
from __future__ import annotations

from copy import deepcopy
import json
import math
import re
import unicodedata
import uuid

MAX_PROJECTS = 32
MAX_CHECKOUTS = 64
MAX_LINKS = 100
MAX_HISTORY = 128
MAX_BYTES = 64 * 1024
MAX_EVIDENCE_AGE = 120


class RegistryError(ValueError):
    """Invalid identity or transition; no state has been mutated."""


def _require(ok, code):
    if not ok:
        raise RegistryError(code)


def _uuid(v):
    if not isinstance(v, str):
        return False
    try:
        value = uuid.UUID(v)
        return str(value) == v and value.version == 4
    except ValueError:
        return False


def _fingerprint(v):
    # Per-device opaque adapter identity, e.g. digest of volume + file ID.
    return isinstance(v, str) and bool(re.fullmatch(r"[a-f0-9]{64}", v))


def _task_id(v):
    # Current Board task IDs are token_hex(16).
    return isinstance(v, str) and bool(re.fullmatch(r"[a-f0-9]{32}", v))


def _revision(v):
    return type(v) is int and 0 <= v < 10**12


def _time(v):
    return type(v) in (int, float) and math.isfinite(v) and 0 <= v < 10**12


def _name(v):
    return (isinstance(v, str) and v == v.strip() and 0 < len(v.encode("utf-8", errors="replace")) <= 120
            and not any(unicodedata.category(c).startswith("C") or c in "/\\@" for c in v))


def _canonical_path(v):
    # Adapter already resolved symlinks and verified identity; this validates
    # the lexical representation before storing. No expansion/normalization
    # that could disguise an unverified absolute path.
    return (isinstance(v, str) and v.startswith("/") and 0 < len(v.encode("utf-8",errors="replace")) <= 2048
            and not any(unicodedata.category(c).startswith("C") or c == "\\" for c in v)
            and all(p and p not in (".", "..") for p in v[1:].split("/")))


def _path_key(path):
    # Conservative macOS collision detection only. Exact matching remains
    # byte-for-byte canonical adapter evidence plus independent identities.
    return unicodedata.normalize("NFD", path).casefold()


def _under(path, root):
    return path == root or path.startswith(root + "/")


def _check_remote(v):
    return v is None or _fingerprint(v)


def initial_registry():
    """Lazy default for legacy Board v2 with no association field."""
    return {"version": 1, "revision": 0, "projects": {}, "checkouts": {},
            "links": {}, "history": []}


def _checkout_valid(c):
    return (isinstance(c, dict) and set(c) == {"project_id","device_id","root","root_id","worktree_id","remote_id"}
            and _uuid(c["project_id"]) and _uuid(c["device_id"]) and _canonical_path(c["root"])
            and _fingerprint(c["root_id"]) and _fingerprint(c["worktree_id"])
            and _check_remote(c["remote_id"]))


def _validate(s):
    _require(isinstance(s, dict) and set(s) == set(initial_registry()) and
             type(s["version"]) is int and s["version"] == 1 and _revision(s["revision"]),
             "invalid_registry")
    for field, limit in (("projects",MAX_PROJECTS),("checkouts",MAX_CHECKOUTS),("links",MAX_LINKS)):
        _require(isinstance(s[field],dict) and len(s[field]) <= limit, "invalid_"+field)
    _require(isinstance(s["history"],list) and len(s["history"]) <= MAX_HISTORY, "invalid_history")
    p, c, links = s["projects"], s["checkouts"], s["links"]
    for pid, project in p.items():
        _require(_uuid(pid) and isinstance(project,dict) and set(project)=={"name","remote_id"} and
                 _name(project["name"]) and _check_remote(project["remote_id"]), "invalid_project")
    path_keys, roots, worktrees = set(), set(), set()
    for cid, co in c.items():
        _require(_uuid(cid) and _checkout_valid(co) and co["project_id"] in p, "invalid_checkout")
        keys = ((co["device_id"],_path_key(co["root"])),(co["device_id"],co["root_id"]),
                (co["device_id"],co["worktree_id"]))
        _require(keys[0] not in path_keys and keys[1] not in roots and keys[2] not in worktrees,
                 "duplicate_checkout_identity")
        path_keys.add(keys[0]); roots.add(keys[1]); worktrees.add(keys[2])
    # Replay append-only linkage history to validate current links. All past
    # project/checkout IDs remain resolvable; no destructive deletion here.
    replay = {}
    prev = 0
    for ev in s["history"]:
        _require(isinstance(ev,dict) and set(ev)=={"revision","task_id","checkout_id","action"}
                 and _revision(ev["revision"]) and prev < ev["revision"] <= s["revision"]
                 and _task_id(ev["task_id"]) and _uuid(ev["checkout_id"])
                 and ev["checkout_id"] in c, "invalid_history")
        tid,cid=ev["task_id"],ev["checkout_id"]
        if ev["action"] == "attach":
            _require(tid not in replay,"invalid_history")
            replay[tid]=cid
        else:
            _require(ev["action"] == "unlink" and replay.get(tid)==cid,"invalid_history")
            del replay[tid]
        prev=ev["revision"]
    _require(links==replay,"invalid_links")
    # Reserve capacity for every active association to be unlinked later.
    _require(len(s["history"])+len(links) <= MAX_HISTORY,"history_capacity")
    _require(len(json.dumps(s, ensure_ascii=True, separators=(",",":")).encode()) <= MAX_BYTES - 256*len(links),
             "registry_size_limit")


def _cas(s, expected_revision):
    _validate(s)
    _require(_revision(expected_revision) and expected_revision == s["revision"], "revision_conflict")
    return deepcopy(s)


def _bump(s):
    s["revision"]+=1
    _validate(s)
    return s


def register_project(state, *, expected_revision, project_id, name, remote_id=None):
    """Authenticated owner only. A shared name or remote is not identity."""
    s=_cas(state,expected_revision)
    _require(_uuid(project_id) and _name(name) and _check_remote(remote_id), "invalid_project")
    value={"name":name,"remote_id":remote_id}
    if project_id in s["projects"]:
        _require(s["projects"][project_id]==value,"project_id_conflict")
        return s
    _require(len(s["projects"]) < MAX_PROJECTS,"project_capacity")
    s["projects"][project_id]=value
    return _bump(s)


def _evidence(ev, now):
    _require(_time(now) and isinstance(ev,dict) and set(ev)=={
        "device_id","root","cwd","root_id","worktree_id","remote_id","observed_at",
        "verified_until","verified"
    }, "invalid_evidence")
    _require(ev["verified"] is True and _uuid(ev["device_id"]) and
             _canonical_path(ev["root"]) and _canonical_path(ev["cwd"]) and _under(ev["cwd"],ev["root"])
             and _fingerprint(ev["root_id"]) and _fingerprint(ev["worktree_id"]) and
             _check_remote(ev["remote_id"]) and _time(ev["observed_at"]) and _time(ev["verified_until"])
             and ev["observed_at"] <= now < ev["verified_until"]
             and now-ev["observed_at"] <= MAX_EVIDENCE_AGE, "unverified_evidence")


def _result(reason, checkout_id=None, project_id=None, candidates=()):
    return {"reason":reason,"checkout_id":checkout_id,"project_id":project_id,
            "suggested_project_ids":sorted(candidates)}


def match_checkout(state, evidence, *, now):
    """Only exact, fresh device+root+worktree identity is a match.
    Remote hashes offer project candidates for one explicit owner selection,
    never a checkout match. No raw path returned.
    """
    _validate(state)
    try:
        _evidence(evidence,now)
    except RegistryError as exc:
        return _result(str(exc))
    e=evidence
    related=[]
    for cid,c in state["checkouts"].items():
        if c["device_id"] != e["device_id"]:
            continue
        if (c["root"] == e["root"] and c["root_id"] == e["root_id"] and
                c["worktree_id"] == e["worktree_id"]):
            return _result("exact_match",cid,c["project_id"])
        if (_path_key(c["root"])==_path_key(e["root"]) or c["root_id"]==e["root_id"]
                or c["worktree_id"]==e["worktree_id"]):
            related.append(cid)
    if related:
        # A moved/replaced/aliased checkout needs owner reconciliation;
        # never silently attach or propose the old project's identity.
        return _result("checkout_identity_conflict")
    if e["remote_id"] is not None:
        candidates={pid for pid,p in state["projects"].items() if p["remote_id"]==e["remote_id"]}
        candidates.update(c["project_id"] for c in state["checkouts"].values() if c["remote_id"]==e["remote_id"])
        if candidates:
            return _result("owner_selection_required",candidates=candidates)
    return _result("unregistered_checkout")


def register_checkout(state, *, expected_revision, checkout_id, project_id, evidence, now):
    """Authenticated owner registers a verified checkout under selected project.
    Same remote may legitimately be registered under a different project;
    only exact identity uniqueness is enforced, not remote/name heuristics.
    """
    s=_cas(state,expected_revision)
    _require(_uuid(checkout_id) and _uuid(project_id) and project_id in s["projects"],"unknown_project_or_checkout_id")
    _evidence(evidence,now)
    value={k:evidence[k] for k in ("device_id","root","root_id","worktree_id","remote_id")}
    value["project_id"]=project_id
    if checkout_id in s["checkouts"]:
        _require(s["checkouts"][checkout_id]==value,"checkout_id_conflict")
        return s
    matched=match_checkout(s,evidence,now=now)
    _require(matched["reason"] not in ("exact_match","checkout_identity_conflict"),"duplicate_checkout_identity")
    _require(len(s["checkouts"]) < MAX_CHECKOUTS,"checkout_capacity")
    s["checkouts"][checkout_id]=value
    return _bump(s)


def attach_task(state, *, expected_revision, task_id, checkout_id, board_task_ids, evidence, now):
    """Attach only existing authoritative Board task to exact verified checkout.
    Caller may automate this only after owner-authorized project and policy
    checks; no implicit reassign or creation. Board task IDs are trusted input.
    """
    s=_cas(state,expected_revision)
    _require(isinstance(board_task_ids,(set,frozenset,list,tuple)) and len(board_task_ids)<=MAX_LINKS
             and all(_task_id(t) for t in board_task_ids),"invalid_board_task_ids")
    _require(_task_id(task_id) and task_id in board_task_ids,"unknown_task")
    _require(_uuid(checkout_id) and checkout_id in s["checkouts"],"unknown_checkout")
    result=match_checkout(s,evidence,now=now)
    _require(result["reason"]=="exact_match" and result["checkout_id"]==checkout_id,
             "checkout_evidence_mismatch")
    if task_id in s["links"]:
        _require(s["links"][task_id]==checkout_id,"task_already_linked")
        return s
    _require(len(s["links"]) < MAX_LINKS and len(s["history"])+len(s["links"])+2 <= MAX_HISTORY,"link_capacity")
    s["links"][task_id]=checkout_id
    s["history"].append({"revision":s["revision"]+1,"task_id":task_id,"checkout_id":checkout_id,"action":"attach"})
    return _bump(s)


def unlink_task(state, *, expected_revision, task_id, checkout_id):
    """Explicit owner unlink, not automatic delete/reassignment.
    Works even if task was archived or checkout no longer exists on disk.
    Preserve prior association in history. Never release execution leases.
    """
    s=_cas(state,expected_revision)
    _require(_task_id(task_id) and _uuid(checkout_id),"invalid_link")
    _require(s["links"].get(task_id)==checkout_id,"link_conflict")
    _require(len(s["history"]) < MAX_HISTORY,"history_capacity")
    del s["links"][task_id]
    s["history"].append({"revision":s["revision"]+1,"task_id":task_id,"checkout_id":checkout_id,"action":"unlink"})
    return _bump(s)


def task_association(state, task_id):
    """Safe opaque ID projection, never expose checkout root or fingerprints."""
    _validate(state)
    _require(_task_id(task_id),"invalid_task")
    cid=state["links"].get(task_id)
    if cid is None:
        return None
    return {"checkout_id":cid,"project_id":state["checkouts"][cid]["project_id"]}
