#!/bin/sh
# Added by oldwinter. Run with sh Tests/OfflineInventory/run.sh on macOS.
set -eu
cd "$(dirname "$0")/../.."
build=$(mktemp -d /tmp/pear-inventory.XXXXXXXX)
trap 'rm -rf "$build"' EXIT
build=$(cd "$build" && pwd -P)
export HOME="$build/home" CFFIXED_USER_HOME="$build/home" TMPDIR="$build/tmp"
mkdir "$HOME" "$TMPDIR"

# Compile the production loading pipeline and model conversions without GUI
# startup, real preferences, Spotlight, code signing or package dependencies.
{
    echo 'import Foundation'
    sed -n '/^extension String {$/,/^}/p; /^func createOptimalChunks</,/^}/p;
        /^func getSortedApps(/,/^}/p' Pearcleaner/Logic/Logic.swift
    sed -n '/^\/\/ MARK: - Helper Functions/,/^    \/\/\/ Fetch app icon/p' Pearcleaner/Logic/AppInfoFetch.swift
    echo '}'
    sed -n '/^extension Array {/,/^}/p; /^class AppInfoFetcher {/,/^}/p;
        /^class SteamAppInfoFetcher {/,/^}/p' Pearcleaner/Logic/AppInfoFetch.swift
    sed -n '/^enum Arch {/,/^}/p' Pearcleaner/Logic/AppState.swift
    sed -n '/^struct AppInfo: /,/^}/p; /^struct AppInfoMini {/,/^}/p;
        /^extension AppInfo {/,/^    }/p' Pearcleaner/Logic/AppState.swift |
        sed '/^    var averageColor: Color? {/,/^    }/d'
    echo '}'
    sed -n '/^func isRestricted(/,/^}/p' Pearcleaner/Logic/Utilities.swift
    echo 'extension String {'
    sed -n '/^    func pearFormat()/,/^    }/p' Pearcleaner/Logic/Utilities.swift
    echo '}'
    sed -n '/^struct OrphanAppIdentity {/,/^}/p; /^struct OrphanInventory {/,/^}/p' Pearcleaner/Logic/ReversePathsFetch.swift
} > "$build/Inventory.swift"

swiftc -j 1 -swift-version 5 -target "$(uname -m)-apple-macosx13.0" \
    -module-cache-path "${PEAR_INVENTORY_MODULE_CACHE:-$build/cache}" "$build/Inventory.swift" \
    Pearcleaner/Logic/AppsUpdater/VersionComparison.swift Tests/OfflineInventory/*.swift -o "$build/check"
"$build/check" "$HOME"
