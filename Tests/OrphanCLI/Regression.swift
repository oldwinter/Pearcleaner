// Modified in the maintenance fork to cover help dispatch and incomplete directory scans.
// Modified by oldwinter to exercise read-only JSON previews, including closed stderr.
import Foundation

let manager = FileManager.default
let bin = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
let root = bin.appendingPathComponent("fixture-\(UUID())")
let apps = root.appendingPathComponent("Applications")
let extra = root.appendingPathComponent("Extra")
let support = root.appendingPathComponent("Library/Application Support")
let direct = bin.appendingPathComponent("Pearcleaner")
let link = bin.appendingPathComponent("pear")
try manager.createSymbolicLink(at: link, withDestinationURL: direct)
let list = ["list-orphaned"]
let remove = ["remove-orphaned"]
let preview = remove + ["--dry-run"]
let jsonList = list + ["--json"]
let jsonPreview = preview + ["--json"]
let emptyHome = root.appendingPathComponent("Home")
var runs = 0

func check(_ ok: Bool, _ message: String) {
    if !ok {
        FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
        exit(1)
    }
}

func directory(_ path: URL) throws {
    try manager.createDirectory(at: path, withIntermediateDirectories: true)
}

func app(_ path: URL, id: String, name: String, flat: Bool = false) throws {
    let folder = flat ? path : path.appendingPathComponent("Contents")
    try directory(folder)
    let plist = ["CFBundleIdentifier": id, "CFBundleDisplayName": name]
    try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        .write(to: folder.appendingPathComponent("Info.plist"))
}

func snapshot() throws -> [String: Data] {
    var files: [String: Data] = [:]
    for path in try manager.subpathsOfDirectory(atPath: root.path) {
        let url = root.appendingPathComponent(path)
        if let target = try? manager.destinationOfSymbolicLink(atPath: url.path) {
            files[path] = Data(target.utf8)
        } else {
            files[path] = url.hasDirectoryPath ? Data() : try Data(contentsOf: url)
        }
    }
    return files
}

@discardableResult
func run(_ args: [String], via executable: URL = direct, settings: String = "gui",
         term: String? = nil, failure: String? = nil, diagnostic: String = "",
         closedStderrExit: Int32? = nil) throws -> String {
    let before = try snapshot()
    let process = Process()
    if closedStderrExit != nil {
        // Close fd 2 in the child. Redirecting to /dev/null would leave it valid.
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "exec \"$@\" 2>&-", "sh", executable.path] + args
    } else {
        process.executableURL = executable
        process.arguments = args
    }
    process.currentDirectoryURL = root
    process.environment = ["ORPHAN_FIXTURE": root.path, "SETTINGS": settings, "INVOKED_AS": executable.lastPathComponent,
                           "HOME": emptyHome.path, "CFFIXED_USER_HOME": emptyHome.path]
    if let term { process.environment?["TERM"] = term }
    process.standardInput = FileHandle.nullDevice
    let out = Pipe(), err = Pipe()
    process.standardOutput = out
    process.standardError = err
    try process.run()
    process.waitUntilExit()
    let output = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    let error = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    let context = "\(executable.lastPathComponent) \(args) TERM=\(term ?? "unset") status \(process.terminationStatus)\n\(output)\n\(error)"
    check(process.terminationReason == .exit, context)
    if let closedStderrExit {
        check(process.terminationStatus == closedStderrExit && error.isEmpty, context)
        if closedStderrExit != 0 { check(output.isEmpty, context) }
    } else if let failure {
        check(process.terminationStatus != 0 && output.isEmpty && error.contains(failure), context)
        if failure != "Usage:" { check(error.contains("Nothing removed."), context) }
    } else {
        check(process.terminationStatus == 0 && error == diagnostic, context)
    }
    if args != remove { check(!output.contains("MOCK TRASH"), context) }
    check(try snapshot() == before, "Fixture changed. " + context)
    runs += 1
    return output
}

try directory(emptyHome)
try directory(support)
let orphan = support.appendingPathComponent("Archive")
try directory(orphan)
try Data("test".utf8).write(to: orphan.appendingPathComponent("data"))
let orphanFile = support.appendingPathComponent("org.example.Gone.plist")
try Data("xyz".utf8).write(to: orphanFile)

