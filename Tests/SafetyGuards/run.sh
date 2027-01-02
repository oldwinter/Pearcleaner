#!/bin/sh
# Isolated temp-dir unit test suite for Pearcleaner safety boundaries & state machines.
# Compiles production logic directly from source with zero access to live host files.
# Run from repository root: sh Tests/SafetyGuards/run.sh
set -eu

build=$(mktemp -d "${TMPDIR:-/tmp}/pear-safety-guards.XXXXXX")
trap 'rm -rf "$build"' EXIT

# Extract production safety/state-machine enums & structs directly from source so
# mutations to production code immediately affect this test binary.
{
    echo 'import Foundation'
    echo 'import Darwin'
    echo 'import Security'
    echo ''
    sed -n '/^enum DeletionSafety {/,/^class FileManagerUndo {/p' Pearcleaner/Logic/UndoManager.swift | sed '$d'
    echo ''
    sed -n '/^enum PKGPathSafety {/,/^@available/p' Pearcleaner/Logic/PKG/PKGManager.swift | sed '$d'
    echo ''
    sed -n '/^enum UninstallLifecycleState:/,/^class AppState:/p' Pearcleaner/Logic/AppState.swift | sed '$d'
    echo ''
    echo 'enum FolderSettingsSafety {'
    sed -n '/^    static func validatedAppFolderPath/,/^    \/\/ Application folders/p' Pearcleaner/Views/Settings/Folders.swift | sed '$d'
    echo '}'
} > "$build/ProductionSlices.swift"

target="$(uname -m)-apple-macosx13.0"
swiftc -target "$target" -swift-version 5 \
    "$build/ProductionSlices.swift" \
    PearcleanerHelper/CodesignCheck.swift \
    Pearcleaner/Logic/Lipo.swift \
    Tests/SafetyGuards/SafetyGuards.swift \
    -o "$build/safety-guards"

sandbox=$(mktemp -d "${TMPDIR:-/tmp}/pear-safety-sandbox.XXXXXX")
trap 'rm -rf "$build" "$sandbox"' EXIT

"$build/safety-guards" "$sandbox"
