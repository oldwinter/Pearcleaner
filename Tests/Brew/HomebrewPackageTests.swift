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
        let batch = updates.upgradeTargets(for: [cask, formula, cask, renamed])
        precondition(batch.map(\.upgradeArguments) == [
            ["upgrade", "--cask", "codexbar"], ["upgrade", "--formula", "steipete/tap/codexbar"]
        ])
        updates.removeValue(forKey: cask)
        precondition(updates.upgradeTargets(for: [cask, formula]) == [formula])
        precondition(HomebrewOutdatedPackage.versionsByID([gui])[formula] == nil)

        let collision = HomebrewOutdatedPackage(id: transmission, installedVersion: "4.0", availableVersion: "4.1")
        let onlyCask = HomebrewOutdatedPackage.versionsByID([collision])
        precondition(onlyCask.upgradeTargets(for: [sameName, transmission, renamed]) == [transmission])

        let other = HomebrewOutdatedPackage(id: sameName, installedVersion: "5.0", availableVersion: "5.0_1")
        let both = HomebrewOutdatedPackage.versionsByID([collision, other, collision])
        precondition(both.count == 2 && both[transmission]?.available == "4.1" && both[sameName]?.available == "5.0_1")
        precondition(both.upgradeTargets(for: [sameName, transmission]).map(\.upgradeArguments) == [
            ["upgrade", "--formula", "transmission"], ["upgrade", "--cask", "transmission"]
        ])
        precondition(HomebrewOutdatedPackage.versionsByID([other])[transmission] == nil)
        print("Homebrew package identity and upgrade checks passed")
    }
}