// No GUI initialization or lookup of settings is allowed, even for root help.
for executable in [direct, link] {
    for term in [nil, "dumb", "xterm-256color"] {
        for command in [list, remove] {
            let flags = ["-h", "--help", "--help-hidden"]
            let cases = flags.flatMap { [[$0] + command, command + [$0]] } + [["help"] + command]
            for args in cases {
                let help = try run(args, via: executable, settings: "no-scan", term: term)
                check(help.contains("USAGE: pear") && help.contains(command[0]), "Missing help for \(args)")
                if args.first == command.first || args.first == "help" {
                    check(help.contains("--json"), "Missing JSON help for \(args)")
                }
                if args.first == remove.first { check(help.contains("--dry-run"), "Missing preview help") }
            }
        }
    }
}
print("PASS \(runs) help invocations without GUI or settings access")
for args in [["list", "list-orphaned"], ["uninstall", "remove-orphaned"], ["uninstall-all", "list-orphaned"],
             ["ask-password", "--message", "list-orphaned"]] {
    let result = try run(args, settings: "pass-through")
    check(result == "Normal launch path\n", "Intercepted unrelated command \(args)")
}
for args in [jsonList, jsonPreview, remove + ["--json"]] {
    let help = try run(args + ["--help"], settings: "no-scan")
    check(help.contains("USAGE: pear") && help.contains("--json"), help)
}
try run(remove + ["--json"], via: link, settings: "no-scan", failure: "--json requires --dry-run")
try run(remove + ["--json"], via: link, settings: "no-scan", closedStderrExit: 64)
for args in [jsonList + ["--json"], jsonPreview + ["--json"], jsonPreview + ["--dry-run"],
             jsonPreview + ["--"], jsonList + ["extra"], jsonList + ["--dry-run"],
             list + ["--json="], preview + ["--json="], remove + ["--json", "--dry-run="],
             remove + ["--json=false"], remove + ["--jsno"], remove + ["--json", "--dryrun"],
             remove + ["-AppleLanguages", "--json"], ["--json", "remove-orphaned"],
             ["remove-orphaned--json"], ["list-orphand", "--json"], ["--json"]] {
    try run(args, settings: "no-scan", failure: "Usage:")
}
for args in [list + ["--dry-run"], remove + ["--dryrun"], remove + ["--dry-run=false"],
             preview + ["--force"], preview + ["--yes"], preview + ["--dry-run"], remove + ["--"],
             remove + ["-AppleLanguages", "--dry-run"], remove + ["YES"], preview + ["extra"]] {
    try run(args, settings: "no-scan", failure: "Usage:")
}
print("PASS help, invalid and conflicting arguments")

func scanFailure(_ reason: String, settings: String = "gui") throws {
    for args in [list, preview, remove, jsonList, jsonPreview] {
        try run(args, via: link, settings: settings, failure: reason)
    }
}
try directory(extra)
try scanFailure("cannot scan")
try directory(apps)
try scanFailure("no installed applications")
try scanFailure("Invalid application folders", settings: "empty")
try scanFailure("Invalid application folders", settings: "invalid")
try app(apps.appendingPathComponent("Signal.app"), id: "org.example.Live", name: "Signal")
try manager.removeItem(at: extra)
try scanFailure("cannot scan") // A good default root cannot mask a missing configured one.
try Data("file".utf8).write(to: extra)
try scanFailure("cannot scan")
try manager.removeItem(at: extra)
let broken = extra.appendingPathComponent("Nested/Unknown.app")
try directory(broken)
try scanFailure("cannot read a bundle identifier")
try app(broken, id: "  ", name: "Unknown")
try scanFailure("cannot read a bundle identifier")
try manager.removeItem(at: broken)
let userApps = root.appendingPathComponent("User/Applications")
try directory(userApps.deletingLastPathComponent())
try manager.createSymbolicLink(at: userApps, withDestinationURL: root.appendingPathComponent("Missing"))
try scanFailure("Incomplete application inventory")
try manager.removeItem(at: userApps)
try manager.createSymbolicLink(at: userApps, withDestinationURL: userApps)
try scanFailure("Incomplete application inventory")
try manager.removeItem(at: userApps)
let external = root.appendingPathComponent("External")
try directory(external)
let externalLink = extra.appendingPathComponent("Linked")
try manager.createSymbolicLink(at: externalLink, withDestinationURL: external)
try scanFailure("unresolved application folder link")
try manager.removeItem(at: externalLink)
try manager.createSymbolicLink(at: externalLink, withDestinationURL: externalLink)
try scanFailure("broken or cyclic link")
try manager.removeItem(at: externalLink)
try manager.createSymbolicLink(at: externalLink, withDestinationURL: apps)
print("PASS missing, empty, failed and partial inventories in text and JSON modes")

// Base.app stops normal traversal. Its internal Applications directory is
// covered only once the user explicitly adds it as another root.
let base = apps.appendingPathComponent("Base.app")
let tools = base.appendingPathComponent("Contents/Applications")
let nestedID = "com.example.NestedTool"
try app(base, id: "com.example.Base", name: "Base")
try app(tools.appendingPathComponent("NestedTool.app"), id: nestedID, name: "NestedTool")
try directory(support.appendingPathComponent(nestedID))
try manager.createSymbolicLink(at: apps.appendingPathComponent("BaseTools"), withDestinationURL: tools)
try scanFailure("unresolved application folder link")
try manager.createSymbolicLink(at: userApps, withDestinationURL: tools)
let configured = root.appendingPathComponent("Configured")
try manager.moveItem(at: extra, to: configured)
try manager.createSymbolicLink(at: extra, withDestinationURL: configured)

