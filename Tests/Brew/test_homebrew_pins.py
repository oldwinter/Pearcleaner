"""Added in this fork. Run with /usr/bin/python3 -I Tests/Brew/test_homebrew_pins.py on macOS."""
# Modified by oldwinter to include the formula scan's version dependencies.

import os
from pathlib import Path
import signal
import subprocess
import tempfile

tests = Path(__file__).resolve().parent
logic = tests.parents[1] / "Pearcleaner/Logic"
brew = logic / "Brew"


def section(source, begin, end):
    start = source.index(begin)
    return source[start:source.index(end, start)]


def sources():
    # Keep the real scan, command runner and manager. Omit unrelated services and networking.
    source = (brew / "HomebrewController.swift").read_text()
    controller = (
        "import Foundation\nimport Combine\nimport os\n"
        + section(source, "enum HomebrewError:", "// MARK: - OS Version Helpers")
        + section(source, "func parseDependencyConflict", "func parseAppAlreadyExists")
        + section(source, "\nstruct PkgVersion", "class HomebrewController:")
        + section(source, "class HomebrewController:", "    /// Load minimal package metadata")
        + section(source, "    /// Extract name, displayName", "    // MARK: - Search")
        + section(source, "    func checkPackageTarget", "    func installPackage")
        + section(source, "    func runUninstallCommand", "    func upgradeAllPackages")
        + "}\n"
    )
    for prefix in ("/opt/homebrew", "/usr/local"):
        controller = controller.replace(f'"{prefix}/bin/brew"', 'home + "/fake"').replace(f'"{prefix}"', "home")
    if "/bin/brew" in controller or controller.count('home + "/fake"') != 2:
        raise ValueError("Unexpected Brew path")
    manager = (brew / "HomebrewManager.swift").read_text()
    return (controller + section(manager, "enum InstalledCategory", "    func refreshAll()")
            + section(manager, "    func loadInstalledPackages()", "    func loadTaps()") + "}\n")


with tempfile.TemporaryDirectory(prefix="brew-pins-", dir="/tmp") as directory:
    work = Path(directory)
    home = work / "prefix"
    home.mkdir()
    binary = work / "check"
    (work / "Sources.swift").write_text(sources())
    env = dict(HOME=directory, TMPDIR=directory, CFFIXED_USER_HOME=directory, PATH="/usr/bin:/bin")
    args = ["/usr/bin/swiftc", "-j", "1", "-swift-version", "5", "-enable-bare-slash-regex",
            "-target", f"{os.uname().machine}-apple-macosx13.0", "-whole-module-optimization",
            "Sources.swift", logic / "ProcessEnv.swift", logic / "AppsUpdater/VersionComparison.swift",
            brew / "HomebrewPackage.swift",
            brew / "HomebrewTap.swift", tests / "HomebrewPinTests.swift", "-o", binary]
    with subprocess.Popen(args, cwd=work, env=env, start_new_session=True) as build:
        try:
            if build.wait(timeout=90):
                raise SystemExit("Compilation failed")
        except subprocess.TimeoutExpired:
            build.send_signal(signal.SIGINT)
            raise
    (home / "fake").symlink_to(binary)
    env = dict(HOME=str(home), TMPDIR=str(home), CFFIXED_USER_HOME=str(home), PATH=str(home), SHELL=str(binary))
    subprocess.run([binary], cwd=home, env=env, check=True, timeout=20)
