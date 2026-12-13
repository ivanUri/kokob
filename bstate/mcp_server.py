"""Stdio MCP server exposing safe, explicit BState operations.

This server is intentionally independent from KokoB Core authority. It lets a
Codex session create an explicit checkpoint and inspect a diff; it does not
automatically checkpoint every tool call and it does not expose restore or
retention/deletion operations.
"""
import json
import os
from pathlib import Path
import subprocess
import sys

from bstate import Store, checkpoint, diff


SERVER_INFO = {"name": "bstate", "version": "0.2.0"}


def _schema(properties, required):
    return {"type": "object", "properties": properties, "required": required, "additionalProperties": False}


TOOLS = [
    {
        "name": "bstate_checkpoint",
        "description": "Create an explicit durable BState workspace checkpoint.",
        "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": False},
        "inputSchema": _schema(
            {
                "workspace": {"type": "string", "description": "Workspace directory to capture."},
                "store": {"type": "string", "description": "Disjoint BState store directory."},
                "name": {"type": "string", "description": "New snapshot name."},
                "base": {"type": ["string", "null"], "description": "Existing snapshot for unchanged-file reuse."},
                "bin": {"type": "string", "description": "KokoB CLI path; defaults to KOKOB_BIN."},
            },
            ["workspace", "store", "name"],
        ),
    },
    {
        "name": "bstate_diff",
        "description": "Compare two BState snapshots without changing state.",
        "annotations": {"readOnlyHint": True, "destructiveHint": False, "idempotentHint": True},
        "inputSchema": _schema(
            {
                "store": {"type": "string"},
                "before": {"type": "string"},
                "after": {"type": "string"},
                "bin": {"type": "string", "description": "KokoB CLI path; defaults to KOKOB_BIN."},
            },
            ["store", "before", "after"],
        ),
    },
    {
        "name": "bstate_status",
        "description": "Inspect whether a BState store is initialized and list its snapshots.",
        "annotations": {"readOnlyHint": True, "destructiveHint": False, "idempotentHint": True},
        "inputSchema": _schema(
            {
                "store": {"type": "string"},
                "bin": {"type": "string", "description": "KokoB CLI path; defaults to KOKOB_BIN."},
            },
            ["store"],
        ),
    },
    {
        "name": "bstate_verify",
        "description": "Run KokoB integrity verification for a BState store without changing it.",
        "annotations": {"readOnlyHint": True, "destructiveHint": False, "idempotentHint": True},
        "inputSchema": _schema(
            {
                "store": {"type": "string"},
                "bin": {"type": "string", "description": "KokoB CLI path; defaults to KOKOB_BIN."},
            },
            ["store"],
        ),
    },
]


def _binary(arguments):
    value = arguments.get("bin") or os.environ.get("KOKOB_BIN")
    if not value:
        value = str(Path(__file__).resolve().parents[1] / "zig-out" / "bin" / "kokob")
    path = Path(value).expanduser().resolve()
    if not path.is_file() or not os.access(path, os.X_OK):
        raise ValueError(f"KokoB binary is not executable: {path}")
    return str(path)


def _checkpoint(arguments):
    store = Store(_binary(arguments), Path(arguments["store"]).expanduser().resolve())
    workspace = Path(arguments["workspace"]).expanduser().resolve()
    return checkpoint(store, workspace, arguments["name"], arguments.get("base"))


def _diff(arguments):
    store = Store(_binary(arguments), Path(arguments["store"]).expanduser().resolve())
    return diff(store.manifest(arguments["before"]), store.manifest(arguments["after"]))


def _status(arguments):
    root = Path(arguments["store"]).expanduser().resolve()
    result = {"store": str(root), "exists": root.exists(), "initialized": False, "snapshots": []}
    if not root.exists() or not root.is_dir() or not any(root.iterdir()):
        return result
    store = Store(_binary(arguments), root)
    try:
        namespaces = store.call("namespaces")
        result["initialized"] = any(item["name"] == "bstate" for item in namespaces)
        if result["initialized"]:
            result["snapshots"] = store.snapshots()
    except subprocess.CalledProcessError:
        result["error"] = "store is not initialized or failed closed"
    return result


