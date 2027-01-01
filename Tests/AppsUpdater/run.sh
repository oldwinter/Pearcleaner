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
failed=0
compiler=(/usr/bin/swiftc -j 1 -swift-version 5 -target "$(uname -m)-apple-macosx13.0"
          -enable-bare-slash-regex "$logic/AppsUpdater/VersionComparison.swift")

"${compiler[@]}" "$logic/AppsUpdater/AppcastURL.swift" "$tests/main.swift" -o "$work/versions"
"$work/versions" || failed=1

# Keep the actual scan, API decoding and tap fallback. The fixture supplies
# the Cellar root and a local URLSession stand-in. No brew process is created.
controller="$logic/Brew/HomebrewController.swift"
{
    echo 'import Foundation'
    sed -n '/^private func extractVersionFromVariations(/,/^}/p
            /^struct PkgVersion[ :]/,/^}/p' "$controller"
    echo 'extension FixtureController {'
    sed -n '/^    func getFormulaNameDescVersionPin(/,/^    }$/p
            /^    func isPinned(_ package: HomebrewPackageID) -> Bool {$/,/^    }$/p
            /^    func getOutdatedPackagesHybrid(/,/^    }$/p
            /^    private func checkCorePackagesViaAPI(/,/^    }$/p
            /^    private func checkTapPackagesManually(/,/^    }$/p' "$controller"
    echo '}'
} > "$work/Controller.swift"
"${compiler[@]}" "$logic/Brew/HomebrewPackage.swift" "$work/Controller.swift" \
    "$tests/FormulaChecks.swift" -o "$work/formulae"
"$work/formulae" "$work" || failed=1

# Compile the check callbacks and the complete install driver.
# No updater, user defaults, network or installation backend is linked.
updater="$logic/AppsUpdater"
{
    # When the inventory helper is present, use its actual plist conversion.
    if grep -q '^private func bundleVersion(' "$logic/AppInfoFetch.swift"; then
        sed -n '/^private func nonEmptyString(/,/^}$/p
                /^private func bundleVersion(/,/^}$/p' "$logic/AppInfoFetch.swift"
        compiler+=(-D HAS_BUNDLE_VERSION)
    fi
    sed -n '/^enum UpdateSource:/,/^}$/p
            /^enum UpdateStatus:/,/^}$/p
            /^struct UpdateableApp:/,/^}$/p' "$updater/Models.swift"
    sed -n '/^extension Version {/,/^}$/p
            /^extension SUAppcastItem {/,/^}$/p
            /^private enum SparkleUpdateResult {/,/^}$/p
            /^private class SparkleCheckerOperation:/,/^    }$/p
            /^    private func finish(/,/^    }$/p
            /^    private func createUpdate(/,/^    }$/p
            /^    func showUpdateFound(/,/^    }$/p
            /^    private func processResult(/,/^    }$/p
            /^    func allowedChannels(/,/^}$/p' "$updater/SparkleUpdateChecker.swift"
    sed -n '/^class SparkleUpdateDriver:/,/^}$/p' "$updater/SparkleUpdateDriver.swift"
    cat "$tests/SparkleChecks.swift"
} > "$work/SparkleChecks.swift"
"${compiler[@]}" "$work/SparkleChecks.swift" -o "$work/sparkle"
"$work/sparkle" || failed=1
exit "$failed"
