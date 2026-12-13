"""Static boundary guard; no Zig compiler or third-party dependencies required."""
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
IMPORT = re.compile(r'@import\s*\(\s*"([^"]+)"\s*\)')
EXTERNAL = {"std", "builtin", "build_options"}

def check(root):
    src = (root / "src").resolve()
    build = (root / "build.zig").read_text(encoding="utf-8")
    errors = []
    for file in sorted(src.rglob("*.zig")):
        for name in IMPORT.findall(file.read_text(encoding="utf-8")):
            if name in EXTERNAL:
                continue
            # Research modules and benchmarks may receive named Zig modules.
            if name in {"chunker", "metadata_reclamation"} and ("benchmark" in file.stem.lower() or "bench" in file.stem.lower() or any(part in {"bench", "benchmarks", "research"} for part in file.relative_to(src).parts[:-1])):
                continue
            target = (file.parent / name).resolve()
            if not target.is_relative_to(src):
                errors.append(f"{file.relative_to(root)}: external import {name}")
            elif not target.is_file():
                errors.append(f"{file.relative_to(root)}: unresolved import {name}")
    if re.search(r'["\']bstate(?:/|[-"\'])', build, re.I):
        errors.append("root build declares BState")
    app = root / "bstate"
    if app.exists():
        for file in app.rglob("*.zig"):
            if file.name == "build.zig":
                continue
            for name in IMPORT.findall(file.read_text(encoding="utf-8")):
                if name in {"std", "builtin", "kokob"}:
                    continue
                target = (file.parent / name).resolve()
                if not target.is_relative_to(app.resolve()):
                    errors.append(f"{file.relative_to(root)}: bypasses public SDK: {name}")
    return errors

if __name__ == "__main__":
    errors = check(ROOT)
    for error in errors:
        print(error, file=sys.stderr)
    print(f"Architecture boundary violations: {len(errors)}")
    sys.exit(bool(errors))
