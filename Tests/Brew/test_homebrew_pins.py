"""Added in this fork. Run with /usr/bin/python3 -I Tests/Brew/test_homebrew_pins.py on macOS."""
# Modified by oldwinter to include the formula scan's version dependencies.
# Modified by oldwinter to exercise the app update queue and native zap arguments offline.
# Modified by oldwinter to replay cached visits and unhide through the original entry points.
# Modified by oldwinter to exercise queue ownership, button conditions and a stopped version probe.
# Modified by oldwinter to drive the full scan and suspend a Store download during a mixed batch.
# Modified by oldwinter to exercise the real dispatch branches against offline installer callbacks.

# Modified by oldwinter to cover the in-memory inventory mutation after Browse updates.
# Modified by oldwinter to exercise Browse row values and button conditions without creating a view.
# Modified by oldwinter to replay receipt prompts and package detail callbacks without a window.
# Modified by oldwinter to isolate the uninstall and recovery interleavings.
import os
from pathlib import Path
import signal
import subprocess
import tempfile

tests = Path(__file__).resolve().parent
logic = tests.parents[1] / "Pearcleaner/Logic"
brew = logic / "Brew"


def section(source, begin, end):
    start = source.index(begin)
    return source[start:source.index(end, start)]


def receipt_hint(row):
    # Earlier rows have no receipt explanation.
    if 'Text("Installation unverified. Refresh in Browse.")' not in row:
        return "    var receiptHint: Bool { false }\n"
    return section(row, "    private var receiptHint:", "\n    }\n").replace("private var", "var") + "\n    }\n"


def package_details(view):
    tap = (logic.parent / "Views/Brew/TapManagementSection.swift").read_text().split("struct TapPackageRowView:", 1)[1]
    drawer = section(view, "struct PackageDetailsDrawer:", "// MARK: - Formula Details View")
    # Use the actual callbacks and requests. Replace SwiftUI storage and the two
    # network responses with ordinary properties and suspended integer results.
    state = section(drawer, "    @State private var analytics:", "    var body: some View")
    state = state.replace("@State ", "").replace("HomebrewAnalytics?", "Int?").replace("PackageDetailsType?", "Int?")
    appear = section(drawer, "        .onAppear {\n", "\n        }").split("\n", 1)[1]
    change = ""
    if ".onChange(of: target)" in drawer:
        change = section(drawer, "        .onChange(of: target) { current in\n", "\n        }").split("\n", 1)[1]
        change = "        let current = target\n" + change
    loads = drawer[drawer.index("    private func loadFullPackageInfoIfNeeded()"):]
    return (
        "@MainActor struct TapRow {\n    let brewManager: HomebrewManager, tapName: String, packageName: String, isCask: Bool\n"
        + "    var isInstalling = false, isUninstalling = false\n"
        + section(tap, "    private var fullPackageName:", "    @State private var pendingUninstall:")
        + section(tap, "    private var packageID:", "    private var isAlreadyInstalled:")
        + "    private var isAlreadyInstalled: Bool { brewManager.installedPackage(for: packageID) != nil }\n"
        + receipt_hint(tap) + "    var disabled: Bool { "
        + section(tap, ".disabled(brewManager.upgrades.isBusy(packageID)", ")\n")[len(".disabled("):] + " }\n}\n"
        + "@MainActor final class DrawerProbe {\n    let brewManager: HomebrewManager, package: HomebrewSearchResult\n"
        + "    init(_ manager: HomebrewManager, _ package: HomebrewSearchResult) { brewManager = manager; self.package = package }\n"
        + "    var isCask: Bool { package.isCask }\n    var closes = 0\n    func onClose() { closes += 1 }\n"
        + state + "    var warning: Bool { unverifiedInstallation }\n"
        + "    var responses: [Int?] { [packageDetails, analytics] }\n"
        + "    func appear() {\n" + appear + "\n    }\n    func changed() {\n" + change + "\n    }\n"
        + loads.replace("Task {", "Task { [self] in")
    )


