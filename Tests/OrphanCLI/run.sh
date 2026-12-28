#!/bin/bash
# Maintenance fork regression runner. Requires macOS CLT and the pinned
# swift-argument-parser checkout. All generated files stay under a fresh temp directory.
# Modified by oldwinter to compile serially and isolate the regression home.
set -euo pipefail
parser="${1:?Pass the path to a local swift-argument-parser 1.6.1 checkout}"
parser=$(cd "$parser" && pwd)
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/pear-orphans.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/home"
export HOME="$tmp/home" CFFIXED_USER_HOME="$tmp/home"

target="$(uname -m)-apple-macosx13.0"
for module in ArgumentParserToolInfo ArgumentParser; do
    find "$parser/Sources/$module" -name '*.swift' -print0 |
        xargs -0 swiftc -j 1 -target "$target" -swift-version 5 -parse-as-library -module-name "$module" \
          -emit-module -emit-module-path "$tmp/$module.swiftmodule" -emit-object -wmo -I "$tmp" -o "$tmp/$module.o"
done
touch "$tmp/AlinFoundation.swift"
swiftc -j 1 -target "$target" -emit-module -module-name AlinFoundation "$tmp/AlinFoundation.swift" -emit-module-path "$tmp/AlinFoundation.swiftmodule"

# Compile the actual entry point, normalizers and size calculation without
# dragging unrelated GUI code from the same files into the executable.
{
    echo 'import Foundation'
    sed -n '/^@main$/,/^}/p' Pearcleaner/PearcleanerApp.swift
    echo 'extension String {'
    sed -n '/^    func pearFormat()/,/^}/p' Pearcleaner/Logic/Utilities.swift
    echo 'extension URL {'
    sed -n '/^extension URL {$/,/^}/p' Pearcleaner/Logic/Utilities.swift |
        sed -n '/^    func localizedName()/,/^}/p'
    sed -n '/^public func totalSizeOnDisk(for /,/^}/p' Pearcleaner/Logic/Lipo.swift
} > "$tmp/Support.swift"

swiftc -j 1 -target "$target" -swift-version 5 -I "$tmp" "$tmp/ArgumentParserToolInfo.o" "$tmp/ArgumentParser.o" \
    "$tmp/Support.swift" Tests/OrphanCLI/Mocks.swift Pearcleaner/Logic/{CLI,ReversePathsFetch,Conditions}.swift \
    -o "$tmp/Pearcleaner"
swiftc -j 1 -target "$target" -swift-version 5 Tests/OrphanCLI/Regression.swift -o "$tmp/Regression"
"$tmp/Regression" "$tmp"
