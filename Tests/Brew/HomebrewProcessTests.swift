// Added in this fork. Run via test_homebrew_process.py in this directory.
import Foundation

func fail(_ reason: String) -> Never {
    print(reason)
    exit(1)
}

func check(_ condition: Bool, line: UInt = #line) {
    if !condition { fail("Check failed at line \(line)") }
}

let home = ProcessInfo.processInfo.environment["HOME"]!
let scenario = ProcessInfo.processInfo.environment["CASE"]!
let fakeBrew = scenario == "missing" ? home + "/absent" : CommandLine.arguments[0]

func isOSArm() -> Bool { true }
func printOS(_ message: String) {}
enum CurrentPage { case homebrew; var title: String { "Brew" } }
struct UpdaterDebugLogger { static let shared = Self() }
struct KeychainPasswordManager {
    static let shared = Self()
    func invalidateCache() { fail("Unexpected password request") }
}

@MainActor final class GlobalConsoleManager {
    static let shared = GlobalConsoleManager()
    var text = ""
    func appendOutput(_ output: String, source: String) { text += output }
}

private func mark(_ name: String) {
    try! Data().write(to: URL(fileURLWithPath: home + "/" + name + ".marker"))
}

private func marked(_ name: String) -> Bool {
    FileManager.default.fileExists(atPath: home + "/" + name + ".marker")
}

private let large = String(repeating: "x", count: 2 * 1024 * 1024)

// The same executable stands in for both the login shell and brew. No subprocesses.
private func child(_ action: String) {
    alarm(12)
    // Leave Foundation's child process group intact for Process.terminate().
    let parent = getppid()
    guard parent != 1 else { exit(1) }
    let lifetime = DispatchSource.makeProcessSource(identifier: parent, eventMask: .exit, queue: .global())
    lifetime.setEventHandler { _exit(1) }
    lifetime.activate()
    defer { lifetime.cancel() }
    let out = FileHandle.standardOutput
    let err = FileHandle.standardError
    if action == "-ilc" {
        check(CommandLine.arguments[2] == "/usr/bin/env")
        if scenario == "shell-cancel" {
            mark("shell")
            pause()
        }
        if scenario == "shell" { out.write(Data((large + "\n").utf8)) }
        for (key, value) in ProcessInfo.processInfo.environment { print("\(key)=\(value)") }
        print("FROM_SHELL=yes")
        return
    }

    mark(action)
    let env = ProcessInfo.processInfo.environment
    check(env["SUDO_ASKPASS"]?.hasSuffix("/Contents/Resources/askpass.sh") == true)
    check((env["FROM_SHELL"] == "yes") == (scenario != "fallback"))
    switch action {
    case "early-eof":
        out.closeFile()
        err.closeFile()
        usleep(30_000)
    case "stderr":
        err.write(Data(large.utf8))
        out.write(Data(("梨" + large).utf8))
        err.write(Data("尾".utf8))
    case "stdout":
        out.write(Data(large.utf8))
    case "unicode":
        out.write(Data("梨".utf8) + Data("🧪".utf8).prefix(2))
        while !marked("streamed") { usleep(1_000) }
        out.write(Data("🧪".utf8).suffix(2))
    case "nonzero":
        out.write(Data("partial".utf8))
        err.write(Data("失败".utf8))
        exit(23)
    case "held", "second":
        while !marked("release-" + action) { usleep(1_000) }
        out.write(Data(action.utf8))
    default:
        out.write(Data("梨".utf8))
    }
    mark(action + "-done")
}

@main @MainActor
struct HomebrewProcessTests {
    static let brew = HomebrewController.shared
    static let console = GlobalConsoleManager.shared

    static func wait(_ condition: () -> Bool) async throws {
        while !condition() { try await Task.sleep(nanoseconds: 1_000_000) }
    }

    static func main() async throws {
        let action = CommandLine.arguments[1]
        if action != "check" { child(action); return }
        check(brew.isInstalled == (scenario != "missing"))
        switch scenario {
        case "quick":
            for _ in 0..<100 {
                let result = try await brew.runBrewCommand(["quick"])
                check(result.output == "梨" && result.error.isEmpty && !brew.isOperationRunning)
            }
            check(console.text == String(repeating: "梨", count: 100))
        case "pre-cancel":
            let task = Task { try await brew.runBrewCommand(["no-launch"]) }
            task.cancel()
            do { _ = try await task.value; fail("Pre-cancelled command succeeded") }
            catch is CancellationError {}
            check(!marked("no-launch"))
        case "missing":
            do {
                _ = try await brew.runBrewCommand(["absent"])
                fail("Launch succeeded")
            } catch let error as NSError {
                check(error.domain == NSCocoaErrorDomain)
            }
        case "unicode":
            let task = Task { try await brew.runBrewCommand(["unicode"]) }
            try await wait { console.text == "梨" }
            mark("streamed")
            let result = try await task.value
            check(result.output == "梨🧪" && console.text == result.output)
        case "overlap", "task-cancel", "shell-cancel":
            let first = Task { try await brew.runBrewCommand(["held"]) }
            try await wait { marked(scenario == "shell-cancel" ? "shell" : "held") }
            check(brew.isOperationRunning)
            if scenario == "overlap" {
                let second = Task { try await brew.runBrewCommand(["second"]) }
                try await wait { marked("second") }
                let short = try await brew.runBrewCommand(["short"])
                check(short.output == "梨" && brew.isOperationRunning)
                brew.cancelOperation()
                brew.cancelOperation()
                do { _ = try await second.value; fail("Stop was ignored") }
                catch is CancellationError {}
                check(brew.isOperationRunning)
                mark("release-held")
                let result = try await first.value
                check(result.output == "held")
            } else {
                first.cancel()
                do { _ = try await first.value; fail("Cancellation was ignored") }
                catch is CancellationError {}
                if scenario == "shell-cancel" { check(!marked("held")) }
            }
        default:
            let result = try await brew.runBrewCommand([scenario])
            check(console.text == result.output)
            switch scenario {
            case "stderr": check(result.output == "梨" + large && result.error == large + "尾")
            case "stdout": check(result.output == large && result.error.isEmpty)
            case "early-eof": check(marked("early-eof-done") && result.output.isEmpty && result.error.isEmpty)
            case "nonzero": check(result.output == "partial" && result.error == "失败")
            default: check(result.output == "梨" && result.error.isEmpty)
            }
        }
        check(!brew.isOperationRunning)
    }
}
