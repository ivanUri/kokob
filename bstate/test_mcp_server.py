import json
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).parent))
import mcp_server


class McpServerTests(unittest.TestCase):
    def test_initialize_and_tools_list(self):
        initialized = mcp_server._handle({
            "jsonrpc": "2.0", "id": 1, "method": "initialize",
            "params": {"protocolVersion": "2024-11-05"},
        })
        self.assertEqual(initialized["result"]["serverInfo"]["name"], "bstate")
        tools = mcp_server._handle({"jsonrpc": "2.0", "id": 2, "method": "tools/list"})
        self.assertEqual([item["name"] for item in tools["result"]["tools"]], [
            "bstate_checkpoint", "bstate_diff", "bstate_status", "bstate_verify",
        ])

    def test_protocol_lines_are_json_rpc(self):
        import io

        output = io.StringIO()
        mcp_server.serve(io.StringIO(json.dumps({"jsonrpc": "2.0", "id": 1, "method": "ping"}) + "\n"), output)
        response = json.loads(output.getvalue())
        self.assertEqual(response, {"jsonrpc": "2.0", "id": 1, "result": {}})

    def test_notifications_and_invalid_requests_are_handled(self):
        self.assertIsNone(mcp_server._handle({
            "jsonrpc": "2.0", "method": "initialize", "params": {},
        }))
        invalid = mcp_server._handle({"jsonrpc": "1.0", "id": 3, "method": "ping"})
        self.assertEqual(invalid["error"]["code"], -32600)
        unknown = mcp_server._handle({"jsonrpc": "2.0", "id": 4, "method": "unknown"})
        self.assertEqual(unknown["error"]["code"], -32601)
        self.assertIsNone(mcp_server._handle({
            "jsonrpc": "2.0", "method": "tools/call",
            "params": {"name": "bstate_status", "arguments": {"store": "/tmp/x"}},
        }))

    def test_tool_argument_validation_is_fail_closed(self):
        response = mcp_server._handle({
            "jsonrpc": "2.0", "id": 5, "method": "tools/call",
            "params": {"name": "bstate_status", "arguments": {"store": "/tmp/x", "unexpected": True}},
        })
        self.assertTrue(response["result"]["isError"])


if __name__ == "__main__":
    unittest.main()
