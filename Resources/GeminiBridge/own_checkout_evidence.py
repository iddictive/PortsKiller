"""Local-only owner-selected checkout verification. No git processes/config.

Verify exact approved canonical root and Git administrative directory through
no-follow directory descriptors. For linked worktrees require a reciprocal
gitfile/backlink and direct .git/worktrees/<name> layout in another approved
root. Unsupported layouts fail closed. This is identity evidence, not a proof
of repository integrity or permission to execute.
"""
from __future__ import annotations

import hashlib
import fcntl
import hmac
import os
from pathlib import Path
import re
import stat
import sys
import time

from own_project_registry import _canonical_path, _uuid


class CheckoutEvidenceError(ValueError):
    pass


def _require(ok):
    if not ok:
        raise CheckoutEvidenceError("Checkout identity could not be verified.")


def _inside(p,root):
    return p==root or root in p.parents


def _fd(path):
    # Walk from the filesystem root without following intermediate symlinks.
    fd=os.open("/",os.O_RDONLY|os.O_DIRECTORY|os.O_NOFOLLOW)
    try:
        for part in path.parts[1:]:
            nxt=os.open(part,os.O_RDONLY|os.O_DIRECTORY|os.O_NOFOLLOW,dir_fd=fd)
            os.close(fd)
            fd=nxt
        if sys.platform=="darwin":
            # Darwin F_GETPATH returns the actual opened path, so an
            # alternative case spelling is not recorded as a canonical root.
            actual=fcntl.fcntl(fd,50,bytes(1024)).split(b"\x00",1)[0]
            _require(os.fsdecode(actual)==str(path))
        return fd
    except BaseException:
        os.close(fd)
        raise


def _stable_key(fd):
    s=os.fstat(fd)
    _require(stat.S_ISDIR(s.st_mode) and s.st_uid==os.getuid())
    # inode number + device ID, and birth time on macOS where available,
    # distinguish a replaced path and reduce inode-reuse ambiguity.
    return f"{s.st_dev}:{s.st_ino}:{getattr(s,'st_birthtime',0):.6f}".encode("ascii")


def _bounded_text(fd,name):
    n=os.open(name,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK,dir_fd=fd)
    try:
        s=os.fstat(n)
        _require(stat.S_ISREG(s.st_mode) and s.st_uid==os.getuid() and s.st_nlink==1 and 0<s.st_size<=4096)
        data=os.read(n,4097)
        _require(len(data)<=4096 and b"\x00" not in data)
        return data.decode("utf-8").rstrip("\n")
    finally:
        os.close(n)


def _head(fd):
    # Only inspect the standard HEAD metadata, never config, remote URLs,
    # environment, credentials, object payloads or working-tree contents.
    value=_bounded_text(fd,"HEAD")
    _require(bool(re.fullmatch(r"(?:ref: refs/[A-Za-z0-9_./-]{1,1024}|[0-9a-f]{40}|[0-9a-f]{64})",value)))


def _git_admin(fd):
    _head(fd)
    for name in ("objects","refs"):
        child=os.open(name,os.O_RDONLY|os.O_DIRECTORY|os.O_NOFOLLOW,dir_fd=fd)
        try:
            _stable_key(child)
        finally:
            os.close(child)


class LocalCheckoutVerifier:
    def __init__(self, *, approved_roots, forbidden_roots, host_identity, installation_key,
                 clock=time.time):
        self.approved_roots=tuple(Path(p) for p in approved_roots)
        self.forbidden_roots=tuple(Path(p) for p in forbidden_roots)
        self.host_identity=host_identity
        self.key=installation_key
        self.clock=clock

    def _approved(self, root):
        _require(_canonical_path(str(root)) and root.is_absolute() and
                 any(_inside(root,r) for r in self.approved_roots) and
                 not any(_inside(root,r) or _inside(r,root) for r in self.forbidden_roots)
                 and not any(part.startswith(".") for part in root.parts[1:]))

    def _digest(self,domain,identity):
        return hmac.new(self.key,b"own-checkout/1/"+domain+b"/"+identity,hashlib.sha256).hexdigest()

    def __call__(self, raw_root):
        _require(isinstance(raw_root,str) and _canonical_path(raw_root))
        root=Path(raw_root)
        _require(str(root)==raw_root)
        self._approved(root)
        fds=[]
        try:
            rootfd=_fd(root);fds.append(rootfd)
            rootkey=_stable_key(rootfd)
            gitstat=os.stat(".git",dir_fd=rootfd,follow_symlinks=False)
            if stat.S_ISDIR(gitstat.st_mode):
                gitfd=os.open(".git",os.O_RDONLY|os.O_DIRECTORY|os.O_NOFOLLOW,dir_fd=rootfd);fds.append(gitfd)
                _git_admin(gitfd)
                workkey=_stable_key(gitfd)
                gitpath=root/".git"
            else:
                _require(stat.S_ISREG(gitstat.st_mode))
                raw=_bounded_text(rootfd,".git")
                _require(raw.startswith("gitdir: "))
                gittext=raw[len("gitdir: "):]
                _require(_canonical_path(gittext))
                gitpath=Path(gittext)
                _require(gitpath.parent.name=="worktrees" and gitpath.parent.parent.name==".git"
                         and not gitpath.name.startswith("."))
                main=gitpath.parent.parent.parent
                self._approved(main)
                gitfd=_fd(gitpath);fds.append(gitfd)
                workkey=_stable_key(gitfd)
                # Reciprocal linkage and exact common directory (normal
                # linked Git worktree); submodule/custom layouts unsupported.
                _require(_bounded_text(gitfd,"gitdir")==str(root/".git"))
                _require(_bounded_text(gitfd,"commondir")=="../..")
                _head(gitfd)
                commonfd=_fd(main/".git");fds.append(commonfd)
                _git_admin(commonfd)
            # Re-open exact spelling without following any symlink before
            # recording identity; no mutable path handed to execution.
            again=_fd(root);fds.append(again)
            again_git=_fd(gitpath);fds.append(again_git)
            _require(rootkey==_stable_key(again) and workkey==_stable_key(again_git))
            # A changed .git file at same root must not silently switch identity.
            if stat.S_ISREG(gitstat.st_mode):
                _require(_bounded_text(again,".git")=="gitdir: "+str(gitpath))
                _require(_bounded_text(again_git,"gitdir")==str(root/".git"))
            device=self.host_identity.get()["device_id"]
            _require(_uuid(device) and isinstance(self.key,bytes) and bool(self.key))
            now=self.clock()
            return {"device_id":device,"root":raw_root,"cwd":raw_root,
                    "root_id":self._digest(b"root",rootkey),
                    "worktree_id":self._digest(b"worktree",workkey),
                    "remote_id":None,"observed_at":now,"verified_until":now+30,"verified":True}
        except (OSError,ValueError,UnicodeError,KeyError,RuntimeError):
            raise CheckoutEvidenceError("Checkout identity could not be verified.") from None
        finally:
            for fd in reversed(fds):
                os.close(fd)
