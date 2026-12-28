// Added in this fork. Run via test_homebrew_process.py in this directory.
import Foundation
import Combine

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

// Count only this driver's pipe descriptors, without opening any files.
private func openPipes() -> Int {
    var info = stat()
    return (0..<256).filter { fstat(Int32($0), &info) == 0 && info.st_mode & S_IFMT == S_IFIFO }.count
}

private let large = String(repeating: "x", count: 2 * 1024 * 1024)

// Keep the inherited writers open after the direct child exits. The driver
// releases the fixture after cancellation or after Brew finishes without it.
private func spawnHolder() {
    let holder = Process()
    holder.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    holder.arguments = ["holder", String(getppid())]
    holder.standardOutput = scenario == "shell-stderr" ? FileHandle.nullDevice : FileHandle.standardOutput
    holder.standardError = FileHandle.standardError
    try! holder.run()
    while !marked("holder-ready") { usleep(1_000) }
}

private func childLifetime(_ driver: pid_t) -> DispatchSourceProcess {
    guard driver > 1 else { exit(1) }
    let lifetime = DispatchSource.makeProcessSource(identifier: driver, eventMask: .exit, queue: .global())
    lifetime.setEventHandler { _exit(1) }
    lifetime.activate()
    return lifetime
}

// All processes run this same executable. Never invoke an installed shell or Brew.
private func child(_ action: String) {
    alarm(12)
    // Leave Foundation's child process group intact for Process.terminate().
    let parent = getppid()
    let lifetime = childLifetime(action == "holder" ? pid_t(CommandLine.arguments[2])! : parent)
    defer { lifetime.cancel() }
    let out = FileHandle.standardOutput
    let err = FileHandle.standardError
    if action == "holder" {
        mark("holder-ready")
        while getppid() == parent { usleep(1_000) }
        mark("parent-exited")
        if scenario == "late-output" {
            out.write(Data("尾🧪".utf8))
            err.write(Data("结束".utf8))
        } else {
            while !marked("release-holder") { usleep(1_000) }
        }
        mark("holder-done")
        return
    }
    if action == "env-check" {
        let env = ProcessInfo.processInfo.environment
        if env["SENTINEL"] == "parent", env["FROM_SHELL"] == nil,
           env["HOME"] == env["PATH"], env["HOME"] != nil, env["SUDO_ASKPASS"] != nil {
            print("inherited")
        }
        return
    }
    if action == "-ilc" {
        check(CommandLine.arguments[2] == "/usr/bin/env")
        switch scenario {
        case "shell-empty": return
        case "shell-invalid": out.write(Data([0xff])); return
        case "shell-partial": print("FROM_SHELL=yes"); return
        case "held-shell", "shell-stderr": spawnHolder()
        case "shell-banner": print("==== Welcome ====")
        case "shell-multiline": print("MULTILINE=line1\n  =line2")
        default: break
        }
        if scenario == "shell-cancel" {
            mark("shell")
            pause()
        }
        if scenario == "shell" { out.write(Data((large + "\n").utf8)) }
        for (key, value) in ProcessInfo.processInfo.environment { print("\(key)=\(value)") }
        print("FROM_SHELL=yes")
        if scenario == "shell-banner" || scenario == "shell-multiline" {
            print("PATH=\(home)/shell-bin")
        }
        if scenario == "shell-nonzero" { exit(2) }
        return
    }

    if action == "stubborn" { signal(SIGTERM, SIG_IGN) }
    mark(action)
    let env = ProcessInfo.processInfo.environment
    check(env["SUDO_ASKPASS"]?.hasSuffix("/Contents/Resources/askpass.sh") == true)
    check((env["FROM_SHELL"] == "yes") == (scenario != "fallback"))
    switch action {
    case "shell-banner", "shell-multiline":
        check(env["PATH"] == home + "/shell-bin" && env[""] == nil)
        out.write(Data("梨".utf8))
    case "held-pipes", "live-parent", "late-output":
        out.write(Data("head".utf8))
        spawnHolder()
        if action == "live-parent" { pause() }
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
        let scalar = Data("🧪".utf8)
        for split in 1...3 {
            out.write(Data("梨".utf8) + scalar.prefix(split))
            while !marked("streamed-\(split)") { usleep(1_000) }
            out.write(scalar.dropFirst(split))
        }
        out.write(Data([0xff, 0xf0, 0x9f]))
    case "nonzero":
        out.write(Data("partial".utf8))
        err.write(Data("失败".utf8))
        exit(23)
    case "held", "second", "stubborn":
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

    static func expectCancelled(_ task: Task<(output: String, error: String), Error>) async throws {
        do { _ = try await task.value; fail("Cancellation was ignored") }
        catch is CancellationError {}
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
        case "shell-empty", "shell-nonzero", "shell-invalid", "shell-partial":
            let result = try await brew.runBrewCommand(["env-check"])
            check(result.output == "inherited\n")
        case "pre-cancel":
            var states: [Bool] = []
            let token = brew.$isOperationRunning.sink { states.append($0) }
            let task = Task { try await brew.runBrewCommand(["no-launch"]) }
            task.cancel()
            try await expectCancelled(task)
            token.cancel()
            check(!marked("no-launch") && states == [false])
        case "missing":
            do {
                _ = try await brew.runBrewCommand(["absent"])
                fail("Launch succeeded")
            } catch let error as NSError {
                check(error.domain == NSCocoaErrorDomain)
            }
        case "unicode":
            let task = Task { try await brew.runBrewCommand(["unicode"]) }
            for split in 1...3 {
                let prefix = String(repeating: "梨🧪", count: split - 1)
                try await wait { console.text == prefix + "梨" }
                mark("streamed-\(split)")
            }
            let result = try await task.value
            let invalid = String(decoding: [0xff, 0xf0, 0x9f], as: UTF8.self)
            check(result.output == "梨🧪梨🧪梨🧪" + invalid && console.text == result.output)
        case "shell-stderr":
            let result = try await brew.runBrewCommand([scenario])
            check(result.output == "梨" && result.error.isEmpty)
            check(!marked("holder-done"))
            mark("release-holder")
            try await wait { marked("holder-done") }
        case "waiting-stop", "waiting-task":
            let task = Task { try await brew.runBrewCommand(["stubborn"]) }
            try await wait { marked("stubborn") }
            check(brew.isOperationRunning && brew.canCancelOperation)
            var notified = false
            let token = brew.objectWillChange.sink { notified = true }
            if scenario == "waiting-stop" { brew.cancelOperation() } else { task.cancel() }
            try await wait { notified }
            token.cancel()
            check(brew.isOperationRunning && !brew.canCancelOperation)
            let newer = Task { try await brew.runBrewCommand(["second"]) }
            try await wait { marked("second") }
            check(brew.canCancelOperation)
            brew.cancelOperation()
            try await expectCancelled(newer)
            check(brew.isOperationRunning && !brew.canCancelOperation)
            mark("release-stubborn")
            try await expectCancelled(task)
            check(marked("stubborn-done") && !brew.canCancelOperation)
        case "held-pipes", "held-shell", "live-parent":
            let before = openPipes()
            let task = Task { try await brew.runBrewCommand([scenario]) }
            try await wait { marked(scenario == "live-parent" ? "holder-ready" : "parent-exited") }
            check(brew.isOperationRunning)
            let pipes = scenario == "held-shell" ? 1 : 2
            check(openPipes() >= before + pipes)
            if scenario == "held-pipes" { task.cancel() } else { brew.cancelOperation() }
            try await expectCancelled(task)
            check(!brew.isOperationRunning && !marked("holder-done"))
            if scenario == "held-shell" { check(!marked("held-shell")) }
            try await wait { openPipes() == before }
            mark("release-holder")
            try await wait { marked("holder-done") }
        case "stop-twice", "task-then-stop", "cancel-older", "cancel-newer":
            let first = Task { try await brew.runBrewCommand(["held"]) }
            try await wait { marked("held") }
            let repeatedStop = scenario == "stop-twice" || scenario == "task-then-stop"
            let name = repeatedStop ? "stubborn" : "second"
            let second = Task { try await brew.runBrewCommand([name]) }
            try await wait { marked(name) }
            if repeatedStop {
                if scenario == "task-then-stop" { second.cancel() } else { brew.cancelOperation() }
                check(brew.canCancelOperation)
                brew.cancelOperation()
                try await expectCancelled(first)
                check(brew.isOperationRunning)
                let short = try await brew.runBrewCommand(["short"])
                check(short.output == "梨" && brew.isOperationRunning)
                mark("release-stubborn")
                try await expectCancelled(second)
                check(marked("stubborn-done"))
            } else {
                let older = scenario == "cancel-older"
                let target = older ? first : second
                target.cancel()
                try await expectCancelled(target)
                check(brew.isOperationRunning)
                let survivor = older ? "second" : "held"
                mark("release-" + survivor)
                let result = try await (older ? second : first).value
                check(result.output == survivor)
            }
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
                try await expectCancelled(second)
                check(brew.isOperationRunning)
                mark("release-held")
                let result = try await first.value
                check(result.output == "held")
            } else {
                first.cancel()
                try await expectCancelled(first)
                if scenario == "shell-cancel" { check(!marked("held")) }
            }
        default:
            let result = try await brew.runBrewCommand([scenario])
            check(console.text == result.output)
            switch scenario {
            case "late-output": check(result.output == "head尾🧪" && result.error == "结束")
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
