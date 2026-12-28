#!/bin/bash
# Added by oldwinter. Run the production update checks with synthetic inputs on macOS.
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d /tmp/pear-updates.XXXXXXXX)
trap 'rm -rf "$work"' EXIT
mkdir "$work/home"
export HOME="$work/home" CFFIXED_USER_HOME="$work/home" TMPDIR="$work"
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
logic=Pearcleaner/Logic
tests=Tests/AppsUpdater
compiler=(/usr/bin/swiftc -j 1 -swift-version 5 -target "$(uname -m)-apple-macosx13.0"
          -enable-bare-slash-regex "$logic/AppsUpdater/VersionComparison.swift")

"${compiler[@]}" "$logic/AppsUpdater/AppcastURL.swift" "$tests/main.swift" -o "$work/versions"
"$work/versions"

# Keep the actual scan, API decoding and tap fallback. The fixture supplies
# the Cellar root and a local URLSession stand-in. No brew process is created.
controller="$logic/Brew/HomebrewController.swift"
{
    echo 'import Foundation'
    sed -n '/^private func extractVersionFromVariations(/,/^}/p
            /^struct PkgVersion[ :]/,/^}/p' "$controller"
    echo 'extension FixtureController {'
    sed -n '/^    func getFormulaNameDescVersionPin(/,/^    }$/p
            /^    func getOutdatedPackagesHybrid(/,/^    }$/p
            /^    private func checkCorePackagesViaAPI(/,/^    }$/p
            /^    private func checkTapPackagesManually(/,/^    }$/p' "$controller"
    echo '}'
} > "$work/Controller.swift"
"${compiler[@]}" "$logic/Brew/HomebrewPackage.swift" "$work/Controller.swift" \
    "$tests/FormulaChecks.swift" -o "$work/formulae"
"$work/formulae" "$work"
