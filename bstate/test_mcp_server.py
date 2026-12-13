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
            "bstate_checkpoint", "bstate_diff", "bstate_status",
        ])

    def test_protocol_lines_are_json_rpc(self):
        import io

        output = io.StringIO()
        mcp_server.serve(io.StringIO(json.dumps({"jsonrpc": "2.0", "id": 1, "method": "ping"}) + "\n"), output)
        response = json.loads(output.getvalue())
        self.assertEqual(response, {"jsonrpc": "2.0", "id": 1, "result": {}})


if __name__ == "__main__":
    unittest.main()
