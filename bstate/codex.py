"""Run Codex CLI through BState's before/after checkpoint session wrapper."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import sys


REPO = Path(__file__).resolve().parents[1]
SESSION = Path(__file__).with_name("session.py")


def default_binary():
    configured = os.environ.get("KOKOB_BIN")
    if configured:
        return Path(configured).expanduser().resolve()
    return REPO / "zig-out" / "bin" / "kokob"


def default_codex():
    path = shutil.which("codex")
    if not path:
        raise SystemExit("codex executable was not found on PATH")
    return Path(path).resolve()


def build_session_command(bstate_bin, store, workspace, codex_bin, codex_args):
    return [
        sys.executable,
        str(SESSION),
        "--bin",
        str(bstate_bin),
        "--store",
        str(store),
        "--workspace",
        str(workspace),
        "--",
        str(codex_bin),
        *codex_args,
    ]


def main(argv=None):
    parser = argparse.ArgumentParser(
        description="Run Codex exec through BState before/after checkpoints"
    )
    parser.add_argument("--bin", dest="bstate_bin", type=Path, default=default_binary())
    parser.add_argument("--store", type=Path)
    parser.add_argument("--workspace", type=Path, default=Path.cwd())
    parser.add_argument("--codex-bin", type=Path, default=default_codex())
    parser.add_argument("codex_args", nargs=argparse.REMAINDER)
    args = parser.parse_args(argv)
    codex_args = list(args.codex_args)
    if codex_args[:1] == ["--"]:
        codex_args.pop(0)
    if not codex_args:
        parser.error("Codex arguments required, for example: exec 'do not modify files'")

    workspace = args.workspace.expanduser().resolve()
    store = (args.store.expanduser().resolve() if args.store else
             workspace.with_name(workspace.name + ".bstate-codex-store"))
    bstate_bin = args.bstate_bin.expanduser().resolve()
    codex_bin = args.codex_bin.expanduser().resolve()
    for label, path in (("BState KokoB binary", bstate_bin), ("Codex binary", codex_bin)):
        if not path.is_file() or not os.access(path, os.X_OK):
            parser.error(f"{label} is not executable: {path}")
    if not workspace.is_dir():
        parser.error(f"workspace is not a directory: {workspace}")

    command = build_session_command(bstate_bin, store, workspace, codex_bin, codex_args)
    return subprocess.run(command, cwd=REPO).returncode


if __name__ == "__main__":
    raise SystemExit(main())