def browse_row(view):
    row = view[view.index("struct SearchResultRowView:"):]
    version = section(row, "// Show version if available", "if isAlreadyInstalled {")
    version = section(version, "if let version = ", " {").split(" = ", 1)[1]
    def disabled(after):
        return section(row[row.index(after):], ".disabled(", ")\n")[len(".disabled("):]
    return (
        "@MainActor struct BrowseRow {\n    let brewManager: HomebrewManager, result: HomebrewSearchResult\n"
        + "    var isInstalling = false\n"
        + receipt_hint(row)
        + section(row, "    private var installedPackage:", "    private var appIcon:")
        + section(row, "    private var displayedName:", "    private func getPackageSize()")
        + "    var version: String? { " + version + " }\n"
        + "    var pinDisabled: Bool {\n        let canPin = brewManager.pinSupport.allows(result.id)\n"
        + "        return " + disabled("let canPin = ") + "\n    }\n"
        + "    var actionsDisabled: Bool { " + disabled("// Install/Uninstall/Update action buttons") + " }\n"
        + "    private func showPackageError(_ error: Error) {}\n"
        + section(row, "    private func performUpdate(", "        Task { @MainActor in") + "    }\n"
        + "    func confirm(_ selection: InstalledPackage) { performUpdate(selection) }\n}\n"
        + "@MainActor func visitBrowse(_ brewManager: HomebrewManager) async {\n"
        + section(view, "                    if !brewManager.hasLoadedInstalledPackages", "                }\n\n                // Debounce")
        + "}\n"
    )


