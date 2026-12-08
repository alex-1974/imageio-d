#!/usr/bin/env python3
"""Controlled Linux comparison; every failed stage remains a failed result."""
import argparse
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
MATRIX = ("dmd-2.111.0", "dmd-2.112.1", "dmd-2.113.0",
          "ldc-1.41.0", "ldc-1.42.0", "ldc-1.43.0")
STEPS = [('unit-default', ['{dub}', 'test', '--compiler={compiler}', '--force', '--verbose']),
         ('release', ['{dub}', 'build', '--build=release', '--compiler={compiler}', '--force', '--verbose']),
         ('archive-runtime', ['sh', 'tools/verify-published-archive.sh', '{compiler}'])]
QUALIFICATION = []


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def git(*args):
    return subprocess.check_output(["git", *args], cwd=ROOT, text=True).strip()


def source_identity(path):
    files = sorted({*path.glob("source/**/*.d"), *path.glob("dub.*"),
                    *path.glob("tests/**/*.d"), *path.glob("tests/**/dub.sdl"),
                    *path.glob("tools/**/*.py"), *path.glob("tools/**/*.sh"),
                    *path.glob("tools/**/dub.sdl"), *path.glob("examples/**/*.d"),
                    *path.glob("examples/**/dub.sdl"), *path.glob("benchmarks/**/*.d"),
                    *path.glob("benchmarks/**/dub.sdl"), *path.glob(".github/workflows/*.yml")})
    return {str(f.relative_to(path)): digest(f) for f in files if f.is_file()}


def executable(name):
    value = shutil.which(name)
    if value is None:
        raise ValueError("Executable not found: " + name)
    return str(Path(value).absolute())


def run(command, path, env):
    with path.open("w") as log:
        log.write("cwd: %s\ncommand: %s\n" % (ROOT, json.dumps(command)))
        log.flush()
        try:
            status = subprocess.run(command, cwd=ROOT, env=env, stdout=log,
                                    stderr=subprocess.STDOUT, timeout=600).returncode
        except (OSError, subprocess.TimeoutExpired) as error:
            log.write("\nExecution failure: %s\n" % error)
            status = 124 if isinstance(error, subprocess.TimeoutExpired) else 127
        log.write("\nexit_code: %s\n" % status)
    return status


def check(args, selector, compiler, dub, destination):
    output = destination / selector
    output.mkdir(parents=True, exist_ok=False)
    env = dict(os.environ, DC=compiler, DUB=dub)
    record = {"started_utc": datetime.now(timezone.utc).isoformat(),
              "selector": selector, "compiler": compiler,
              "compiler_realpath": str(Path(compiler).resolve()),
              "compiler_sha256": digest(Path(compiler)), "dub": dub,
              "dub_realpath": str(Path(dub).resolve()), "dub_sha256": digest(Path(dub)),
              "source_commit": git("rev-parse", "HEAD"),
              "source_status": git("status", "--short"),
              "source_files_sha256": source_identity(ROOT),
              "platform": platform.platform(), "machine": platform.machine(),
              "cpu": platform.processor(), "python": sys.version,
              "mode": "portability (bundled DUB)" if args.portable else "controlled Linux / DUB 1.40.0",
              "stages": {}}
    statuses = record["stages"]
    statuses["compiler-version"] = run([compiler, "--version"], output / "compiler-version.log", env)
    statuses["dub-version"] = run([dub, "--version"], output / "dub-version.log", env)
    compiler_text = (output / "compiler-version.log").read_text()
    dub_text = (output / "dub-version.log").read_text()
    version = selector.split("-", 1)[1]
    pattern = (r"D Compiler v" + re.escape(version) + r"\b" if selector.startswith("dmd-")
               else r"LLVM D compiler \(" + re.escape(version) + r"\)")
    valid = (not any(statuses.values()) and re.search(pattern, compiler_text)
             and (args.portable or re.search(r"DUB version 1\.40\.0\b", dub_text)))
    if not valid:
        statuses["toolchain-identity"] = 1
    else:
        # JSON and dependency source hashes distinguish resolution from test failure.
        description = output / "description.json"
        with description.open("w") as stream, (output / "resolution.log").open("w") as errors:
            status = subprocess.run([dub, "describe", "--compiler=" + compiler],
                                    cwd=ROOT, env=env, stdout=stream, stderr=errors).returncode
        statuses["resolution"] = status
        if status == 0:
            record["dependencies"] = []
            for package in json.loads(description.read_text())["packages"]:
                if package["name"] != "imageio-d":
                    path = Path(package["path"])
                    record["dependencies"].append({"name": package["name"],
                        "version": package["version"], "path": str(path),
                        "source_files_sha256": source_identity(path)})
        for name, command in STEPS + ([] if args.fast else QUALIFICATION):
            full = [dub if part == "{dub}" else compiler if part == "{compiler}" else part.replace("{compiler}", compiler)
                    for part in command]
            statuses[name] = run(full, output / (name + ".log"), env)
            print(selector, name, "PASS" if statuses[name] == 0 else "FAIL", flush=True)
    record["artifacts_sha256"] = {}
    for path in ROOT.rglob("*"):
        if not path.is_file() or any(p in path.parts for p in (".git", ".workspace", ".dub", "evidence")):
            continue
        if path.suffix in (".a", ".lib", ".exe") or path.name.endswith(("-test-library", "-consumer-smoke", "-benchmarks")):
            record["artifacts_sha256"][str(path.relative_to(ROOT))] = digest(path)
    record["result"] = "PASS" if not any(statuses.values()) else "FAIL"
    (output / "result.json").write_text(json.dumps(record, indent=2) + "\n")
    return record["result"] == "PASS"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", help="Actual executable; default runs all six versioned wrappers")
    parser.add_argument("--expected", choices=MATRIX, help="Exact setup selector used only to verify identity")
    parser.add_argument("--output", type=Path, default=ROOT / "evidence/compiler-matrix/local")
    parser.add_argument("--fast", action="store_true", help="Skip release-only example/benchmark checks")
    parser.add_argument("--portable", action="store_true", help="Separate portability check using bundled DUB")
    args = parser.parse_args()
    if bool(args.compiler) != bool(args.expected) or (args.portable and not args.compiler):
        parser.error("--compiler and --expected must be supplied together; portability needs both")
    if not args.portable and (sys.platform != "linux" or platform.machine() not in ("x86_64", "AMD64")):
        parser.error("Controlled comparison requires Linux x86-64; use --portable separately")
    for name in ("DFLAGS", "DUB_BUILD_TYPE"):
        if os.environ.get(name):
            parser.error(name + " would override the recorded build recipe; unset it")
    dub = executable(os.environ.get("DUB", "dub" if args.portable else "dub-dlang-baseline"))
    selected = [(args.expected, executable(args.compiler))] if args.compiler else [
        (selector, executable(str(Path.home() / ".local/bin" / selector))) for selector in MATRIX]
    results = [check(args, selector, compiler, dub, args.output.resolve()) for selector, compiler in selected]
    return 0 if all(results) else 1


if __name__ == "__main__":
    raise SystemExit(main())
