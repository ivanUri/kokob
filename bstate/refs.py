"""Named checkpoint references. Mutations require the application lock."""
import json
import re
import time
from durable import publish_json, mkdir_durable

def location(store):
    return store.root.with_name(store.root.name + ".refs")

def read(store):
    path = location(store) / "refs.json"
    if path.is_symlink() or path.parent.is_symlink():
        raise ValueError("unsafe reference registry")
    if not path.exists():
        return {"version": 1, "heads": {}, "history": []}
    if path.stat().st_size > 16 * 1024**2:
        raise ValueError("reference registry too large")
    data = json.loads(path.read_bytes())
    if data["version"] != 1:
        raise ValueError("unsupported reference registry")
    return data

def update(store, name, checkpoint, expected):
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]{0,127}", name):
        raise ValueError("invalid reference name")
    store.manifest(checkpoint)
    data = read(store)
    old = data["heads"].get(name)
    if old != expected:
        raise ValueError("reference head conflict")
    if len(data["history"]) >= 10000:
        raise ValueError("reference history limit")
    data["heads"][name] = checkpoint
    event = {"name": name, "before": old, "after": checkpoint, "time_ns": time.time_ns()}
    data["history"].append(event)
    directory = location(store)
    mkdir_durable(directory)
    publish_json(directory / "refs.json", data)
    return event
