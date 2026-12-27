// Maintenance fork regression tests for the real CLI with synthetic roots.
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
         failure: String? = nil) throws -> String {
    let before = try snapshot()
    let process = Process()
    process.executableURL = executable
    process.arguments = args
    process.environment = ["ORPHAN_FIXTURE": root.path, "SETTINGS": settings, "INVOKED_AS": executable.lastPathComponent]
    if executable == direct { process.environment?["TERM"] = "dumb" }
    process.standardInput = FileHandle.nullDevice
    let out = Pipe(), err = Pipe()
    process.standardOutput = out
    process.standardError = err
    try process.run()
    process.waitUntilExit()
    let output = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    let error = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    let context = "\(args) status \(process.terminationStatus)\n\(output)\n\(error)"
    check(process.terminationReason == .exit, context)
    if let failure {
        check(process.terminationStatus != 0 && output.isEmpty && error.contains(failure), context)
    } else {
        check(process.terminationStatus == 0 && error.isEmpty, context)
    }
    if args != remove { check(!output.contains("MOCK TRASH"), context) }
    check(try snapshot() == before, "Fixture changed. " + context)
    runs += 1
    return output
}

try directory(support)
let orphan = support.appendingPathComponent("Archive")
try directory(orphan)
try Data("test".utf8).write(to: orphan.appendingPathComponent("data"))
let orphanFile = support.appendingPathComponent("org.example.Gone.plist")
try Data("xyz".utf8).write(to: orphanFile)

// Validate parsing before even a missing inventory can be read.
check(try run(remove + ["--help"]).contains("--dry-run"), "Missing preview help")
for args in [list + ["--dry-run"], remove + ["--dryrun"], remove + ["--dry-run=false"],
             preview + ["--force"], preview + ["--yes"], preview + ["--dry-run"], remove + ["--"],
             remove + ["-AppleLanguages", "--dry-run"], remove + ["YES"], preview + ["extra"]] {
    try run(args, failure: "Usage:")
}
print("PASS help, invalid and conflicting arguments")

func inventoryFailure(_ reason: String, settings: String = "gui") throws {
    for args in [list, preview, remove] { try run(args, via: link, settings: settings, failure: reason) }
}
try directory(extra)
try inventoryFailure("cannot scan")
try directory(apps)
try inventoryFailure("no installed applications")
try inventoryFailure("Invalid application folders", settings: "empty")
try inventoryFailure("Invalid application folders", settings: "invalid")
try app(apps.appendingPathComponent("Signal.app"), id: "org.example.Live", name: "Signal")
try manager.removeItem(at: extra)
try inventoryFailure("cannot scan") // A good default root cannot mask a missing configured one.
try Data("file".utf8).write(to: extra)
try inventoryFailure("cannot scan")
try manager.removeItem(at: extra)
let broken = extra.appendingPathComponent("Nested/Unknown.app")
try directory(broken)
try inventoryFailure("cannot read a bundle identifier")
try app(broken, id: "  ", name: "Unknown")
try inventoryFailure("cannot read a bundle identifier")
try manager.removeItem(at: broken)
let userApps = root.appendingPathComponent("User/Applications")
try directory(userApps.deletingLastPathComponent())
try manager.createSymbolicLink(at: userApps, withDestinationURL: root.appendingPathComponent("Missing"))
try inventoryFailure("Incomplete application inventory")
try manager.removeItem(at: userApps)
let external = root.appendingPathComponent("External")
try directory(external)
let externalLink = extra.appendingPathComponent("Linked")
try manager.createSymbolicLink(at: externalLink, withDestinationURL: external)
try inventoryFailure("unresolved application folder link")
try manager.removeItem(at: externalLink)
try manager.createSymbolicLink(at: externalLink, withDestinationURL: apps)
print("PASS missing, empty, failed and partial inventories in all three modes")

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
    let listing = try run(list, via: executable)
    check(listing == paths.joined(separator: "\n") + "\n\nFound 2 orphaned files.\n\n", listing)
    let dry = try run(preview, via: executable)
    check(dry.contains("Dry run:") && dry.contains("4 bytes\t\(paths[0])\n3 bytes\t\(paths[1])\n")
          && dry.contains("Total: 2 items, approximately 7 bytes. Nothing removed."), dry)
    let actual = try run(remove, via: executable)
    check(actual.components(separatedBy: "\n").filter { $0.hasPrefix("MOCK TRASH") }
        == paths.map { "MOCK TRASH\t" + $0 }, actual)
}
print("PASS direct and symlink invocation, GUI exclusions, installed IDs, names, helpers, wrapped apps, previews and mock removal")
try manager.removeItem(at: orphan)
try manager.removeItem(at: orphanFile)
check(try run(preview).contains("Total: 0 items"), "Empty preview")
check(try run(remove).contains("No orphaned files found"), "Empty scan called trash")
print("PASS zero candidates and no mutation across \(runs) CLI invocations")
