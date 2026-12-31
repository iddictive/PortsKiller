"""Disposable fixtures only; never read or change the live bridge policy."""
import json
import os
from pathlib import Path
import tempfile
import unittest

from own_client_policy import CAPABILITIES, ClientPrincipal, OWNClientPolicy, PolicyError


class OWNPolicyTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        root = Path(self.temp.name).resolve()
        self.state = root / "state"
        self.state.mkdir(mode=0o700)
        self.workspace = root / "workspace"
        self.workspace.mkdir()
        self.one = self.workspace / "one"
        self.one.mkdir()
        self.two = self.workspace / "two"
        self.two.mkdir()
        self.deeper = self.one / "deeper"
        self.deeper.mkdir()
        self.path = self.state / "client-policy.json"
        self.now = 1_000.0
        self.policy = OWNClientPolicy(self.path, clock=lambda: self.now)
        self.owner = ClientPrincipal("owner", True)
        # Same display name is irrelevant: only verified opaque aliases are used.
        names = { "a" * 24: "Identical client", "b" * 24: "Identical client" }
        self.first, self.second = map(ClientPrincipal, names)
        self.eligible = set(names)
        self.enabled = set(CAPABILITIES)

    def tearDown(self):
        self.temp.cleanup()

    def grant(self, who, caps, roots=None, expiry=2000, gui=None):
        return self.policy.set_grant(self.owner, who.id, caps, roots or {}, expiry,
                                     self.policy.snapshot(self.owner)["revision"],
                                     eligible_aliases=self.eligible, host_roots=[self.workspace],
                                     gui_grant=gui)

    def auth(self, who, tool, roots=None, **kwargs):
        return self.policy.authorize(who, tool, self.enabled,
                                     roots or [self.workspace], **kwargs)

    def test_default_deny_and_independent_board(self):
        for who in (self.first, self.second):
            for tool in ("system_status", "list_dir", "read_file", "run_command", "batch_commands",
                         "agy_run", "run_isolated_browser", "native_plan"):
                self.assertFalse(self.auth(who, tool).allowed)
            self.assertTrue(self.auth(who, "tools/list").allowed)
            self.assertFalse(self.auth(who, "board_manage").allowed)
            self.assertTrue(self.auth(who, "board_manage", board_membership_verified=True).allowed)
        self.assertFalse(self.auth(self.owner, "read_file").allowed)
        self.assertFalse(self.auth(ClientPrincipal("not-authenticated"), "tools/list").allowed)
        self.assertFalse(self.auth(self.first, {"invalid": "tool"}).allowed)

    def test_exact_alias_scope_expiry_and_revoke(self):
        self.grant(self.first, ["metadata", "file_read"], {"file_read": [self.one]})
        self.assertTrue(self.auth(self.first, "system_status").allowed)
        self.assertEqual(self.auth(self.first, "list_dir").roots, (self.one,))
        self.assertEqual(self.auth(self.first, "list_dir", roots=[self.deeper]).roots, (self.deeper,))
        self.assertFalse(self.auth(self.first, "list_dir", roots=[self.two]).allowed)
        self.assertFalse(self.auth(self.first, "write_file").allowed)
        self.assertFalse(self.auth(self.second, "system_status").allowed)
        self.assertFalse(self.auth(self.second, "read_file").allowed)
        self.assertFalse(self.policy.authorize(self.first, "read_file", {"metadata"}, [self.workspace]).allowed)
        # Real state reload verifies exact file owner/mode and identical grants.
        reloaded = OWNClientPolicy(self.path, clock=lambda: self.now)
        self.assertTrue(reloaded.authorize(self.first, "read_file", self.enabled, [self.workspace]).allowed)
        self.assertEqual(self.path.stat().st_mode & 0o777, 0o600)
        self.policy.revoke(self.owner, self.first.id, self.policy.snapshot(self.owner)["revision"])
        self.assertFalse(self.auth(self.first, "read_file").allowed)
        self.grant(self.second, ["metadata"], expiry=1100)
        self.now = 1100
        self.assertFalse(self.auth(self.second, "system_status").allowed)

    def test_owner_explicit_only_and_invalid_roots(self):
        with self.assertRaises(PolicyError):
            self.policy.set_grant(self.first, self.second.id, ["metadata"], {}, 2000, 0,
                                  eligible_aliases=self.eligible, host_roots=[self.workspace])
        with self.assertRaises(PolicyError):
            self.grant(ClientPrincipal("c" * 24), ["metadata"])
        with self.assertRaises(PolicyError):
            self.grant(self.first, ["file_read"], {"file_read": [self.state]})
        with self.assertRaises(PolicyError):
            self.grant(self.first, ["file_read"], {"file_read": [self.workspace.parent]})
        link = self.workspace / "link"
        link.symlink_to(self.one, target_is_directory=True)
        with self.assertRaises(PolicyError):
            self.grant(self.first, ["file_read"], {"file_read": [link]})
        with self.assertRaises(PolicyError):
            self.grant(self.first, ["file_read"], {"file_read": [str(self.one) + "/../two"]})
        with self.assertRaises(PolicyError):
            self.grant(self.first, ["file_read"], {})
        with self.assertRaises(PolicyError):
            self.grant(self.first, ["metadata"], expiry=self.now + 31 * 86400)
        self.grant(self.first, ["metadata"])
        with self.assertRaises(PolicyError):
            self.policy.revoke(self.owner, self.first.id, 0)
        self.assertTrue(self.auth(self.first, "system_status").allowed)

    def test_commands_batch_and_agent_scope_cannot_bypass(self):
        self.grant(self.first, ["commands"], {"commands": [self.workspace]})
        for tool in ("run_command", "batch_commands", "code_mode", "arbitrary_shell"):
            self.assertFalse(self.auth(self.first, tool, scoped_executor_verified=True).allowed)
        caps = ["commands", "file_read", "file_write", "trash", "agy"]
        self.grant(self.first, caps, {c: [self.workspace if c != "file_write" else self.one] for c in caps})
        for tool in ("run_command", "batch_commands"):
            self.assertFalse(self.auth(self.first, tool).allowed)
            decision = self.auth(self.first, tool, scoped_executor_verified=True)
            self.assertTrue(decision.allowed)
            self.assertEqual(decision.roots, (self.one,))
        self.assertFalse(self.auth(self.first, "agy_run", scoped_executor_verified=True).allowed)
        self.assertTrue(self.auth(self.first, "agy_run", scoped_executor_verified=True, agy_session_verified=True).allowed)
        self.assertFalse(self.auth(self.first, "agy_conversations").allowed)
        self.grant(self.first, ["browser"])
        self.assertFalse(self.auth(self.first, "run_isolated_browser").allowed)
        self.assertTrue(self.auth(self.first, "run_isolated_browser", isolated_browser_verified=True).allowed)

    def test_gui_wrong_alias_target_session_expiry_and_once(self):
        gui = {"target_id": "fixture-window", "session_id": "fixture-session", "mode": "once", "expires_at": 1050}
        self.grant(self.first, ["native_gui"], gui=gui)
        good = {"gui_target_id": "fixture-window", "gui_session_id": "fixture-session", "native_target_verified": True}
        self.assertFalse(self.auth(self.second, "native_plan", **good, consume_gui=True).allowed)
        self.assertFalse(self.auth(self.first, "take_screenshot", **good, consume_gui=True).allowed)
        self.assertFalse(self.auth(self.first, "gui_type", **good, consume_gui=True).allowed)
        self.assertFalse(self.auth(self.first, "native_plan", gui_target_id="wrong", gui_session_id="fixture-session",
                                   native_target_verified=True, consume_gui=True).allowed)
        self.assertFalse(self.auth(self.first, "native_plan", gui_target_id="fixture-window", gui_session_id="wrong",
                                   native_target_verified=True, consume_gui=True).allowed)
        self.assertFalse(self.auth(self.first, "native_plan", **good).allowed)
        self.assertTrue(self.auth(self.first, "native_plan", **good, consume_gui=True).allowed)
        self.assertFalse(self.auth(self.first, "native_plan", **good, consume_gui=True).allowed)
        reloaded = OWNClientPolicy(self.path, clock=lambda: self.now)
        self.assertFalse(reloaded.authorize(self.first, "native_plan", self.enabled,
                                            [self.workspace], **good, consume_gui=True).allowed)
        gui["mode"] = "session"
        self.grant(self.first, ["native_gui"], gui=gui)
        self.assertTrue(self.auth(self.first, "native_observe", **good).allowed)
        self.assertTrue(self.auth(self.first, "native_plan", **good).allowed)
        self.now = 1050
        self.assertFalse(self.auth(self.first, "native_plan", **good).allowed)

    def test_invalid_storage_fails_closed(self):
        self.grant(self.first, ["metadata"])
        self.path.chmod(0o644)
        self.assertFalse(self.auth(self.first, "system_status").allowed)
        self.path.chmod(0o600)
        self.path.write_text('{"version":1,"version":1,"revision":0,"grants":{}}')
        self.assertFalse(self.auth(self.first, "system_status").allowed)
        self.path.write_text(json.dumps({"version":1,"revision":0,"grants":{self.first.id: {"capabilities":["metadata"]}}}))
        self.assertFalse(self.auth(self.first, "system_status").allowed)
        self.path.unlink()
        other = self.state / "other.json"
        other.write_text("{}")
        other.chmod(0o600)
        self.path.symlink_to(other)
        self.assertFalse(self.auth(self.first, "system_status").allowed)

    def test_root_symlink_swap_denied(self):
        self.grant(self.first, ["file_read"], {"file_read": [self.one]})
        self.one.rename(self.workspace / "moved")
        self.one.symlink_to(self.two, target_is_directory=True)
        self.assertFalse(self.auth(self.first, "read_file").allowed)


if __name__ == "__main__":
    unittest.main()
