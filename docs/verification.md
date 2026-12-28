# Verifying Pearcleaner on macOS

Added and modified by the [unofficial maintenance fork](https://github.com/oldwinter/Pearcleaner). Run these commands at the root of a trusted checkout. Use synthetic fixtures for regressions. None of these checks requires launching Pearcleaner, enabling an extension, granting Full Disk Access or installing a helper.

## Quick offline check

With Apple's Command Line Tools (CLT) installed, run the offline check from the repository root.

```sh
/usr/bin/python3 scripts/verify-macos.py
```

The [script](../scripts/verify-macos.py) stops on the first error. It uses Swift 5 language mode, the host architecture, a macOS 13 deployment target and the Debug condition. It reads sources from the current directory, so you can also invoke it by absolute path from another checkout.

- It lints the Xcode project file and parses all Swift files under `Pearcleaner/` plus `Shared/AppGroupDefaults.swift`. The Homebrew parser uses bare slash regex literals, so parsing needs `-enable-bare-slash-regex`.
- It separately type-checks the Swift sources for `PearcleanerSentinel`, `PearcleanerHelper` (with `Lipo.swift`) and `FinderOpen` (with the shared defaults). It also checks the Homebrew package and tap models, plus two updater files with the app's Objective-C bridging header and local module maps.
- It runs in-memory examples of fuzzy matching and numeric version ordering against the production Swift files. It also compiles and runs [updater checks](../Tests/AppsUpdater/main.swift) for display versions, builds, prerelease names, feed URLs and DevMate detection. Those tests use synthetic strings and temporary bundles with empty placeholder files. They make no network requests.

Look for `Offline checks passed`. A change to a view or controller may still have type errors. Use the next check for those changes and run any focused regression tests for the behavior you changed.

## Type-check the app with CLT

This check needs GitHub access. Confirm that the tested SDK is available with `xcrun --sdk macosx26.5 --show-sdk-path`. The SDK choice applies only to this invocation.

```sh
/usr/bin/python3 scripts/verify-macos.py --app-sdk macosx26.5
```

This repeats the offline checks with the specified SDK, then downloads dependencies into a temporary directory. It uses the [locked revisions](../Pearcleaner.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved) of AlinFoundation and swift-argument-parser to emit Swift modules. It verifies the Sparkle 2.8.0 archive against the [package checksum](https://github.com/sparkle-project/Sparkle/blob/9a1d2a19d3595fcf8d9c447173f9a1687b3dcadb/Package.swift) and extracts only headers and the module map. Review the checksum and archive layout when updating Sparkle.

Look for `App type-check passed` at the end. On the [baseline sources](https://github.com/oldwinter/Pearcleaner/tree/7724df7111bff82ae243301cf701992ef05ecf19), Apple Swift 6.4.2 on arm64 passed the offline check with SDK 27.2 and the app check with SDK 26.5 (104 Swift files). With CLT and SDK 27.2, AlinFoundation's `@State` required an unavailable `SwiftUIMacros` plugin.

Both CLT checks pass paths to the CommerceKit and StoreFoundation module maps directly. They cannot verify Xcode build settings, target membership, resource compilation, private framework linkage or packaging. The script creates no products in the checkout.

## Attempt an unsigned Debug build with full Xcode

The [project](../Pearcleaner.xcodeproj/project.pbxproj) has four native targets and no test target. There is no root Swift package. Use a full Xcode with support for the project's synchronized groups and icon assets. Check `xcodebuild -version` first. If only CLT is selected, prefix the Xcode commands with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` when Xcode is installed there.

```sh
build_dir=$(mktemp -d) && xcodebuild \
  -project Pearcleaner.xcodeproj -scheme 'Pearcleaner Debug' \
  -configuration Debug -destination 'platform=macOS' \
  -derivedDataPath "$build_dir/DerivedData" -onlyUsePackageVersionsFromResolvedFile \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
```

The shared scheme builds `Pearcleaner` with implicit dependencies enabled. The fork's app target excludes FinderOpen, the helper, Sentinel and their launch plists. Its shell phase marks the **built copy** of `askpass.sh` executable. Xcode may need network access for package resolution. If linking fails, check the private framework search paths and the checkout-relative PackageKit reference. For module import failures, check that the app's Debug and Release flags resolve both module maps under `$(SRCROOT)/Pearcleaner/Logic/AppsUpdater/PrivateFrameworks`.

The CLT-only baseline stopped before compilation because `xcodebuild` requires Xcode. Record the actual result, SDK and commit in the pull request. Even a successful unsigned build leaves signing, entitlements and runtime behavior unverified. Do not install or distribute the output.

## Unofficial Release build

These instructions are for oldwinter's **5.4.4-ow.1** only. Use a clean checkout of the published commit, full Xcode and a fresh build directory. Record the commit, Xcode and SDK versions, target architectures and final digest. Use the committed `Package.resolved`. The upstream export plist, signing teams and separate companion schemes are outside this build.

### Assemble and verify

Build without Xcode signing. SwiftPM verifies its pinned Sparkle 2.8.0 archive against SHA-256 `dfb69c5b4d040a162c8076817e96ef635f5627f3af606222376c870e03b9f8ca`. The embed phase can strip signed framework files such as headers. Restore the whole framework from that same build's verified artifact, keeping symlinks, nested signatures and licenses intact. Sign only the outer app ad hoc. A trial with hardened runtime passed signature checks but failed to load Sparkle because the host and the framework had different team identities.

The Xcode project retains `ENABLE_HARDENED_RUNTIME = YES` for both Debug and Release. A signed build launched directly from Xcode can therefore fail to load Sparkle. This Release configuration skips Xcode signing (`CODE_SIGNING_ALLOWED = NO`), so that setting cannot add the runtime flag to the unsigned output. The separate `codesign` step below signs the outer app ad hoc without `--options runtime` or additional entitlements. Leave system protections and library validation settings unchanged.

```sh
set -eu
work=$(mktemp -d /tmp/pear-ow.XXXXXXXX)
dd="$work/DerivedData"
xcodebuild -version
xcodebuild -project Pearcleaner.xcodeproj -scheme 'Pearcleaner Release' \
  -configuration Release -destination 'generic/platform=macOS' -jobs 1 \
  -derivedDataPath "$dd" -onlyUsePackageVersionsFromResolvedFile \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_ENTITLEMENTS= \
  DEVELOPMENT_TEAM= PROVISIONING_PROFILE_SPECIFIER= \
  GCC_GENERATE_DEBUGGING_SYMBOLS=NO SWIFT_SERIALIZE_DEBUGGING_OPTIONS=NO build

app="$dd/Build/Products/Release/Pearcleaner.app"
info="$app/Contents/Info.plist"
test "$(plutil -extract CFBundleIdentifier raw -o - "$info")" = com.alienator88.Pearcleaner
test "$(plutil -extract CFBundleShortVersionString raw -o - "$info")" = 5.4.4
test "$(plutil -extract CFBundleVersion raw -o - "$info")" = 122
cmp LICENSE.md "$app/Contents/Resources/LICENSE.md"
cmp THIRD-PARTY-NOTICES.txt "$app/Contents/Resources/THIRD-PARTY-NOTICES.txt"

src=$(find "$dd/SourcePackages/artifacts" -type d \
  -path '*/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework')
dst="$app/Contents/Frameworks/Sparkle.framework"
test -d "$src" && test -d "$dst" || exit 1
codesign --verify --strict --deep --verbose=2 "$src"
mv "$dst" "$work/stripped.framework"
ditto "$src" "$dst"
diff -qr "$src" "$dst"
codesign --verify --strict --deep --verbose=2 "$dst"
codesign --sign - --timestamp=none "$app"
codesign --verify --strict --deep --verbose=2 "$app"
codesign -dvvv "$app"
codesign -d --entitlements - "$app"
otool -L "$app/Contents/MacOS/Pearcleaner"
lipo -archs "$app/Contents/MacOS/Pearcleaner"
```

Verify `Signature=adhoc`, no team or privileged entitlements on the host, no app group, no runtime flag and no absolute build paths in the load commands. Preserve the original Sparkle signature. Use `--deep` for verification only. Inspect the complete bundle for build paths (including the checkout, home, temporary directory and DerivedData), personal information, credentials, profiles, signing files, logs, debug symbols and unintended executables. Check for FinderOpen, PearcleanerHelper, PearcleanerSentinel and both launch plists. Stop packaging if any check fails. Keep the framework's own signed components intact.

Ship only the verified app plus `LICENSE.md` (including the Commons Clause), `THIRD-PARTY-NOTICES.txt` and a short readme covering the fork, [manual downloads](https://github.com/oldwinter/Pearcleaner/releases), limitations below and source commit. Retain the authors' credits and modified-file notices in source. Verify the extracted archive again and publish its SHA-256. Ad hoc signatures provide no Developer ID or notarization. macOS may refuse to open the download. Leave system protections enabled. Signature checks alone cannot establish runtime compatibility, including loading Sparkle and the private system frameworks.

### Trial boundaries

- Use a clean Mac or VM with no upstream installation, registration, cask, scheduled update or `pear` link. Keep `Pearcleaner.app` intact. Its name and identifier preserve existing app exclusions. macOS can resolve either copy by the shared identifier. The GUI reads and writes the original preferences and support data, including undo history. The orphan CLI reads the same folders and exclusions. Avoid shared data, resets and concurrent use.
- The helper requires matching signing certificates. This app neither registers nor contacts it. FinderOpen uses the original app group. Sentinel shares the original launch identity and watcher notifications. Neither companion is embedded or managed here. The fork avoids the original Services and `pear://` registrations, uses `pear-ow://` and omits self-uninstall. The GUI's Files view blocks the Uninstall button action for the shared bundle ID. Do not use other tools, such as architecture or translation pruning, on either copy.
- The CLI's synchronous dispatcher prints help for `uninstall` and `uninstall-all` with a path. Exit status 0 in that case means help was shown. No uninstall or bundle ID check ran. Outside a terminal, `uninstall-all` can fall through to GUI startup. `remove-orphaned` without `--dry-run` can move files to Trash without confirmation.
- Listing and [orphan previews](orphan-cli.md) do not require the daemon. A scan can still stop for insufficient access. Real operations can prompt for administrator authorization even for writable files. Protected-file checks may block `remove-orphaned`, and helper-only operations are unavailable. Use synthetic data for verification.
- The fork has no automatic self-updater. Sparkle is retained for other apps. An explicit feed must be a valid HTTP(S) URL. Only a missing key permits a DevMate feed with a valid bundle ID and executable framework. Unknown versions can suppress updates. A higher numeric build breaks a tie between equal release versions. The app blocks installing, adopting, removing or upgrading the original `pearcleaner` cask and skips bulk upgrades if that cask is present. Its optional Homebrew schedule and password cache use separate identifiers. External tools and pre-existing schedules remain outside its control.