// An ordinary file in place of a search directory forces enumeration to
// fail after finding candidates, without changing filesystem permissions.
let unreadable = root.appendingPathComponent("Optional")
try Data("not a directory".utf8).write(to: unreadable)
try scanFailure("Cannot scan orphan location \(unreadable.path)")
for args in [jsonList, jsonPreview] {
    try run(args, settings: "noisy", closedStderrExit: 1)
}
try manager.removeItem(at: unreadable)
try directory(unreadable)
try scanFailure("Cannot scan orphan location \(unreadable.path)", settings: "denied")
try manager.removeItem(at: unreadable)
print("PASS linked roots, unvisited nested app directories and candidate scan errors")

try app(extra.appendingPathComponent("Nested/Studio.app"), id: "com.fixture.studio-id", name: "Design Room")
try app(apps.appendingPathComponent("Arc.app"), id: "a.b", name: "Arc")
try app(userApps.appendingPathComponent("UserOnly.app"), id: "org.example.personal", name: "UserOnly")
try app(external.appendingPathComponent("Original.app"), id: "com.fixture.linked", name: "Linked App")
try manager.createSymbolicLink(at: apps.appendingPathComponent("Shortcut.app"),
                               withDestinationURL: external.appendingPathComponent("Original.app"))
try app(apps.appendingPathComponent("Outer.app/Wrapper/Inner.app"), id: "com.fixture.Wrapped", name: "Inside", flat: true)
for name in ["Signal", "org.example.Live", "ORG.EXAMPLE.LIVE.plist", "org.example.Live.savedState",
             "org.example.Live.privhelper", "com.fixture.studio-id", "Design Room", "Studio",
             "Arc", "a.b.plist", "Outer", "Inner", "com.fixture.Wrapped", "group.shared.fixture",
             "org.example.personal", "Original", "Shortcut", "com.fixture.linked",
             "Excluded", "Contains-KeepMe", "com.apple.ignore"] {
    try directory(support.appendingPathComponent(name))
}
let defaultsOnly = try run(list, settings: "missing")
check(defaultsOnly.contains("Excluded") && !defaultsOnly.contains("Signal"), defaultsOnly)
for executable in [direct, link] {
    let paths = [orphan.path, orphanFile.path]
    let listing = try run(list, via: executable, term: "dumb")
    check(listing == paths.joined(separator: "\n") + "\n\nFound 2 orphaned files.\n\n", listing)
    let dry = try run(preview, via: executable)
    check(dry.contains("Dry run:") && dry.contains("4 bytes\t\(paths[0])\n3 bytes\t\(paths[1])\n")
          && dry.contains("Total: 2 items, approximately 7 bytes. Nothing removed."), dry)
    let actual = try run(remove, via: executable)
    check(actual.components(separatedBy: "\n").filter { $0.hasPrefix("MOCK TRASH") }
        == paths.map { "MOCK TRASH\t" + $0 }, actual)
}
print("PASS direct and symlink invocation, GUI exclusions, installed IDs, names, helpers, wrapped apps, previews and mock removal")

// Parse all of stdout independently of the production encoder, including paths
// that cannot be represented unambiguously as one line of text per candidate.
func checkJSON(_ items: [(URL, Int)], total: Int) throws {
    let expected: [String: Any] = [
        "schemaVersion": 1, "candidateCount": items.count, "estimatedBytes": total,
        "candidates": items.map { ["path": $0.0.path, "bytes": $0.1] as [String: Any] }
    ]
    let output = try run(jsonList)
    let noisy = try run(jsonPreview, settings: "noisy", diagnostic: "Fixture diagnostic\n")
    check(noisy.utf8.elementsEqual(output.utf8), "Scan diagnostics corrupted stdout")
    for args in [jsonList, jsonPreview] {
        let closed = try run(args, via: link, settings: "noisy", closedStderrExit: 0)
        check(closed.utf8.elementsEqual(output.utf8), "Closed stderr changed JSON for \(args)")
    }
    let report = try JSONSerialization.jsonObject(with: Data(output.utf8))
    check(try JSONSerialization.data(withJSONObject: report, options: .sortedKeys) ==
          JSONSerialization.data(withJSONObject: expected, options: .sortedKeys), output)
    for args in [jsonList, jsonPreview, remove + ["--json", "--dry-run"]] {
        check(try run(args, via: link, term: "dumb").utf8.elementsEqual(output.utf8), "Unstable output for \(args)")
    }
}

let special = support.appendingPathComponent("中文 \"quoted\"\\path\nnext.plist")
try Data("hello".utf8).write(to: special)
let unavailable = support.appendingPathComponent("MissingTarget")
try manager.createSymbolicLink(at: unavailable, withDestinationURL: root.appendingPathComponent("Absent"))
try checkJSON([(orphan, 4), (unavailable, 0), (orphanFile, 3), (special, 5)], total: 12)
print("PASS sorted JSON, escaped paths, unavailable size and identical previews with open or closed stderr")
try manager.removeItem(at: special)
try manager.removeItem(at: unavailable)
try manager.removeItem(at: orphan)
try manager.removeItem(at: orphanFile)
try checkJSON([], total: 0)
check(try run(preview).contains("Total: 0 items"), "Empty preview")
check(try run(remove).contains("No orphaned files found"), "Empty scan called trash")
print("PASS zero candidates and no mutation across \(runs) CLI invocations")