def updater_sources():
    # Keep the app model, checker, categorization, badge and both queues. Omit
    # preferences, network services and the unrelated store/Sparkle installers.
    updater = logic / "AppsUpdater"
    model = (updater / "Models.swift").read_text()
    manager = (updater / "UpdateManager.swift").read_text()
    view = (logic.parent / "Views/AppsUpdaterView/AppsUpdaterView.swift").read_text()
    browse = (logic.parent / "Views/Brew/SearchInstallSection.swift").read_text()
    replace_app = section(browse, "    // Replace existing entry in sortedApps array", "        invalidateCaskLookupCache()")
    detail = (logic.parent / "Views/AppsUpdaterView/UpdateDetailView.swift").read_text()
    toolbar = section(view, ".help(updateManager.isUpdatingAll", "                if updateManager.isScanning")
    primary = section(detail, "// Apps with updates: Update (primary)", "                action: {")
    app = (logic / "AppState.swift").read_text()
    removal = (brew / "HomebrewUninstaller.swift").read_text()
    files = (logic.parent / "Views/FilesView/FilesView.swift").read_text()
    # Drive the actual confirmation and cleanup callbacks. The fixture replaces
    # process termination, unlocking, Trash and navigation with local probes.
    action = section(files, "    private func handleUninstallAction()", "    // Helper function to process remaining apps")
    action = action.replace("Task {", "self.task = Task {", 1)
    review = ""
    if "reviewedTarget" in files:
        review = "    var reviewedTarget: HomebrewController.FileTarget?\n" + section(files, "    private func reviewTarget()", "    // Function to handle the uninstall action")
    if "private var fileReview: FileReview" in files:
        review += "    let filter = FileReviewFilter()\n    var sortedFiles: [URL] { Array(selectedItems) }\n"
        review += section(files, "    private var fileReview: FileReview", "    var body: some View")
    if ".onReceive(reviewChanges)" in files:
        review += "    var observation: AnyCancellable?\n    func observeReview() { observation = reviewChanges.sink { [weak self] app in self?.reviewTarget(for: app) } }\n"
    else:
        # The original id-only SwiftUI hook sees no change within one render pass.
        review += "    func observeReview() {}\n"
    # Include the public zap argument and follow-up cleanup, excluding only
    # the disabled manual backend. The command and cleanup run on the fixture.
    native = section(removal, "    func uninstallPackage(name:", "            } else {\n                // Use manual uninstall method")
    native += "            }\n" + section(removal, '            UpdaterDebugLogger.shared.log(.homebrew, "✓ Uninstalled', "    // MARK: - Brew Command Method")
    return (
        section(app, "struct AppInfo:", "    var totalSize:") + "}\n"
        + section(model, "enum UpdateSource:", "// Conform to FuzzySearchable")
        + browse_row(browse) + package_details(browse)
        + "@MainActor final class FilesDriver: FileCallbacks {\n    typealias AppState = FileCallbacks\n" + review
        + "    func review() { " + ("reviewTarget()" if review else "") + " }\n"
        + "    func click() { handleUninstallAction() }\n"
        + action.replace("onOk: {", "onOk: { [self] in").replace("HomebrewUninstaller.shared", "NativeRemoval.shared") + "}\n"
        + "struct NativeRemoval {\n    static let shared = NativeRemoval()\n"
        + "    private let useBrewUninstallZap = true\n" + native
        + '    func zap(_ id: HomebrewPackageID) async throws { try await uninstallViaBrewCommand(name: id.fullName, cask: true) }\n'
        + '    func filesZap(_ selected: HomebrewInstallation) async throws { try await uninstallViaBrewCommand(name: selected.id.fullName, cask: true, selected: selected) }\n'
        + section(removal, "    private func uninstallViaBrewCommand", "    // MARK: - INSTALL_RECEIPT")
        + "}\n"
        + "@MainActor final class UpdateManager: UpdaterFixture {\n"
        + section(manager, "    // Batch update tracking", "    // Consolidated settings")
        + "    private var updateManager: UpdateManager { self }\n"
        + "    func toolbarDisabled() -> Bool { "
        + section(toolbar, ".disabled(", ")\n")[len(".disabled("):] + " }\n"
        + "    func detailDisabled(_ app: UpdateableApp) -> Bool { "
        + section(primary, "isDisabled: ", ",\n")[len("isDisabled: "):] + " }\n"
        + "    func observePins() {\n"
        + section(manager, "        NotificationCenter.default.addObserver(\n            self, selector: #selector(homebrewPinsChanged)", "    }\n")
        + "    }\n"
        + section(manager, "    func scanIfNeeded(", "    var hasUpdates:")
        + "    func publish(_ source: UpdateSource, _ apps: [UpdateableApp]) async { await processSourceResults(source: source, apps: apps) }\n"
        + section(manager, "    var totalUpdateCount:", "    /// Computed property for easy access")
        + section(manager, "    private func isSelfUpdate(", "    /// Toggle selection state")
        + section(manager, "    func scanForUpdates(", "    /// Cancel the current scan")
        + section(manager, "    func removePreReleaseApps(", "    func updateAll(source:")
            .replace("try await AppStoreUpdater.shared.updateApp(", "try await AppStoreUpdater(self).updateApp(")
            .replace("UpdateQueue.shared.addOperation(operation)", "UpdateQueue.shared.addOperation(operation, self)")
        + section(manager, "    func updateAll(source:", "    /// Update the status and progress")
        + section(manager, "    private func updateStatus(", "    /// Refresh all apps after an update")
        + "}\n"
        + "func replaceCaskApp(_ newAppInfo: AppInfo) async {\n" + replace_app + "    }\n}\n"
        + "@MainActor func visitUpdater(_ updateManager: UpdateManager) async {\n"
        + section(view, "        .task {\n", "        }\n        .onDisappear").split("\n", 1)[1]
        + "}\n"
    )


