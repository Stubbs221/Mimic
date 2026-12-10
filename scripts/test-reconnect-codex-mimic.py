#!/usr/bin/env python3
# Created by Василий Маслов on 17.11.2026.
"""Exercise reconnect decisions with a scripted host. No Codex configuration is changed."""

import importlib.util
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock


spec = importlib.util.spec_from_file_location("reconnect", Path(__file__).with_name("reconnect-codex-mimic.py"))
reconnect = importlib.util.module_from_spec(spec)
spec.loader.exec_module(reconnect)

THREAD = "f1000000-0000-4000-8000-000000000001"
SCHEMA = {"type": "object", "properties": {"includeWorkflows": {"type": "boolean"}}}
OLD_SCHEMA = {"type": "object", "properties": {}}


def catalogue(schema=SCHEMA, plugin=reconnect.PLUGIN_ID):
    return {"data": [{
        "name": "mimic", "pluginId": plugin,
        "tools": {
            "get_agent_state": {"inputSchema": schema},
            "panel_only": {"_meta": {"ui": {"visibility": ["app"]}}},
        },
    }]}


def helper(freshness):
    return {"structuredContent": {"delivery": {"helperFreshness": freshness, "compatibility": "compatible"}}}


class ReconnectTests(unittest.TestCase):
    def run_fixture(self, replies, reload_host):
        host = Mock()
        host.request.side_effect = replies
        return host, reconnect.reconnect(host, THREAD, {"get_agent_state": SCHEMA}, reload_host)

    def test_stale_check_does_not_reload(self):
        host, result = self.run_fixture([catalogue(OLD_SCHEMA), helper("outdated")], reload_host=False)
        self.assertEqual(result["status"], "staleOrUnverified")
        self.assertEqual(result["changedInputSchemas"], ["get_agent_state"])
        self.assertEqual(host.request.call_count, 2)

    def test_current_helper_does_not_trigger_reload(self):
        host, result = self.run_fixture([catalogue(), helper("current")], reload_host=True)
        self.assertEqual(result["status"], "alreadyCurrent")
        self.assertEqual(host.request.call_count, 2)

    def test_refresh_verifies_same_chat_and_schemas(self):
        host, result = self.run_fixture([
            catalogue(OLD_SCHEMA), helper("outdated"), {}, catalogue(), helper("current"),
        ], reload_host=True)
        self.assertEqual(result["status"], "reconnected")
        calls = [call.args for call in host.request.call_args_list]
        self.assertEqual(calls[2], ("config/mcpServer/reload",))
        self.assertEqual(calls[0], calls[3])
        self.assertEqual(calls[1], calls[4])
        self.assertEqual(calls[4][1]["threadId"], THREAD)

    def test_reload_acknowledgement_does_not_prove_updated_catalogue(self):
        _, result = self.run_fixture([
            catalogue(OLD_SCHEMA), helper("outdated"), {}, catalogue(OLD_SCHEMA), helper("current"),
        ], reload_host=True)
        self.assertEqual(result["status"], "reloadUnverified")
        self.assertFalse(result["verified"])

    def test_unknown_reload_is_not_retried(self):
        host, result = self.run_fixture([
            catalogue(OLD_SCHEMA), helper("outdated"), reconnect.ReconnectError("replyTimeout"),
        ], reload_host=True)
        self.assertEqual(result["status"], "reloadOutcomeUnknown")
        self.assertEqual(host.request.call_count, 3)

    def test_same_server_name_without_mimic_plugin_is_not_enough(self):
        host = Mock()
        host.request.return_value = catalogue(plugin=None)
        with self.assertRaisesRegex(reconnect.ReconnectError, "mimicPluginNotFoundInChat"):
            reconnect.reconnect(host, THREAD, {"get_agent_state": SCHEMA}, True)
        self.assertEqual(host.request.call_count, 1)

    def test_missing_and_non_socket_paths_fail_closed(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "control.sock"
            with self.assertRaisesRegex(reconnect.ReconnectError, "noControlSocket"):
                reconnect.verify_socket(path)
            path.touch()
            with self.assertRaisesRegex(reconnect.ReconnectError, "invalidControlSocket"):
                reconnect.verify_socket(path)


if __name__ == "__main__":
    unittest.main()
