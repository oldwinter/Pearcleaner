// Added by oldwinter for the maintenance fork. Use Tests/AppsUpdater/run.sh.
import Foundation

struct FixtureController {
    let brewPrefix: String
    let logger = FixtureLogger()
}

struct FixtureLogger {
    enum Source { case homebrew }
    func log(_ source: Source, _ text: String) {}
}

struct GlobalConsoleManager {
    static let shared = Self()
    func appendOutput(_ text: String, source: String) {}
}

enum CurrentPage {
    case homebrew
    var title: String { "" }
}

struct AppState {
    static let shared = Self()
    let sortedApps: [(cask: String?, appVersion: String, appBuildNumber: String?)] = []
}

func getCurrentOSCodename() -> String { "ventura" }

// The production API path builds the full version from stable + revision.
struct URLSession {
    static let shared = Self()
    func data(for request: URLRequest) async throws -> (Data, Void) {
        let path = request.url!.path
        let body: String
        switch path {
        case "/api/formula/ca-certificates.json":
            body = #"{"versions":{"stable":"2024-02-29"},"revision":2}"#
        case "/api/formula/openssh.json":
            body = #"{"versions":{"stable":"10.0p10"},"revision":1}"#
        case "/api/cask/openssh.json":
            body = #"{"version":"10.0p10"}"#
        case "/api/formula/pearcleaner.json":
            body = #"{"versions":{"stable":"99"}}"#
        default: fatalError("Unexpected request \(path)")
        }
        return (Data(body.utf8), ())
    }
}

@main
struct FormulaChecks {
    static func main() async throws {
        alarm(10)
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let controller = FixtureController(brewPrefix: root.path)
        var failures = 0
        func check(_ ok: Bool, _ message: String) {
            if !ok { print("FAIL \(message)"); failures += 1 }
        }

        func package(_ name: String, _ version: String, cask: Bool = false,
                     tap: String? = nil, path: String? = nil) -> InstalledPackage {
            InstalledPackage(name: name, displayName: nil, description: nil, version: version,
                             isCask: cask, isPinned: false, tap: tap, tapRbPath: path, installedOnRequest: true)
        }

        let tapFile = root.appendingPathComponent("openssh.rb")
        try "version \"9.9p2\"\nrevision 3\n".write(to: tapFile, atomically: true, encoding: .utf8)
        let tapped = package("openssh", "9.9p2_2", tap: "example/tap", path: tapFile.path)
        let tapCask = package("openssh", "9.9p1", cask: true, tap: "example/tap", path: tapFile.path)
        let ssh = package("openssh", "10.0p9_4")
        let certs = package("ca-certificates", "2023-12-31_5")
        let cask = package("openssh", "10.0p9", cask: true)
        let results = await controller.getOutdatedPackagesHybrid(
            formulae: [certs, ssh, tapped, package("pearcleaner", "1")], casks: [cask, tapCask])
        let byID = HomebrewOutdatedPackage.versionsByID(results)
        for (pkg, version) in [(certs, "2024-02-29_2"), (ssh, "10.0p10_1"), (tapped, "9.9p2_3")] {
            check(byID[pkg.id] == OutdatedVersionInfo(installed: pkg.version!, available: version),
                  "missing or wrong update for \(pkg.id.fullName) → \(version)")
        }
        check(byID[cask.id] == nil && byID[tapCask.id] == nil, "treated a cask as a formula")
        check(!results.contains { $0.id.name == "pearcleaner" }, "self-update")

        let pins = root.appendingPathComponent("var/homebrew/pinned")
        try FileManager.default.createDirectory(at: pins, withIntermediateDirectories: true)
        for (name, versions) in [("openssh", ["9.9p2", "10.0p9", "10.0p10_1"]),
                                 ("ca-certificates", ["2024-02-29_9", "2024-02-29_10"])] {
            for version in versions {
                try FileManager.default.createDirectory(at: root.appendingPathComponent("Cellar/\(name)/\(version)"),
                                                        withIntermediateDirectories: true)
            }
            if name == "openssh", let latest = versions.last {
                try FileManager.default.createSymbolicLink(at: pins.appendingPathComponent(name),
                    withDestinationURL: root.appendingPathComponent("Cellar/\(name)/\(latest)"))
            }
            let scanned = await controller.getFormulaNameDescVersionPin(name: name)
            check(scanned?.3 == versions.last, "wrong installed \(name) version: \(scanned?.3 ?? "none")")
            check(scanned?.4 == (name == "openssh"), "lost pin state for \(name)")
            let updates = await controller.getOutdatedPackagesHybrid(
                formulae: [package(name, scanned!.3)], casks: [])
            check(updates.isEmpty, "already installed or older update for \(name)")
        }

        for (old, new) in [("2024-02-29", "2024-03-01"), ("2025-01-01_9", "2025-01-01_10"),
                           ("9.9p20_9", "10.0p1"), ("10.1p2", "10.1p10"), ("10.1p2", "10.1p2_1"),
                           ("2.0_3", "2.0_4"), ("1.9_8", "1.10"), ("2.0-rc1", "2.0")] {
            check(PkgVersion(new) > PkgVersion(old), "\(old) → \(new)")
            check(!(PkgVersion(old) > PkgVersion(new)), "downgrade \(new) → \(old)")
            check(!(PkgVersion(old) > PkgVersion(old)), "same \(old)")
        }
        for bad in ["Unknown", "HEAD", "latest", "", "1-unknown", "2023-02-29", "2024-04-31",
                    "2024-00-01", "2024-12-00", "2024-1-1", "10.0p", "10.0p1beta", "10.0p1_2_3"] {
            check(!(PkgVersion(bad + "_2") > PkgVersion(bad)), "unknown revision base \(bad)")
        }
        for (a, b) in [("2024-02-29", "2024.03.01"), ("10.1p1", "11"), ("10.1p1", "10.1p01"),
                       ("10.1p1", "Unknown"), ("2024-02-29", "2025-02-29")] {
            check(!(PkgVersion(a) > PkgVersion(b)) && !(PkgVersion(b) > PkgVersion(a)), "ambiguous \(a) / \(b)")
        }
        for raw in ["2024-02-29", "10.1p1"] {
            check(Version(versionNumber: raw, buildNumber: "42").isEmpty, "generic version accepted \(raw)")
        }
        guard failures == 0 else { exit(1) }
        print("PASS formula update, tap identity and installed version checks")
    }
}