def sources():
    # Keep the real scan, command runner and manager. Omit unrelated services and networking.
    source = (brew / "HomebrewController.swift").read_text()
    controller = (
        "import Foundation\nimport Combine\nimport os\n"
        + section(source, "enum HomebrewError:", "// MARK: - OS Version Helpers")
        + section(source, "func parseDependencyConflict", "func parseAppAlreadyExists")
        + section(source, "\nstruct PkgVersion", "class HomebrewController:")
        + section(source, "class HomebrewController:", "    /// Load minimal package metadata")
        + section(source, "    /// Extract name, displayName", "    // MARK: - Search")
        + section(source, "    func checkPackageTarget", "    func installPackage")
        + section(source, "    private func requireUnpinned", "    func upgradeAllPackages")
        + section(source, "    func getBrewVersion()", "    func getLatestBrewVersionFromGitHub()")
        + section(source, "    func updateBrew()", "    func runDoctor()")
        # Feed the real Core comparison a synthetic API result after the network stage.
        + "    func compareCore(_ packages: [InstalledPackage], latestVersions: [HomebrewPackageID: (String, String?)], "
          "onCurrent: ((HomebrewPackageID) -> Void)?) async -> (outdated: [HomebrewOutdatedPackage], apiFailed: [InstalledPackage]) {\n"
        + section(source, "        // Track packages that failed API lookup", "    /// Check tap packages by reading")
        + "}\n"
    )
    for prefix in ("/opt/homebrew", "/usr/local"):
        controller = controller.replace(f'"{prefix}/bin/brew"', 'home + "/fake"').replace(f'"{prefix}"', "home")
    if "/bin/brew" in controller or controller.count('home + "/fake"') != 2:
        raise ValueError("Unexpected Brew path")
    manager = (brew / "HomebrewManager.swift").read_text()
    return (controller + section(manager, "enum InstalledCategory", "    func refreshAll()")
            + section(manager, "    func loadInstalledPackages()", "    func loadTaps()")
            + section(manager, "    private var versionRead", "    func checkForUpdate(")
            + manager[manager.index("    func loadAvailablePackages("):]
            + updater_sources())


with tempfile.TemporaryDirectory(prefix="brew-pins-", dir="/tmp") as directory:
    work = Path(directory)
    home = work / "prefix"
    home.mkdir()
    binary = work / "check"
    (work / "Sources.swift").write_text(sources())
    env = dict(HOME=directory, TMPDIR=directory, CFFIXED_USER_HOME=directory, PATH="/usr/bin:/bin")
    review = logic.parent / "Views/FilesView/FileReview.swift"
    args = ["/usr/bin/swiftc", "-j", "1", "-swift-version", "5", "-enable-bare-slash-regex",
            "-target", f"{os.uname().machine}-apple-macosx13.0", "-whole-module-optimization",
            "Sources.swift", *([review] if review.exists() else []),
            logic / "AppsUpdater/UpdateQueue.swift", logic / "AppsUpdater/SparkleUpdateOperation.swift",
            logic / "ProcessEnv.swift", logic / "AppsUpdater/VersionComparison.swift",
            logic / "AppsUpdater/HomebrewUpdateChecker.swift",
            brew / "HomebrewPackage.swift",
            brew / "HomebrewTap.swift", tests / "HomebrewPinTests.swift", tests / "HomebrewOwnershipTests.swift", "-o", binary]
    with subprocess.Popen(args, cwd=work, env=env, start_new_session=True) as build:
        try:
            if build.wait(timeout=90):
                raise SystemExit("Compilation failed")
        except subprocess.TimeoutExpired:
            build.send_signal(signal.SIGINT)
            raise
    (home / "fake").symlink_to(binary)
    env = dict(HOME=str(home), TMPDIR=str(home), CFFIXED_USER_HOME=str(home), PATH=str(home), SHELL=str(binary))
    subprocess.run([binary], cwd=home, env=env, check=True, timeout=20)
    failures = []
    for suite in ("ownership", "adoption", "receipts", "files", "queue", "edges", "browse", "recovery"):
        prefix = work / suite
        prefix.mkdir()
        (prefix / "fake").symlink_to(binary)
        env = dict(HOME=str(prefix), TMPDIR=str(prefix), CFFIXED_USER_HOME=str(prefix), PATH=str(prefix), SHELL=str(binary))
        result = subprocess.run([binary], cwd=prefix, env=env, timeout=20)
        if result.returncode:
            failures.append((suite, result.returncode))
    if failures:
        raise SystemExit(f"Failed suites: {failures}")