def _verify(arguments):
    root = Path(arguments["store"]).expanduser().resolve()
    if not root.exists():
        return {"store": str(root), "exists": False, "status": "not_initialized"}
    result = subprocess.run(
        [_binary(arguments), "verify", "--json", str(root)],
        check=False,
        capture_output=True,
        text=True,
    )
    raw = (result.stdout or "").strip()
    try:
        report = json.loads(raw) if raw else {"status": "operational_error"}
    except json.JSONDecodeError:
        report = {"status": "operational_error", "stdout": raw, "stderr": result.stderr or ""}
    return {"store": str(root), "exists": True, "exit_code": result.returncode, "report": report}


def _validate(arguments, required, optional=()):
    if not isinstance(arguments, dict):
        raise ValueError("tool arguments must be an object")
    allowed = set(required) | set(optional)
    missing = [name for name in required if name not in arguments]
    if missing:
        raise ValueError("missing required arguments: " + ", ".join(missing))
    unknown = sorted(set(arguments) - allowed)
    if unknown:
        raise ValueError("unknown arguments: " + ", ".join(unknown))


def _call(name, arguments):
    if name == "bstate_checkpoint":
        _validate(arguments, ("workspace", "store", "name"), ("base", "bin"))
        return _checkpoint(arguments)
    if name == "bstate_diff":
        _validate(arguments, ("store", "before", "after"), ("bin",))
        return _diff(arguments)
    if name == "bstate_status":
        _validate(arguments, ("store",), ("bin",))
        return _status(arguments)
    if name == "bstate_verify":
        _validate(arguments, ("store",), ("bin",))
        return _verify(arguments)
    raise LookupError(f"unknown tool: {name}")


def _response(request_id, result=None, error=None):
    response = {"jsonrpc": "2.0", "id": request_id}
    if error is not None:
        response["error"] = error
    else:
        response["result"] = result
    return response


def _handle(message):
    if not isinstance(message, dict) or message.get("jsonrpc") != "2.0":
        return _response(None, error={"code": -32600, "message": "invalid JSON-RPC request"})
    method = message.get("method")
    request_id = message.get("id")
    if method == "notifications/initialized":
        return None
    if method == "initialize":
        params = message.get("params") or {}
        requested = params.get("protocolVersion", "2024-11-05")
        if request_id is None:
            return None
        return _response(request_id, {
            "protocolVersion": requested,
            "capabilities": {"tools": {"listChanged": False}},
            "serverInfo": SERVER_INFO,
        })
    if method == "ping":
        if request_id is None:
            return None
        return _response(request_id, {})
    if method == "tools/list":
        if request_id is None:
            return None
        return _response(request_id, {"tools": TOOLS})
    if method == "tools/call":
        try:
            params = message.get("params") or {}
            result = _call(params["name"], params.get("arguments") or {})
            text = json.dumps(result, sort_keys=True)
            response = _response(request_id, {"content": [{"type": "text", "text": text}], "structuredContent": result})
            return None if request_id is None else response
        except (KeyError, LookupError, ValueError, OSError, subprocess.CalledProcessError) as error:
            if request_id is None:
                return None
            return _response(request_id, {"content": [{"type": "text", "text": str(error)}], "isError": True})
    if method in {"resources/list", "prompts/list"}:
        if request_id is None:
            return None
        key = "resources" if method == "resources/list" else "prompts"
        return _response(request_id, {key: []})
    if request_id is None:
        return None
    return _response(request_id, error={"code": -32601, "message": f"method not found: {method}"})


def serve(stdin, stdout):
    for line in stdin:
        if not line.strip():
            continue
        try:
            message = json.loads(line)
            response = _handle(message)
            if response is not None:
                stdout.write(json.dumps(response, separators=(",", ":")) + "\n")
                stdout.flush()
        except json.JSONDecodeError as error:
            stdout.write(json.dumps(_response(None, error={"code": -32700, "message": str(error)})) + "\n")
            stdout.flush()
        except Exception as error:  # Keep a long-lived MCP process alive on one bad request.
            stdout.write(json.dumps(_response(None, error={"code": -32603, "message": str(error)})) + "\n")
            stdout.flush()


if __name__ == "__main__":
    serve(sys.stdin, sys.stdout)
