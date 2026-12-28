// Added by oldwinter for third-party appcast discovery.
// Original standalone implementation from the supplied requirements and public APIs.
import Foundation

func appcastURL(for bundle: Bundle) -> URL? {
    appcastURL(info: bundle.infoDictionary ?? [:],
               bundleIdentifier: bundle.bundleIdentifier,
               hasDevMateKit: containsDevMateKit(bundle))
}

private func containsDevMateKit(_ bundle: Bundle) -> Bool {
    guard let frameworks = bundle.privateFrameworksURL else { return false }
    let binary = frameworks.appendingPathComponent("DevMateKit.framework/DevMateKit")
    let flags = try? binary.resolvingSymlinksInPath()
        .resourceValues(forKeys: [.isRegularFileKey, .isExecutableKey])
    return flags?.isRegularFile == true && flags?.isExecutable == true
}

func appcastURL(info: [String: Any], bundleIdentifier: String?,
                hasDevMateKit: @autoclosure () -> Bool) -> URL? {
    // Only a missing key permits fallback. Never redirect an invalid explicit feed.
    guard let value = info["SUFeedURL"] else {
        guard let id = bundleIdentifier, id.contains("."), validName(id),
              hasDevMateKit() else { return nil }
        return URL(string: "https://updates.devmate.com/\(id).xml")
    }

    guard let raw = value as? String else { return nil }
    let whitespace = CharacterSet.whitespacesAndNewlines
    var text = raw.trimmingCharacters(in: whitespace)
    if let quote = text.first, quote == "\"" || quote == "'" {
        guard text.count >= 2, text.last == quote else { return nil }
        text = String(text.dropFirst().dropLast()).trimmingCharacters(in: whitespace)
    }

    // Reject parser repairs such as turning a stray % into %25.
    guard let parts = URLComponents(string: text), let url = parts.url,
          url.absoluteString == text,
          let scheme = parts.scheme?.lowercased(), scheme == "https" || scheme == "http",
          parts.user == nil, parts.password == nil,
          let range = parts.rangeOfHost, validHost(String(text[range])) else { return nil }
    if text[range.upperBound...].hasPrefix(":") {
        guard let port = parts.port, (1...65535).contains(port) else { return nil }
    }
    return url
}

private func validName(_ name: String) -> Bool {
    name.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
        (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-" &&
        label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }
}

private func validHost(_ host: String) -> Bool {
    guard host.hasPrefix("["), host.hasSuffix("]") else { return validName(host) }
    var address = in6_addr()
    return inet_pton(AF_INET6, String(host.dropFirst().dropLast()), &address) == 1
}
