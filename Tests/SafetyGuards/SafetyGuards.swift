// Isolated unit tests for DeletionSafety, CodesignCheck, PKGPathSafety, Lipo,
// FolderSettingsSafety, UninstallStateMachine, OrphanStateMachine, and SelectionSafety.
// All filesystem operations stay strictly inside the temporary sandbox directory.
import Foundation
import Darwin

@main
struct SafetyGuards {
    static var failures = 0
    static var checks = 0

    static func assertTrue(_ condition: Bool, _ message: String) {
        checks += 1
        if !condition {
            FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
            failures += 1
        }
    }

    static func assertEqual<T: Equatable>(_ lhs: T, _ rhs: T, _ message: String) {
        checks += 1
        if lhs != rhs {
            FileHandle.standardError.write(Data("FAIL: \(message) (got \(lhs), expected \(rhs))\n".utf8))
            failures += 1
        }
    }

    static func runShell(_ command: String, cwd: URL? = nil) -> (status: Int32, output: String) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", command]
        if let cwd {
            task.currentDirectoryURL = cwd
        }
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = pipe
        do {
            try task.run()
        } catch {
            return (-1, error.localizedDescription)
        }
        try? pipe.fileHandleForWriting.close()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return (task.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }

    static func appendBE32(_ data: inout Data, _ value: UInt32) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    static func appendLE32(_ data: inout Data, _ value: UInt32) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    static func main() throws {
        let fm = FileManager.default
        let sandbox = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
        let fakeHome = sandbox.appendingPathComponent("Home", isDirectory: true)
        let fakeTrash = fakeHome.appendingPathComponent(".Trash", isDirectory: true)
        let customApps = fakeHome.appendingPathComponent("CustomApps", isDirectory: true)
        let safeWork = fakeHome.appendingPathComponent("Library/Caches/com.example.TempApp", isDirectory: true)
        try fm.createDirectory(at: fakeTrash, withIntermediateDirectories: true)
        try fm.createDirectory(at: customApps, withIntermediateDirectories: true)
        try fm.createDirectory(at: safeWork, withIntermediateDirectories: true)

        let userAppPaths = [customApps.path + "/", "~/ExtraApps"]

        // MARK: 1. Path Validation Bypasses (Case, Firmlink, Empty/Relative, Symlinks, UserAppPaths)
        for blocked in [
            "", "   ", "relative/path", "/tmp/bad\0name",
            "/", "/Applications", "/applications", "/APPLICATIONS/",
            "/Library", "/library", "/Library/Application Support",
            "/System", "/SYSTEM", "/System/Applications/Safari.app", "/System/Library/CoreServices/Finder.app",
            "/System/Volumes/Data/Applications", "/System/Volumes/Data/Library",
            "/Private/var", "/var", "/tmp", "/private/tmp", "/Users", "/Volumes",
            "/Applications/Safari.app", "/applications/safari.app", "/Applications/Utilities",
            fakeHome.path, fakeHome.path.uppercased(),
            fakeTrash.path,
            fakeHome.appendingPathComponent("Documents").path,
            fakeHome.appendingPathComponent("Library").path,
            fakeHome.appendingPathComponent("Library/Application Support").path,
            customApps.path,
            customApps.path.lowercased(),
            fakeHome.appendingPathComponent("ExtraApps").path
        ] {
            // Note: "~/ExtraApps" expands against real NSHomeDirectory(), so test explicit customApps too.
            if blocked == fakeHome.appendingPathComponent("ExtraApps").path { continue }
            assertTrue(
                !DeletionSafety.validateDeletionPath(blocked, homeDirectory: fakeHome.path, userAppPaths: userAppPaths, selfBundlePath: "/Applications/Pearcleaner.app"),
                "Blocked path must be rejected: '\(blocked)'"
            )
        }
        assertTrue(
            !DeletionSafety.validateDeletionPath("/applications/pearcleaner.app", homeDirectory: fakeHome.path, userAppPaths: userAppPaths, selfBundlePath: "/Applications/Pearcleaner.app"),
            "Self bundle path must be rejected case-insensitively"
        )

        // Intermediate symlink pointing to `/` and symlink + `..` traversal
        let rootLink = sandbox.appendingPathComponent("rootlink")
        let libLink = sandbox.appendingPathComponent("liblink")
        try fm.createSymbolicLink(at: rootLink, withDestinationURL: URL(fileURLWithPath: "/"))
        try fm.createSymbolicLink(at: libLink, withDestinationURL: URL(fileURLWithPath: "/Library"))
        assertTrue(
            !DeletionSafety.validateDeletionPath(rootLink.path + "/Applications", homeDirectory: fakeHome.path, userAppPaths: userAppPaths),
            "Intermediate symlink to /Applications must be blocked"
        )
        assertTrue(
            !DeletionSafety.validateDeletionPath(libLink.path + "/../Applications", homeDirectory: fakeHome.path, userAppPaths: userAppPaths),
            "Symlink + '..' traversal to /Applications must be blocked"
        )

        // Legitimate app cache file and final-component dangling symlink MUST be allowed
        let validFile = safeWork.appendingPathComponent("cache.db")
        try Data("ok".utf8).write(to: validFile)
        assertTrue(
            DeletionSafety.validateDeletionPath(validFile.path, homeDirectory: fakeHome.path, userAppPaths: userAppPaths),
            "Legitimate app cache file must be allowed"
        )
        let danglingLink = safeWork.appendingPathComponent("dead-link")
        try fm.createSymbolicLink(at: danglingLink, withDestinationURL: URL(fileURLWithPath: "/nonexistent/target"))
        assertTrue(DeletionSafety.isSymbolicLink(atPath: danglingLink.path), "Dangling symlink must be detected via lstat")
        assertTrue(DeletionSafety.entryExists(atPath: danglingLink.path), "Dangling symlink must report entryExists == true")
        assertTrue(
            DeletionSafety.validateDeletionPath(danglingLink.path, homeDirectory: fakeHome.path, userAppPaths: userAppPaths),
            "Final-component dangling symlink in cache folder must be allowed"
        )
        assertTrue(
            !DeletionSafety.isProtectedForMove(danglingLink),
            "Dangling symlink inside writable folder must NOT report isProtectedForMove == true"
        )

        // Read-only parent directory MUST report isProtectedForMove == true even if child file is writable
        let lockedDir = sandbox.appendingPathComponent("ReadOnlyParent", isDirectory: true)
        try fm.createDirectory(at: lockedDir, withIntermediateDirectories: true)
        let writableChild = lockedDir.appendingPathComponent("child.plist")
        try Data("child".utf8).write(to: writableChild)
        try fm.setAttributes([.posixPermissions: 0o666], ofItemAtPath: writableChild.path)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: lockedDir.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedDir.path) }
        assertTrue(
            DeletionSafety.isProtectedForMove(writableChild),
            "Writable file inside read-only parent directory must report isProtectedForMove == true"
        )
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedDir.path)

        // MARK: 2. Bundle Folder Name Sanitization & Real Shell Command Injection Proof
        let evilName = "../../Desktop/$(touch \(sandbox.path)/pwned)"
        let sanitized = DeletionSafety.sanitizeBundleFolderName(evilName)
        assertTrue(!sanitized.contains("/") && !sanitized.contains(".."), "Sanitized bundle folder must strip '/' and '..': \(sanitized)")
        let bundleFolder = fakeTrash.appendingPathComponent("\(sanitized)_2027-01-02_00-00-00", isDirectory: true)
        assertTrue(DeletionSafety.isDirectChild(bundleFolder.path, of: fakeTrash.path), "Bundle folder must be a direct child of Trash")
        assertTrue(!DeletionSafety.isDirectChild(fakeTrash.appendingPathComponent("../escape").path, of: fakeTrash.path), "Traversal bundle folder must fail isDirectChild")

        let markerName = "INJECTION_MARKER"
        let markerFile = sandbox.appendingPathComponent(markerName)
        let injectionNames = [
            "file$(touch \(markerName)).txt",
            "file`touch \(markerName)`.txt",
            "file\"; touch \(markerName); #.txt",
            "file'; touch \(markerName); #.txt",
            "-rf"
        ]
        var injectionURLs: [URL] = []
        for name in injectionNames {
            let u = safeWork.appendingPathComponent(name)
            try Data("payload-\(name)".utf8).write(to: u)
            injectionURLs.append(u)
        }
        let allocated = DeletionSafety.allocateUniqueNames(for: injectionURLs)
        let pairs = allocated.map { (trashURL: bundleFolder.appendingPathComponent($0.finalName), originalURL: $0.url) }
        let delCmd = DeletionSafety.buildDeleteCommand(bundleFolderPath: bundleFolder.path, pairs: pairs)
        let delRes = runShell(delCmd, cwd: sandbox)
        assertEqual(delRes.status, 0, "Safe delete command with metacharacter filenames must succeed: \(delRes.output)")
        assertTrue(!fm.fileExists(atPath: markerFile.path), "Shell command injection MUST NOT execute")
        for pair in pairs {
            assertTrue(!fm.fileExists(atPath: pair.originalURL.path), "Original file must have moved: \(pair.originalURL.lastPathComponent)")
            assertTrue(fm.fileExists(atPath: pair.trashURL.path), "Trashed file must exist: \(pair.trashURL.lastPathComponent)")
        }

        // Place Finder .DS_Store inside trash bundle folder, then restore — must still exit 0 and clean bundle dir!
        try Data("ds".utf8).write(to: bundleFolder.appendingPathComponent(".DS_Store"))
        let validatedRestore = DeletionSafety.validateRestorePairs(
            pairs,
            trashDirectory: fakeTrash.path,
            homeDirectory: fakeHome.path,
            userAppPaths: userAppPaths
        )
        assertTrue(validatedRestore != nil, "Valid restore pairs must pass validation")
        let restoreCmd = DeletionSafety.buildRestoreCommand(pairs: validatedRestore!, bundleFolderToRemove: bundleFolder.path)
        let restoreRes = runShell(restoreCmd, cwd: sandbox)
        assertEqual(restoreRes.status, 0, "Restore command with .DS_Store in bundle folder must succeed: \(restoreRes.output)")
        assertTrue(!fm.fileExists(atPath: markerFile.path), "Restore must NOT trigger shell injection")
        assertTrue(!fm.fileExists(atPath: bundleFolder.path), "Restore must clean empty trash bundle folder with .DS_Store")
        for pair in pairs {
            assertTrue(fm.fileExists(atPath: pair.originalURL.path), "File must be restored: \(pair.originalURL.lastPathComponent)")
        }

        // MARK: 3. Chained Failure Preservation (`&&`), In-Batch Collision Prevention, and Restore Guards
        let missingFile = safeWork.appendingPathComponent("does-not-exist.txt")
        let failPairs = [
            (trashURL: bundleFolder.appendingPathComponent("missing"), originalURL: missingFile),
            (trashURL: bundleFolder.appendingPathComponent("valid"), originalURL: validFile)
        ]
        let failCmd = DeletionSafety.buildDeleteCommand(bundleFolderPath: bundleFolder.path, pairs: failPairs)
        let failRes = runShell(failCmd)
        assertTrue(failRes.status != 0, "Failed first move must NOT be masked by succeeding later move")
        assertTrue(fm.fileExists(atPath: validFile.path), "Short-circuit && must stop before moving subsequent files after error")

        // In-batch duplicate collision: /a/foo, /b/foo, /c/foo-1, /d/FOO must get 4 distinct case-insensitive names
        let dupURLs = ["/a/foo", "/b/foo", "/c/foo-1", "/d/FOO"].map { URL(fileURLWithPath: $0) }
        let dupAllocated = DeletionSafety.allocateUniqueNames(for: dupURLs)
        let lowerNames = Set(dupAllocated.map { $0.finalName.lowercased() })
        assertEqual(lowerNames.count, 4, "In-batch duplicate/case-colliding names must all be unique")

        // Restore tampering checks
        let outsideTrashPair = [(trashURL: sandbox.appendingPathComponent("evil.plist"), originalURL: safeWork.appendingPathComponent("new.plist"))]
        assertTrue(
            DeletionSafety.validateRestorePairs(outsideTrashPair, trashDirectory: fakeTrash.path, homeDirectory: fakeHome.path) == nil,
            "Restore source outside ~/.Trash must be rejected"
        )
        let overwritePair = [(trashURL: fakeTrash.appendingPathComponent("b_1/cache.db"), originalURL: validFile)]
        assertTrue(
            DeletionSafety.validateRestorePairs(overwritePair, trashDirectory: fakeTrash.path, homeDirectory: fakeHome.path) == nil,
            "Restore destination that already exists on disk must be rejected (no silent overwrite)"
        )
        let systemDestPair = [(trashURL: fakeTrash.appendingPathComponent("b_1/evil"), originalURL: URL(fileURLWithPath: "/Library/LaunchDaemons"))]
        assertTrue(
            DeletionSafety.validateRestorePairs(systemDestPair, trashDirectory: fakeTrash.path, homeDirectory: fakeHome.path) == nil,
            "Restore destination targeting critical system directory must be rejected"
        )

        // MARK: 4. Privileged Helper CodesignCheck Auth Boundary
        let certA = Data([0x30, 0x82, 0x01, 0xAA])
        let certB = Data([0x30, 0x82, 0x01, 0xBB])
        assertTrue(!CodesignCheck.signingIdentityMatches(selfCerts: [], clientCerts: [], clientIdentifier: "com.alienator88.Pearcleaner"), "Empty ad-hoc cert arrays MUST be rejected")
        assertTrue(!CodesignCheck.signingIdentityMatches(selfCerts: [certA], clientCerts: [certA], clientIdentifier: "com.attacker.tool"), "Wrong bundle identifier MUST be rejected")
        assertTrue(!CodesignCheck.signingIdentityMatches(selfCerts: [certA], clientCerts: [certA], clientIdentifier: nil), "Nil bundle identifier MUST be rejected")
        assertTrue(!CodesignCheck.signingIdentityMatches(selfCerts: [certA], clientCerts: [certB], clientIdentifier: "com.alienator88.Pearcleaner"), "Mismatched certificates MUST be rejected")
        assertTrue(CodesignCheck.signingIdentityMatches(selfCerts: [certA], clientCerts: [certA], clientIdentifier: "com.alienator88.Pearcleaner"), "Matching non-empty cert + expected identifier must pass")

        // MARK: 5. PKG BOM Path Safety
        let bomResolved = PKGPathSafety.resolveAndFilterBOMPaths(
            entries: [
                ".",
                "./",
                "MyApp.app",
                "MyApp.app/Contents/Info.plist",
                "../../Users/alice/Documents",
                "/Users/alice/Documents",
                "/Applications/",
                "/Library/Fonts",
                "/opt/homebrew/bin",
                "foo/._resourceFork",
                "foo._v2/data.plist"
            ],
            installLocation: "Applications"
        )
        assertTrue(bomResolved.contains("/Applications/MyApp.app"), "Relative installLocation 'Applications' must resolve to '/Applications/MyApp.app'")
        assertTrue(bomResolved.contains("/Applications/foo._v2/data.plist"), "Legitimate path containing '._' in dir name must be preserved")
        assertTrue(!bomResolved.contains(where: { $0.contains("alice") || $0 == "/Applications" || $0 == "/" || $0.contains("Fonts") || $0.contains("homebrew") || $0.hasSuffix("._resourceFork") }), "Dangerous BOM paths and AppleDouble files must be filtered: \(bomResolved)")

        // Root installLocation ("/") must still reject ".." traversal BOM entries!
        let rootBomResolved = PKGPathSafety.resolveAndFilterBOMPaths(
            entries: ["Library/MyPkg/../../Users/alice/Documents", "Library/Application Support/MyPkg/data.plist"],
            installLocation: "/"
        )
        assertTrue(!rootBomResolved.contains(where: { $0.contains("alice") }), "Root installLocation BOM must reject '..' traversal: \(rootBomResolved)")
        assertTrue(rootBomResolved.contains("/Library/Application Support/MyPkg/data.plist"), "Valid root-relative BOM entry must be kept")

        let receipts = PKGPathSafety.filterReceiptPaths([
            "/var/db/receipts/com.example.pkg.bom",
            "/var/db/receipts/com.example.pkg.plist",
            "/var/db/receipts/../evil.plist",
            "/tmp/evil.plist",
            "/var/db/receipts/script.sh"
        ])
        assertEqual(receipts, ["/var/db/receipts/com.example.pkg.bom", "/var/db/receipts/com.example.pkg.plist"], "Receipt filter must only accept .bom/.plist under receipt directories")

        // MARK: 6. Lipo Binary Safety & totalSizeOnDisk Symlink Guard
        // 6a. Java .class file (0xCAFEBABE + Java 17 major version 61)
        var javaClass = Data()
        appendBE32(&javaClass, 0xCAFEBABE)
        appendBE32(&javaClass, 0x0000003D) // minor=0, major=61
        javaClass.append(Data(repeating: 0x41, count: 256))
        let classURL = sandbox.appendingPathComponent("Main.class")
        try javaClass.write(to: classURL)
        assertTrue(!isExecutableBinary(classURL), "Java .class file must NOT be misclassified as Mach-O")
        assertTrue(!thinBinaryUsingMachO(executablePath: classURL.path), "thinBinaryUsingMachO must refuse Java .class file")
        assertEqual(try Data(contentsOf: classURL), javaClass, "Java .class file bytes must remain unmodified")

        // 6b. Malformed fat binary with UInt32 offset+size overflow must return false without crashing
        var badFat = Data()
        appendBE32(&badFat, 0xCAFEBABE)
        appendBE32(&badFat, 1)
        appendBE32(&badFat, 0x0100000C) // arm64
        appendBE32(&badFat, 0)          // subtype 0
        appendBE32(&badFat, 0xFFFF_FFF0)
        appendBE32(&badFat, 0x0000_0100) // overflows UInt32
        appendBE32(&badFat, 14)
        let badFatURL = sandbox.appendingPathComponent("corrupt_fat")
        try badFat.write(to: badFatURL)
        assertTrue(!thinBinaryUsingMachO(executablePath: badFatURL.path), "Overflowing fat slice must fail safely without crashing")
        assertEqual(try Data(contentsOf: badFatURL), badFat, "Overflowing fat binary must remain unmodified")

        // 6c. Valid synthetic Fat Mach-O with arm64e (subtype 2) listed BEFORE standard arm64 (subtype 0) + x86_64
        var arm64eSlice = Data()
        appendLE32(&arm64eSlice, 0xFEEDFACF) // MH_MAGIC_64
        appendLE32(&arm64eSlice, 0x0100000C)
        appendLE32(&arm64eSlice, 2) // arm64e
        arm64eSlice.append(Data(repeating: 0xEE, count: 64))

        var arm64Slice = Data()
        appendLE32(&arm64Slice, 0xFEEDFACF) // MH_MAGIC_64
        appendLE32(&arm64Slice, 0x0100000C)
        appendLE32(&arm64Slice, 0) // standard arm64
        arm64Slice.append(Data(repeating: 0xAA, count: 80))

        var x86Slice = Data()
        appendLE32(&x86Slice, 0xFEEDFACF) // MH_MAGIC_64
        appendLE32(&x86Slice, 0x01000007)
        appendLE32(&x86Slice, 3) // x86_64
        x86Slice.append(Data(repeating: 0x86, count: 96))

        let headerLen: UInt32 = 8 + 3 * 20
        var fatBinary = Data()
        appendBE32(&fatBinary, 0xCAFEBABE)
        appendBE32(&fatBinary, 3)
        // Entry 0: arm64e
        appendBE32(&fatBinary, 0x0100000C); appendBE32(&fatBinary, 2); appendBE32(&fatBinary, headerLen); appendBE32(&fatBinary, UInt32(arm64eSlice.count)); appendBE32(&fatBinary, 14)
        // Entry 1: standard arm64
        let arm64Offset = headerLen + UInt32(arm64eSlice.count)
        appendBE32(&fatBinary, 0x0100000C); appendBE32(&fatBinary, 0); appendBE32(&fatBinary, arm64Offset); appendBE32(&fatBinary, UInt32(arm64Slice.count)); appendBE32(&fatBinary, 14)
        // Entry 2: x86_64
        let x86Offset = arm64Offset + UInt32(arm64Slice.count)
        appendBE32(&fatBinary, 0x01000007); appendBE32(&fatBinary, 3); appendBE32(&fatBinary, x86Offset); appendBE32(&fatBinary, UInt32(x86Slice.count)); appendBE32(&fatBinary, 12)
        fatBinary.append(arm64eSlice)
        fatBinary.append(arm64Slice)
        fatBinary.append(x86Slice)

        // Symlinked binary must NOT be thinned through symlink
        let externalTarget = sandbox.appendingPathComponent("external_universal")
        try fatBinary.write(to: externalTarget)
        let symlinkBin = sandbox.appendingPathComponent("linked_universal")
        try fm.createSymbolicLink(at: symlinkBin, withDestinationURL: externalTarget)
        assertTrue(!thinBinaryUsingMachO(executablePath: symlinkBin.path), "Symlinked binary must NOT be thinned")
        assertEqual(try Data(contentsOf: externalTarget), fatBinary, "Symlink target binary must remain completely untouched")

        // Real regular universal binary MUST be thinned to standard host slice (not arm64e) and preserve 0755 permissions
        let regularBin = sandbox.appendingPathComponent("regular_universal")
        try fatBinary.write(to: regularBin)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: regularBin.path)
        assertTrue(thinBinaryUsingMachO(executablePath: regularBin.path), "Valid universal binary must thin successfully")
        let thinnedBytes = try Data(contentsOf: regularBin)
        #if arch(arm64)
        assertEqual(thinnedBytes, arm64Slice, "Must extract standard arm64 slice, not arm64e")
        #else
        assertEqual(thinnedBytes, x86Slice, "Must extract standard x86_64 slice")
        #endif
        let perms = (try fm.attributesOfItem(atPath: regularBin.path)[.posixPermissions] as? NSNumber)?.intValue
        assertEqual(perms, 0o755, "Atomic thinning must preserve POSIX permissions")

        // Thin binary endianness check in getArchitectureSliceSizes
        let thinSizes = try getArchitectureSliceSizes(from: regularBin.path)
        #if arch(arm64)
        assertEqual(thinSizes?.arm, UInt32(arm64Slice.count), "Thin arm64 binary must report accurate arm slice size")
        assertEqual(thinSizes?.intel, 0, "Thin arm64 binary must report 0 intel slice size")
        #else
        assertEqual(thinSizes?.intel, UInt32(x86Slice.count), "Thin x86_64 binary must report accurate intel slice size")
        #endif

        // totalSizeOnDisk must inspect symlink metadata directly (reporting exact link size > 0, never 0 or target dir's 64 KB)
        let bigDir = sandbox.appendingPathComponent("BigExternalDir", isDirectory: true)
        try fm.createDirectory(at: bigDir, withIntermediateDirectories: true)
        try Data(repeating: 0x5A, count: 65536).write(to: bigDir.appendingPathComponent("large.bin"))
        let dirLink = sandbox.appendingPathComponent("DirSymlink")
        try fm.createSymbolicLink(at: dirLink, withDestinationURL: bigDir)
        let linkSize = totalSizeOnDisk(for: dirLink)
        assertTrue(linkSize > 0 && linkSize < 1024, "totalSizeOnDisk must report symlink's own size without traversing target directory (got \(linkSize) bytes)")
        assertTrue(totalSizeOnDisk(for: danglingLink) > 0, "totalSizeOnDisk must report non-zero symlink size for dangling symlink")

        // MARK: 7. FolderSettingsSafety Validation
        let sysLink = sandbox.appendingPathComponent("SysLink")
        try fm.createSymbolicLink(at: sysLink, withDestinationURL: URL(fileURLWithPath: "/System"))
        for badFolder in ["/", "/System", "/System/Applications", "/Library", "~", fakeHome.path, "relative/dir", sysLink.path] {
            assertTrue(
                FolderSettingsSafety.validatedAppFolderPath(badFolder, homeDirectory: fakeHome.path) == nil,
                "Unsafe app folder must be rejected: '\(badFolder)'"
            )
        }
        assertEqual(
            FolderSettingsSafety.validatedAppFolderPath(customApps.path + "/", homeDirectory: fakeHome.path),
            customApps.path,
            "Valid custom app folder must normalize cleanly"
        )
        assertEqual(FolderSettingsSafety.sanitizeExclusionEntry("adobe"), "adobe", "Keyword exclusion must NOT become '/adobe'")
        assertTrue(FolderSettingsSafety.sanitizeExclusionEntry("   ") == nil, "Blank exclusion keyword must be rejected")
        let tildeExpanded = FolderSettingsSafety.sanitizeExclusionEntry("~/KeepMe")
        assertTrue(tildeExpanded != nil && !tildeExpanded!.hasPrefix("/~"), "Tilde exclusion must expand cleanly without '/~': \(tildeExpanded ?? "nil")")

        // MARK: 8. Implicit State Machines & Selection Safety
        let appA = URL(fileURLWithPath: "/Applications/AppA.app")
        let appB = URL(fileURLWithPath: "/Applications/AppB.app")
        let appC = URL(fileURLWithPath: "/Applications/AppC.app")

        var uninstallSM = UninstallStateMachine()
        assertTrue(!uninstallSM.beginDelete(for: appA), "Cannot begin delete from .idle")
        let scanA = uninstallSM.beginScan(for: appA)
        assertTrue(scanA != nil, "beginScan(AppA) from .idle must succeed")
        assertTrue(!uninstallSM.beginDelete(for: appA), "Cannot begin delete while .scanning")
        let scanB = uninstallSM.beginScan(for: appB)
        assertTrue(scanB != nil && scanB != scanA, "Switching to AppB must mint fresh scanID")
        // Stale completion for AppA MUST be rejected!
        assertTrue(!uninstallSM.completeScan(scanID: scanA!, appPath: appA), "Stale scan completion for AppA must be rejected")
        assertTrue(uninstallSM.completeScan(scanID: scanB!, appPath: appB), "Current scan completion for AppB must succeed")
        // Wrong app delete MUST be rejected!
        assertTrue(!uninstallSM.beginDelete(for: appA), "Delete for non-active AppA must be rejected")
        assertTrue(uninstallSM.beginDelete(for: appB), "Delete for ready AppB must succeed")
        // Re-entrant delete, scan, and reset MUST be blocked during delete!
        assertTrue(!uninstallSM.beginDelete(for: appB), "Re-entrant double delete must be blocked")
        assertTrue(uninstallSM.beginScan(for: appC) == nil, "Scan during active delete must be blocked")
        assertTrue(!uninstallSM.reset(), "Reset during active delete must be blocked")
        assertTrue(!uninstallSM.canSwitchAppOrPage, "canSwitchAppOrPage must be false while deleting")
        // Transition to brewCleaning stays locked until finishBrewCleanup
        assertTrue(uninstallSM.beginBrewCleanup(for: appB), "beginBrewCleanup from deleting must succeed")
        assertTrue(uninstallSM.beginScan(for: appC) == nil, "Scan during brewCleanup must be blocked")
        assertTrue(!uninstallSM.canSwitchAppOrPage, "canSwitchAppOrPage must be false during brewCleanup")
        assertTrue(uninstallSM.finishBrewCleanup(for: appB), "finishBrewCleanup must succeed")
        assertTrue(uninstallSM.canSwitchAppOrPage, "canSwitchAppOrPage must return true after brewCleanup")

        // Orphan state machine
        var orphanSM = OrphanStateMachine()
        assertTrue(!orphanSM.beginDelete(), "Cannot delete orphans before scan finishes")
        let o1 = orphanSM.beginScan()!
        let o2 = orphanSM.beginScan()!
        assertTrue(!orphanSM.completeScan(scanID: o1), "Stale orphan scan completion must be rejected")
        assertTrue(!orphanSM.beginDelete(), "Cannot delete orphans while scan is still active")
        assertTrue(orphanSM.completeScan(scanID: o2), "Active orphan scan completion must succeed")
        assertTrue(orphanSM.beginDelete(), "Delete from ready orphan state must succeed")
        assertTrue(!orphanSM.beginDelete(), "Double orphan delete must be blocked")
        assertTrue(orphanSM.beginScan() == nil, "Orphan rescan during active delete must be blocked")
        assertTrue(orphanSM.finishDelete(), "finishDelete must return to ready")

        // SelectionSafety: ZombieView Exclude/Link P0 bug + Search Filter Hidden Selection P1 bug
        let u1 = URL(fileURLWithPath: "/tmp/1")
        let u2 = URL(fileURLWithPath: "/tmp/2")
        let u3 = URL(fileURLWithPath: "/tmp/3")
        let u4 = URL(fileURLWithPath: "/tmp/4")
        var zombieList = [u1, u2, u3]
        var zombieSelected: Set<URL> = [u1, u2]
        SelectionSafety.removeItemFromListAndSelection(u1, files: &zombieList, selected: &zombieSelected)
        assertTrue(!zombieList.contains(u1) && !zombieSelected.contains(u1), "Excluding/linking checked orphan MUST remove it from both list and selection")
        assertEqual(zombieSelected, [u2], "Other checked orphans must stay selected")

        // Count-equality trap: 2 hidden items selected, 2 different items visible
        let hiddenSelected: Set<URL> = [u1, u2]
        let visibleOnly = [u3, u4]
        assertTrue(!SelectionSafety.areAllVisibleSelected(selected: hiddenSelected, visible: visibleOnly), "2 hidden selected != 2 visible items; must NOT report all selected")
        assertTrue(SelectionSafety.visibleSelectedItems(selected: hiddenSelected, visible: visibleOnly).isEmpty, "Hidden selected items must be excluded from visible deletion set")

        if failures > 0 {
            print("FAIL: \(failures) of \(checks) safety checks failed")
            exit(1)
        }
        print("PASS: \(checks) isolated safety, symlink, shell-quoting, helper-auth, PKG, Lipo, and state-machine checks")
    }
}
