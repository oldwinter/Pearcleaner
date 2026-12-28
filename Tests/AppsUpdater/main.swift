// Added by oldwinter. These checks use synthetic strings and empty fixture bundles only.
import Foundation

func checkVersions() {
    func v(_ text: String?, _ build: String? = nil) -> Version {
        Version(versionNumber: text, buildNumber: build)
    }

    precondition(v("1.9") < v("1.10"))
    precondition(v("1.10") > v("1.2"))
    precondition(v("0") == v("000.0") && !v("0").isEmpty)
    precondition(v("116.0.6") > v("116.0"))
    precondition(v("10.0") > v("9.99.999"))
    precondition(v("1." + String(repeating: "9", count: 40)) < v("1.1" + String(repeating: "0", count: 40)))
    precondition(Set([v("1"), v(" v01.00\n"), v("1.0.0+abc"), v("1.0 (42)")]).count == 1)
    precondition(!(v("1.2") > v("1.2.0")))
    let sequence = ["2-dev", "2a1", "2b2", "2.0 Beta 10", "2-preview", "2-rc.1", "2RC2", "2", "2.1-alpha"]
    for (i, text) in sequence.enumerated() {
        precondition(isPreReleaseVersion(text) == (text != "2"))
        for (j, other) in sequence.enumerated() {
            precondition((v(text) < v(other)) == (i < j))
            precondition((v(text) > v(other)) == (i > j))
        }
    }
    precondition(isPreReleaseVersion("4.1.0-beta.2 (701)"))
    precondition(isPreReleaseVersion("1.0-b2"))
    precondition(isPreReleaseVersion("Nightly (build 123)"))
    precondition(v("1.0-a1") < v("1.0-b1"))
    precondition(isPreReleaseVersion("3 Release Candidate 1"))
    precondition(!isPreReleaseVersion("1.0+beta.2"))
    precondition(!isPreReleaseVersion("stable fabrication"))
    precondition(v(nil, "9") < v(nil, "10"))
    precondition(v("2", "99") < v("2.0", "100"))
    precondition(v("2", "99") > v("1.9", "100"))
    precondition(v("2", "01.2") == v("2.0", "1.02.0"))
    precondition(!(v("2", "42") > v("2")))
    precondition(!(v("2") > v(nil, "1")))
    precondition(!(v("2", "bad") < v("2", "42")))
    for bad: String? in [nil, "", "\n ", "latest", "-", "-1", "1..2", "1.", "1-unknown", "1.2+()", "1.2-rc..2"] {
        precondition(v(bad).isEmpty)
        precondition(!(v(bad) > v("1")) && !(v("1") > v(bad)))
    }
    precondition(v("bad", "100").isEmpty)
    precondition(v(nil, "a7").isEmpty)
    print("Version checks passed")
}

func checkFeeds() {
    var checks = 0
    let id = "org.example.My-App2"
    let fallback = "https://updates.devmate.com/org.example.My-App2.xml"
    let feed = "https://updates.example.org/a%2Fb/v1/it's%20here.xml?x=%22A%22&x=2+3&sig=%2f%3D%26"

    func check(_ value: Any?, _ expected: String?, identifier: String? = id,
               kit: Bool = true, shouldProbe: Bool = false, line: Int = #line) {
        var probed = false
        func probe() -> Bool { probed = true; return kit }
        let info = value.map { ["SUFeedURL": $0] } ?? [:]
        let actual = appcastURL(info: info, bundleIdentifier: identifier, hasDevMateKit: probe())
        precondition(actual?.absoluteString == expected && probed == shouldProbe,
                     "line \(line), input \(String(describing: value)), got \(String(describing: actual)), probed \(probed)")
        checks += 1
    }

    check(feed, feed, identifier: nil, kit: false)
    check(" \n\t" + feed + "\r ", feed)
    check("  \" \(feed) \"\t", feed)
    check(" '\(feed)' ", feed)
    for url in ["HTTP://EXAMPLE.org:8080/sub/feed?b=1&a=2", "https://example.org",
                "https://127.0.0.1:65535/app.xml", "http://[2001:db8::1]:80/feed",
                "https://example.org/a%25%5C%27?q=one%20two&next=https%3A%2F%2Fb.example"] {
        check(url, url)
    }

    for invalid in ["", "  \n", "'", "\"\"", "\"\(feed)", "'\(feed)\"",
                    "appcast.xml", "//example.org/feed", "https:///feed", "https://",
                    "file:///example/feed.xml", "javascript:alert(1)", "ftp://example.org/x",
                    "https://user:pw@example.org", "http://@example.org/", "http://a%40b/",
                    "https://a..b/", "https://./", "https://[hello]/", "https://a:/feed",
                    "https://a:0", "https://a:65536/", "https://a:9999999999999999999999/",
                    "https://a:abc/", "https://a/a b", "https://a/a\"b", "https://a/invalid%xx",
                    "https://a/\nfoo", "http://a\\b/feed"] {
        check(invalid, nil)
    }
    check(42, nil)
    check(NSNull(), nil)
    check([feed], nil)
    check(nil, fallback, shouldProbe: true)
    check(nil, nil, kit: false, shouldProbe: true)
    check(nil, nil, identifier: nil)
    for badID in ["", "single", ".app", "org..app", "org.app.", "org.-app", "org.app\n",
                  "org.app/name", "org.app#q", "org.app?x", "org.%2F", "org.应用"] {
        check(nil, nil, identifier: badID)
    }
    print("PASS \(checks) synthetic appcast checks")
}

func checkBundleFeeds() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: root) }
    let expected = "https://updates.devmate.com/org.example.App.xml"
    let cases: [(Int, String?, String?)] = [
        (0, nil, nil), (0o644, nil, nil), (0o755, nil, expected),
        (0o755, "file:///bad", nil), (0o755, "https://example.org/a", "https://example.org/a")
    ]
    for (index, (mode, feed, answer)) in cases.enumerated() {
        let app = root.appendingPathComponent("Case\(index).app")
        let framework = app.appendingPathComponent("Contents/Frameworks/DevMateKit.framework")
        try fm.createDirectory(at: framework, withIntermediateDirectories: true)
        if mode != 0 {
            let executable = framework.appendingPathComponent("Versions/A/DevMateKit")
            try fm.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard fm.createFile(atPath: executable.path, contents: Data(),
                                attributes: [.posixPermissions: mode]) else { throw CocoaError(.fileWriteUnknown) }
            try fm.createSymbolicLink(atPath: framework.appendingPathComponent("DevMateKit").path,
                                      withDestinationPath: "Versions/A/DevMateKit")
        }
        var info = ["CFBundleIdentifier": "org.example.App", "CFBundlePackageType": "APPL"]
        info["SUFeedURL"] = feed
        try PropertyListEncoder().encode(info).write(to: app.appendingPathComponent("Contents/Info.plist"))
        guard let bundle = Bundle(url: app), appcastURL(for: bundle)?.absoluteString == answer else {
            throw CocoaError(.fileReadCorruptFile)
        }
    }
    print("PASS \(cases.count) synthetic Bundle checks")
}

checkVersions()
checkFeeds()
try checkBundleFeeds()
