#!/bin/sh
# Added by oldwinter. Run with --host for the offscreen SwiftUI check.
# With CLT missing SwiftUI macros, use full Xcode or set SDKROOT to a compatible installed SDK.
set -eu
cd "$(dirname "$0")/../.."
build=$(mktemp -d /tmp/pear-review-test.XXXXXXXX)
trap 'rm -rf "$build"' EXIT
mkdir "$build/home" "$build/tmp"
export HOME="$build/home" CFFIXED_USER_HOME="$build/home" TMPDIR="$build/tmp"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$build/modules}"
mode="${1:-}"
set -- -j 1 -whole-module-optimization -num-threads 1 -swift-version 5 -target "$(uname -m)-apple-macosx13.0" \
    Pearcleaner/Views/FilesView/FileReview.swift Tests/FileReview/main.swift
if [ "$mode" = --host ]; then
    { echo 'import Foundation'
      sed -n '/^func formatRelativeTime(/,/^}/p' Pearcleaner/Logic/Utilities.swift
    } > "$build/Time.swift"
    set -- "$@" -D FILE_REVIEW_HOST Pearcleaner/Views/FilesView/FileReviewHeader.swift \
        Pearcleaner/Style/ControlGroupChrome.swift Pearcleaner/Style/ChromeBorder.swift \
        "$build/Time.swift" Tests/FileReview/Host.swift
fi
swiftc "$@" -o "$build/check"
"$build/check"
