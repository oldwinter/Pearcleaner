// Modified by oldwinter. Replaces the earlier Pearcleaner file by Alin Lupascu
// with an independent parser for display versions and numeric build numbers.
import Foundation

// Decimal strings avoid a machine-sized limit on version and build components.
private struct DottedNumber: Comparable, Hashable {
    private let fields: [Substring]

    init(_ digits: Substring) {
        var fields = digits.split(separator: ".").map { $0.drop(while: { $0 == "0" }) }
        while fields.last?.isEmpty == true { fields.removeLast() }
        self.fields = fields
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.fields.lexicographicallyPrecedes(rhs.fields) { a, b in
            a.count == b.count ? a < b : a.count < b.count
        }
    }
}

private enum Stage: Int {
    case development, alpha, beta, preview, candidate, final

    init?(_ label: Substring) {
        switch label {
        case "dev", "nightly", "snapshot", "canary": self = .development
        case "alpha", "a": self = .alpha
        case "beta", "b": self = .beta
        case "pre", "preview", "prerelease": self = .preview
        case "rc": self = .candidate
        case "", "final", "stable": self = .final
        default: return nil
        }
    }
}

private struct Release: Hashable, Comparable {
    let number: DottedNumber
    let stage: Stage
    let serial: DottedNumber

    init?(_ text: String) {
        // A display version may include a channel, its sequence, and build metadata.
        let pattern = #/
            v? ([0-9]+(?:\.[0-9]+)*)
            (?: [\h._-]? ([a-z]+) (?: [\h._-]? ([0-9]+(?:\.[0-9]+)*) )? )?
            (?: \+ [a-z0-9-]+ (?:\.[a-z0-9-]+)* )?
            (?: \h* \( [0-9]+(?:\.[0-9]+)* \) )?
            /#
        guard let match = text.wholeMatch(of: pattern),
              let channel = Stage(match.2 ?? ""),
              channel != .final || match.3 == nil else { return nil }
        number = DottedNumber(match.1)
        stage = channel
        serial = DottedNumber(match.3 ?? "")
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.number, lhs.stage.rawValue, lhs.serial) < (rhs.number, rhs.stage.rawValue, rhs.serial)
    }
}

private func displayText(_ text: String) -> String {
    text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        .replacingOccurrences(of: "release candidate", with: "rc")
        .replacingOccurrences(of: "pre-release", with: "prerelease")
}

// Update checks need partial comparisons. An unknown installed version must
// never turn a known available version into an upgrade, or vice versa.
struct Version: Hashable {
    let versionNumber: String?
    let buildNumber: String?
    private let release: Release?
    private let build: DottedNumber?

    init(versionNumber: String?, buildNumber: String?) {
        self.versionNumber = versionNumber
        self.buildNumber = buildNumber
        let text = displayText(versionNumber ?? "")
        release = Release(text)
        if (text.isEmpty || release != nil),
           let digits = buildNumber?.trimmingCharacters(in: .whitespacesAndNewlines)
            .wholeMatch(of: #/[0-9]+(?:\.[0-9]+)*/#) {
            build = DottedNumber(digits.0)
        } else {
            build = nil
        }
    }

    var isEmpty: Bool { release == nil && build == nil }

    static func == (lhs: Self, rhs: Self) -> Bool {
        if lhs.isEmpty && rhs.isEmpty {
            return lhs.versionNumber == rhs.versionNumber && lhs.buildNumber == rhs.buildNumber
        }
        return lhs.release == rhs.release && lhs.build == rhs.build
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(release)
        hasher.combine(build)
        if isEmpty {
            hasher.combine(versionNumber)
            hasher.combine(buildNumber)
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.release != rhs.release {
            guard let a = lhs.release, let b = rhs.release else { return false }
            return a < b
        }
        guard let a = lhs.build, let b = rhs.build else { return false }
        return a < b
    }

    static func > (lhs: Self, rhs: Self) -> Bool { rhs < lhs }
}

func isPreReleaseVersion(_ versionString: String) -> Bool {
    let text = displayText(versionString)
    if let release = Release(text) { return release.stage != .final }

    // A channel can still be recognizable in a vendor-specific display name.
    let name = text.prefix(while: { $0 != "+" })
    return name.split(whereSeparator: { !$0.isLetter }).contains { word in
        guard let stage = Stage(word), stage != .final else { return false }
        if word.count > 1 { return true }
        return word.startIndex != name.startIndex && name[name.index(before: word.startIndex)].isNumber
    }
}
