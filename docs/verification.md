# Verifying Pearcleaner on macOS

Added by the [unofficial maintenance fork](https://github.com/oldwinter/Pearcleaner). Run these commands at the root of a trusted checkout. Use synthetic fixtures for regressions. None of these checks requires launching Pearcleaner, enabling an extension, granting Full Disk Access or installing a helper.

## Quick offline check

With Apple's Command Line Tools (CLT) installed, run the offline check from the repository root.

```sh
/usr/bin/python3 scripts/verify-macos.py
```

The [script](../scripts/verify-macos.py) stops on the first error. It uses Swift 5 language mode, the host architecture, a macOS 13 deployment target and the Debug condition. It reads sources from the current directory, so you can also invoke it by absolute path from another checkout.

- It lints the Xcode project file and parses all Swift files under `Pearcleaner/` plus `Shared/AppGroupDefaults.swift`. The Homebrew parser uses bare slash regex literals, so parsing needs `-enable-bare-slash-regex`.
- It separately type-checks the Swift sources for `PearcleanerSentinel`, `PearcleanerHelper` (with `Lipo.swift`) and `FinderOpen` (with the shared defaults). It also checks the Homebrew package and tap models, plus two updater files with the app's Objective-C bridging header and local module maps.
- It runs in-memory examples of fuzzy matching and numeric version ordering against the production Swift files. Only the temporary test driver and those files run.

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

The shared scheme builds `Pearcleaner` with implicit dependencies enabled. The app embeds FinderOpen and copies the Helper, Sentinel and launch plists into the bundle. Its shell phase marks the **built copy** of `askpass.sh` executable. Xcode may need network access for package resolution. If linking fails, check the private framework search paths and the checkout-relative PackageKit reference. For module import failures, check that the app's Debug and Release flags resolve both module maps under `$(SRCROOT)/Pearcleaner/Logic/AppsUpdater/PrivateFrameworks`.

The CLT-only baseline stopped before compilation because `xcodebuild` requires Xcode. Record the actual result, SDK and commit in the pull request. Even a successful unsigned build leaves signing, entitlements, helper authorization, Finder integration and runtime behavior unverified. Do not install or distribute the output.
