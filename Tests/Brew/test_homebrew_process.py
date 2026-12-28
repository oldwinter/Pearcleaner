"""Run with /usr/bin/python3 -I Tests/Brew/test_homebrew_process.py on macOS."""

import os
from pathlib import Path
import signal
import subprocess
import tempfile
import time

tests = Path(__file__).resolve().parent
logic = tests.parents[1] / "Pearcleaner/Logic"
cases = ("quick", "early-eof", "stdout", "stderr", "shell", "unicode", "nonzero",
         "missing", "fallback", "overlap", "pre-cancel", "task-cancel", "shell-cancel")
deadline = time.monotonic() + 180


def run(args, cwd, env, timeout):
    # Isolate the driver and compiler. The fakes watch their driver and have their own alarms.
    with subprocess.Popen(args, cwd=cwd, env=env, start_new_session=True) as proc:
        try:
            return proc.wait(timeout=min(timeout, deadline - time.monotonic()))
        except subprocess.TimeoutExpired:
            return "timeout"
        finally:
            if proc.returncode is None:
                os.killpg(proc.pid, signal.SIGKILL)
                proc.wait(timeout=3)


def controller():
    # Compile the production command section, excluding unrelated app dependencies.
    source = (logic / "Brew/HomebrewController.swift").read_text()
    errors = source[source.index("enum HomebrewError:"):source.index("// MARK: - OS Version Helpers")]
    body = source[source.index("class HomebrewController:"):source.index("    // MARK: - Package Loading")]
    for prefix in ("/opt/homebrew", "/usr/local"):
        executable = f'"{prefix}/bin/brew"'
        if body.count(executable) != 1:
            raise ValueError("Unexpected Brew path. Refusing to run.")
        body = body.replace(executable, "fakeBrew").replace(f'"{prefix}"', "home")
    if "/bin/brew" in body:
        raise ValueError("Unsubstituted Brew path")
    return "import Foundation\nimport Combine\n" + errors + body + "}\n"


with tempfile.TemporaryDirectory(prefix="brew-process-", dir="/tmp") as directory:
    work = Path(directory)
    binary = work / "fixture"
    (work / "Controller.swift").write_text(controller())
    build = ["/usr/bin/swiftc", "-whole-module-optimization", "-swift-version", "5", "-module-cache-path", work / "modules",
             "Controller.swift", logic / "ProcessEnv.swift", tests / "HomebrewProcessTests.swift",
             "-o", binary]
    result = run(build, work, dict(HOME=directory, TMPDIR=directory, CFFIXED_USER_HOME=directory,
                                   PATH="/usr/bin:/bin", MACOSX_DEPLOYMENT_TARGET="13.0"), 120)
    if result != 0:
        raise SystemExit(f"Compilation failed ({result})")

    failures = []
    for case in cases:
        if time.monotonic() >= deadline:
            raise SystemExit("Suite timeout")
        path = work / case
        path.mkdir()
        shell = work / "missing-shell" if case == "fallback" else binary
        env = dict(HOME=str(path), TMPDIR=str(path), CFFIXED_USER_HOME=str(path),
                   PATH=str(path), SHELL=str(shell), CASE=case)
        result = run([binary, "check"], path, env, 10)
        if result != 0:
            failures.append(case)
            print(f"FAIL {case} ({result}) {sorted(p.name for p in path.glob('*.marker'))}", flush=True)
        else:
            print(f"PASS {case}", flush=True)
    if failures:
        raise SystemExit(f"Failed: {', '.join(failures)}")
