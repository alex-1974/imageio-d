#!/usr/bin/env python3
"""Build and run a format suite against a clean package archive."""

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
import tempfile


ROOT = Path(__file__).resolve().parents[1]


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def run(command, cwd, log, stderr):
    with log.open("wb") as stream:
        subprocess.run(command, cwd=cwd, stdout=stream, stderr=stderr,
                       check=True, timeout=180)


def git(*args):
    return subprocess.check_output(["git", *args], cwd=ROOT, text=True).strip()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--suite", default="tiff")
    parser.add_argument("--compiler", required=True)
    parser.add_argument("--cell", required=True, help="Expected compiler name and version")
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--extended", action="store_true")
    parser.add_argument("--portable", action="store_true",
                        help="Use the compiler-bundled DUB and skip GNU-time benchmarks")
    parser.add_argument("--seed", type=int, default=0x36C0FFEE)
    args = parser.parse_args()
    if not re.fullmatch(r"[a-z][a-z0-9-]*", args.suite):
        parser.error("--suite must be a format suite name")
    profile = re.fullmatch(r"(dmd|ldc)-(\d+\.\d+\.\d+)", args.cell)
    if not profile:
        parser.error("--cell must include the compiler family and exact version")
    if not 0 <= args.seed <= 0xFFFFFFFF:
        parser.error("--seed must be an unsigned 32-bit integer")
    if any(os.environ.get(name) for name in ("DFLAGS", "DUB_BUILD_TYPE")):
        parser.error("unset DFLAGS and DUB_BUILD_TYPE before collecting receipts")

    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=False)
    stages = {}
    receipt = {
        "started_utc": datetime.now(timezone.utc).isoformat(),
        "source_commit": git("rev-parse", "HEAD"),
        "source_status": git("status", "--short"),
        "runner_sha256": digest(Path(__file__)),
        "suite": args.suite,
        "cell": args.cell,
        "platform": platform.platform(),
        "machine": platform.machine(),
        "python": sys.version,
        "generated_cases": 4096 if args.extended else 128,
        "seed": args.seed,
        "stages": stages,
    }

    def stage(name, command, cwd=ROOT, stderr=subprocess.STDOUT):
        log = output / (name + ".log")
        command = list(map(str, command))
        stages[name] = {"command": command, "result": "FAIL"}
        try:
            run(command, cwd, log, stderr)
        except (OSError, subprocess.SubprocessError):
            if log.exists():
                lines = log.read_text(errors="replace").splitlines()
                print("\n".join(lines[-20:]), file=sys.stderr)
            raise
        stages[name]["result"] = "PASS"

    try:
        compiler = shutil.which(args.compiler)
        dub = shutil.which("dub")
        if not compiler or not dub:
            raise ValueError("the compiler executable and DUB must be available")
        stage("compiler", [compiler, "--version"])
        stage("dub", [dub, "--version"])
        compiler_version = (output / "compiler.log").read_text()
        dub_version = (output / "dub.log").read_text()
        family, version = profile.groups()
        expected = f"D Compiler v{version}" if family == "dmd" else f"LLVM D compiler ({version})"
        if not re.search(re.escape(expected) + (r"$" if family == "dmd" else ""),
                         compiler_version, re.M):
            raise ValueError("compiler version differs from the requested cell")
        if not args.portable and not re.search(r"DUB version 1\.40\.0\b", dub_version):
            raise ValueError("this workflow expects DUB 1.40.0")
        receipt["compiler_sha256"] = digest(Path(compiler))
        receipt["dub_sha256"] = digest(Path(dub))
        if Path("/proc/cpuinfo").exists():
            cpu = re.search(r"^model name\s*:\s*(.+)", Path("/proc/cpuinfo").read_text(), re.M)
            receipt["cpu"] = cpu.group(1) if cpu else None

        with tempfile.TemporaryDirectory(prefix="imageio-format-") as directory:
            temp = Path(directory)
            archive = temp / "package.tar"
            with archive.open("wb") as stream:
                subprocess.run(["git", "archive", "--prefix=imageio-d/", receipt["source_commit"]],
                               cwd=ROOT, stdout=stream, check=True, timeout=30)
            receipt["archive_sha256"] = digest(archive)
            stage("extract", [sys.executable, "-m", "tarfile", "-e", archive, temp])
            package = temp / "imageio-d"
            suite = package / "tests" / "format-admission" / args.suite
            config = json.loads((suite / "suite.json").read_text())
            consumer = temp / "consumer"
            shutil.copytree(suite, consumer)
            shutil.copyfile(package / "dub.selections.json", consumer / "dub.selections.json")
            with (output / "resolve-stderr.log").open("wb") as stderr:
                stage("resolve", [dub, "describe", f"--compiler={compiler}"], consumer, stderr)
            dependencies = json.loads((output / "resolve.log").read_text())["packages"]
            receipt["dependencies"] = {p["name"]: p["version"] for p in dependencies}
            selections = json.loads((consumer / "dub.selections.json").read_text())["versions"]
            revisions = {}
            for dependency in dependencies:
                name = dependency["name"]
                selected = selections.get(name)
                if isinstance(selected, dict) and selected.get("repository", "").startswith("git+"):
                    actual = subprocess.check_output(
                        ["git", "-C", dependency["path"], "rev-parse", "HEAD"],
                        text=True, timeout=30
                    ).strip()
                    if actual != selected["version"]:
                        raise ValueError(f"{name} resolved to a different Git commit")
                    revisions[name] = actual
            receipt["dependency_revisions"] = revisions
            stage("build", [dub, "build", f"--compiler={compiler}", "--build=admission",
                            "--skip-registry=all", "--verbose"], consumer)
            executable = "imageio-admission-consumer.exe" if os.name == "nt" else "imageio-admission-consumer"
            binary = consumer / executable
            receipt["consumer_sha256"] = digest(binary)

            corpus = output / "corpus"
            stage("generate", [sys.executable, consumer / "corpus.py", "generate", corpus])
            receipt["corpus_sha256"] = {
                path.name: digest(path) for path in sorted(corpus.iterdir()) if path.is_file()
            }
            if not receipt["corpus_sha256"]:
                raise ValueError("the suite generated an empty corpus")
            encoded = output / "encoded"
            stage("check", [binary, "check", corpus, receipt["generated_cases"], args.seed, encoded])
            stage("oracle", [sys.executable, consumer / "corpus.py", "verify", corpus, encoded])
            receipt["checked_output_sha256"] = digest(encoded)

            if family == "ldc" and not args.portable:
                for workload in config["benchmarks"]:
                    for repeat in range(1, 4):
                        name = f"measure-{workload}-{repeat}"
                        stage(name, ["/usr/bin/time", "-f", "peak_rss_kib=%M",
                                     "-o", output / f"{name}.rss", binary, "measure",
                                     corpus, workload])
        receipt["result"] = "PASS"
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
        receipt["result"] = "FAIL"
        receipt["error"] = str(error)
        print(error, file=sys.stderr)
    finally:
        (output / "receipt.json").write_text(json.dumps(receipt, indent=2) + "\n")
    return 0 if receipt["result"] == "PASS" else 1


if __name__ == "__main__":
    raise SystemExit(main())
