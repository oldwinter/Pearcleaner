// Modified in this fork: exercise overlapping single and batch upgrades.
// Run from the repository root. No Homebrew installation or network needed.
// tmp=$(mktemp -d) && swiftc Pearcleaner/Logic/Brew/HomebrewPackage.swift Tests/Brew/HomebrewPackageTests.swift -o "$tmp/check" && "$tmp/check"

import Foundation

@main
struct HomebrewPackageTests {
    static func main() throws {
        let formulaReceipt = try HomebrewReceipt(data: Data(#"""
            {"installed_on_request":true,"source":{"tap":"steipete/tap","path":"Formula/codexbar.rb"}}
            """#.utf8))
        let caskReceipt = try HomebrewReceipt(data: Data(#"{"tap":"homebrew/cask"}"#.utf8))
        let formula = HomebrewPackageID(name: "codexbar", isCask: false, tap: formulaReceipt.tap)
        let cask = HomebrewPackageID(name: "codexbar", isCask: true, tap: caskReceipt.tap)
        precondition(formulaReceipt.installedOnRequest && formulaReceipt.path == "Formula/codexbar.rb")
        precondition(formula == HomebrewPackageID(name: "steipete/tap/codexbar", isCask: false))
        precondition(caskReceipt.tap == "homebrew/cask")
        precondition(cask == HomebrewPackageID(name: "homebrew/cask/codexbar", isCask: true))
        precondition(cask.matchesCask("codexbar") && cask.matchesCask("homebrew/cask/codexbar"))
        precondition(!formula.matchesCask("codexbar") && !cask.matchesCask("other/tap/codexbar"))

        let cli = HomebrewOutdatedPackage(id: formula, installedVersion: "2.0_1", availableVersion: "2.0_2")
        let gui = HomebrewOutdatedPackage(id: cask, installedVersion: "1.0,7", availableVersion: "1.1_1")
        var updates = HomebrewOutdatedPackage.versionsByID([cli, gui, cli])
        precondition(updates.count == 2)
        precondition(updates[formula] == OutdatedVersionInfo(installed: "2.0_1", available: "2.0_2"))
        precondition(updates[cask] == OutdatedVersionInfo(installed: "1.0", available: "1.1"))
        let otherTap = HomebrewPackageID(name: "other/tap/codexbar", isCask: false)
        precondition(updates[otherTap] == nil)
        let alternate = HomebrewOutdatedPackage(id: otherTap, installedVersion: "7", availableVersion: "8")
        let tapped = HomebrewOutdatedPackage.versionsByID([cli, alternate, cli])
        precondition(tapped.count == 2 && tapped[otherTap]?.available == "8" && tapped[formula]?.available == "2.0_2")

        let transmission = HomebrewPackageID(name: "transmission", isCask: true)
        let sameName = HomebrewPackageID(name: "homebrew/core/transmission", isCask: false)
        let renamed = HomebrewPackageID(name: "transmission-cli", isCask: false)
        precondition(transmission.upgradeArguments == ["upgrade", "--cask", "transmission"])
        precondition(sameName.upgradeArguments == ["upgrade", "--formula", "transmission"])
        precondition(renamed.upgradeArguments == ["upgrade", "--formula", "transmission-cli"])
        precondition(HomebrewPackageID(name: "vendor/apps/tool", isCask: true).upgradeArguments ==
                     ["upgrade", "--cask", "vendor/apps/tool"])

        // A filtered batch keeps selection order and schedules each installed target once.
        var upgrades = HomebrewUpgradeState()
        let batch = upgrades.begin([cask, formula, cask, renamed], outdated: updates)
        precondition(batch.map(\.upgradeArguments) == [
            ["upgrade", "--cask", "codexbar"], ["upgrade", "--formula", "steipete/tap/codexbar"]
        ])
        // Reserve the entire batch before its first request can suspend.
        precondition(upgrades.begin([formula], outdated: updates).isEmpty)
        precondition(upgrades.begin([cask, formula], outdated: updates).isEmpty)
        upgrades.finish(cask)
        upgrades.finish(formula)
        updates.removeValue(forKey: cask)
        precondition(upgrades.begin([cask, formula], outdated: updates) == [formula])
        precondition(upgrades.begin([otherTap], outdated: tapped) == [otherTap])
        upgrades.finish(otherTap)
        upgrades.finish(formula)
        precondition(HomebrewOutdatedPackage.versionsByID([gui])[formula] == nil)

        let collision = HomebrewOutdatedPackage(id: transmission, installedVersion: "4.0", availableVersion: "4.1")
        let onlyCask = HomebrewOutdatedPackage.versionsByID([collision])
        precondition(upgrades.begin([sameName, transmission, renamed], outdated: onlyCask) == [transmission])

        let other = HomebrewOutdatedPackage(id: sameName, installedVersion: "5.0", availableVersion: "5.0_1")
        let both = HomebrewOutdatedPackage.versionsByID([collision, other, collision])
        precondition(both.count == 2 && both[transmission]?.available == "4.1" && both[sameName]?.available == "5.0_1")
        // A second row for the cask cannot start it again. An overlapping batch
        // can still claim the same-name formula, without releasing the cask.
        precondition(upgrades.begin([transmission], outdated: both).isEmpty)
        precondition(upgrades.begin([transmission, sameName], outdated: both) == [sameName])
        upgrades.finish(sameName)
        precondition(upgrades.inProgress.contains(transmission))
        upgrades.finish(transmission) // Failed updates remain eligible for retry.
        precondition(upgrades.begin([sameName, transmission], outdated: both).map(\.upgradeArguments) == [
            ["upgrade", "--formula", "transmission"], ["upgrade", "--cask", "transmission"]
        ])
        upgrades.finish(sameName)
        upgrades.finish(transmission)
        precondition(upgrades.inProgress.isEmpty)
        precondition(HomebrewOutdatedPackage.versionsByID([other])[transmission] == nil)
        print("Homebrew package identity and upgrade checks passed")
    }
}
