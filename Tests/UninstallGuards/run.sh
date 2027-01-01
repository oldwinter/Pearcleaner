#!/bin/sh
# Run from the repository root with sh Tests/UninstallGuards/run.sh (macOS CLT).
# Modified by oldwinter to run system data regressions in a separate synthetic home.
set -eu
build=$(mktemp -d "${TMPDIR:-/tmp}/pear-guards.XXXXXX")
trap 'rm -r "$build"' EXIT
export HOME="$build/home" CFFIXED_USER_HOME="$build/home"
mkdir "$HOME"

# Use the app's normalization and sensitivity definitions without compiling unrelated views.
{
    echo 'import SwiftUI'
    echo 'extension String {'
    sed -n '/^    func pearFormat()/,/^    }/p' Pearcleaner/Logic/Utilities.swift
    echo '}'
    echo 'extension URL {'
    sed -n '/^extension URL {$/,/^}/p' Pearcleaner/Logic/Utilities.swift |
        sed -n '/^    func localizedName()/,/^}/p'
    sed -n '/^enum SearchSensitivityLevel:/,/^}/p' Pearcleaner/Views/Settings/General.swift
    sed -n '/^func listAppSupportDirectories()/,/^}/p' Pearcleaner/Logic/Logic.swift
} > "$build/Definitions.swift"

# Modified by oldwinter to include the GUI's Foundation-only file selection policy.
# The app's logging and icon dependencies are stubbed in Fixtures.swift.
touch "$build/AlinFoundation.swift"
target="$(uname -m)-apple-macosx13.0"
swiftc -j 1 -target "$target" -emit-module -module-name AlinFoundation "$build/AlinFoundation.swift" -o "$build/AlinFoundation.swiftmodule"
set -- -target "$target" -swift-version 5 -I "$build" "$build/Definitions.swift" \
    Pearcleaner/Views/FilesView/FileReview.swift \
    Pearcleaner/Logic/AppPathsFetch.swift Pearcleaner/Logic/Conditions.swift Pearcleaner/Logic/Locations.swift \
    Tests/UninstallGuards/Fixtures.swift
# Check system API integration first. Only isolated builds are executed.
swiftc -j 1 -typecheck "$@"
swiftc -j 1 -D SYNTHETIC_DISCOVERY -D SYSTEM_ORPHANS "$@" Pearcleaner/Logic/ReversePathsFetch.swift \
    Tests/UninstallGuards/SystemOrphans.swift -o "$build/orphans"
"$build/orphans" "$build"
swiftc -j 1 -D SYNTHETIC_DISCOVERY "$@" Tests/UninstallGuards/UninstallGuards.swift -o "$build/check"
"$build/check" "$build" > "$build/results" || { cat "$build/results"; exit 1; }
cat "$build/results"
grep -q "^PASS" "$build/results"
