"""Added by oldwinter/Pearcleaner for manual checks with macOS Command Line Tools."""

import argparse
import hashlib
import json
from pathlib import Path
import platform
import subprocess
import tempfile


def run(*command):
    subprocess.run(command, check=True)


def prepare_modules(work, compiler, lock):
    """Use only the pinned package sources and Sparkle's public headers."""
    pins = {pin["identity"]: pin["state"] for pin in json.loads(lock.read_text())["pins"]}

    def download(url, dest):
        print(f"Fetching {url}", flush=True)
        run("curl", "-qfsSL", "--proto", "=https", "--max-time", "120", "-o", dest, url)

    for repo, modules in [
        ("apple/swift-argument-parser", ["ArgumentParserToolInfo", "ArgumentParser"]),
        ("alienator88/AlinFoundation", ["AlinFoundation"]),
    ]:
        package = repo.split("/")[1].lower()
        revision = pins[package]["revision"]
        archive = work / "package.tar.gz"
        download(f"https://codeload.github.com/{repo}/tar.gz/{revision}", archive)
        root = work / package
        root.mkdir()
        run("tar", "-xzf", archive, "-C", root, "--strip-components", "1", "--include", "*/Sources/*")
        for name in modules:
            sources = sorted((root / "Sources" / name).rglob("*.swift"))
            run(*compiler, "-parse-as-library", "-emit-module", "-module-name", name,
                "-I", work, "-emit-module-path", work / f"{name}.swiftmodule", *sources)

    version = pins["sparkle"]["version"]
    archive = work / "sparkle.zip"
    download(f"https://github.com/sparkle-project/Sparkle/releases/download/{version}/"
             "Sparkle-for-Swift-Package-Manager.zip", archive)
    # Checksum from Sparkle 2.8.0's Package.swift. Review on a pin change.
    checksum = "dfb69c5b4d040a162c8076817e96ef635f5627f3af606222376c870e03b9f8ca"
    if hashlib.sha256(archive.read_bytes()).hexdigest() != checksum:
        raise SystemExit("Sparkle archive does not match the reviewed checksum")
    for folder, pattern in [("Headers", "*.h"), ("Modules", "module.modulemap")]:
        dest = work / "Sparkle.framework" / folder
        dest.mkdir(parents=True)
        run("unzip", "-qj", archive, f"*/Sparkle.framework/Versions/B/{folder}/{pattern}", "-d", dest)


parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--app-sdk", help="also fetch pinned dependencies and type-check the app with this SDK")
args = parser.parse_args()
project = Path("Pearcleaner.xcodeproj")
run("plutil", "-lint", project / "project.pbxproj")
sdk = subprocess.check_output(["xcrun", "--sdk", args.app_sdk or "macosx", "--show-sdk-path"], text=True).strip()
flags = ["-sdk", sdk, "-swift-version", "5", "-target", f"{platform.machine()}-apple-macosx13.0", "-D", "DEBUG"]
compiler = ["xcrun", "swiftc", "-j", "1", *flags]
logic = Path("Pearcleaner/Logic")
updater = logic / "AppsUpdater"
maps = updater / "PrivateFrameworks"
shared = "Shared/AppGroupDefaults.swift"
app = [*sorted(Path("Pearcleaner").rglob("*.swift")), shared]

print(f"Checking sources with {sdk}", flush=True)
run("xcrun", "swiftc", "-version")
run(*compiler, "-parse", "-enable-bare-slash-regex", *app)
print("Type-checking Sentinel, Helper, FinderOpen and Homebrew models", flush=True)
run(*compiler, "-typecheck", *Path("PearcleanerSentinel").glob("*.swift"))
run(*compiler, "-typecheck", *Path("PearcleanerHelper").glob("*.swift"), logic / "Lipo.swift")
run(*compiler, "-typecheck", "-application-extension", "FinderOpen/FinderOpen.swift", shared)
run(*compiler, "-typecheck", logic / "Brew/HomebrewPackage.swift", logic / "Brew/HomebrewTap.swift")

# Pass local paths directly so the same source check also works on pre-fix branches.
bridge = [
    "-import-objc-header", logic / "PKG/Pearcleaner-Bridging-Header.h",
    "-Xcc", f"-I{maps}/CFBundle",
    "-Xcc", f"-fmodule-map-file={maps}/CommerceKit/module.modulemap",
    "-Xcc", f"-fmodule-map-file={maps}/StoreFoundation/module.modulemap",
]
print("Type-checking updater imports and the bridging header", flush=True)
run(*compiler, "-typecheck", *bridge, updater / "AppStoreReset.swift", updater / "SSPurchase+Extension.swift")

with tempfile.TemporaryDirectory() as directory:
    work = Path(directory)
    fixture = work / "main.swift"
    fixture.write_text("""
import Foundation
struct Item: FuzzySearchable { let searchableString: String }
let item = Item(searchableString: "Pear")
let expected = [NSRange(location: 0, length: 1), NSRange(location: 3, length: 1)]
guard item.fuzzyMatch(query: "PR").matchedParts == expected,
      item.fuzzyMatch(query: "Px").weight == 0 else { print("Fuzzy search failed"); exit(1) }
guard Version(versionNumber: "1.9", buildNumber: nil) < Version(versionNumber: "1.10", buildNumber: nil)
    else { print("Numeric version ordering failed"); exit(1) }
""")
    run("xcrun", "swiftc", "-frontend", "-interpret", *flags, fixture,
        logic / "FuzzySearch.swift", updater / "VersionComparison.swift")
    run(*compiler, updater / "VersionComparison.swift", updater / "AppcastURL.swift",
        "Tests/AppsUpdater/main.swift", "-o", work / "check-updater")
    run(work / "check-updater")
    print("Offline checks passed", flush=True)
    if args.app_sdk:
        prepare_modules(work, compiler, project / "project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
        print(f"Type-checking {len(app)} app sources", flush=True)
        run(*compiler, "-typecheck", "-whole-module-optimization", "-enable-bare-slash-regex",
            "-module-name", "Pearcleaner", "-I", work, "-F", work, *bridge, *app)
        print(f"App type-check passed ({len(app)} Swift files)")
