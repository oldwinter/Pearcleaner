//
//  main.swift
//  PearcleanerHelper
//
//  Created by Alin Lupascu on 3/14/25.
//

import Foundation
import ObjectiveC

@objc(HelperToolProtocol)
public protocol HelperToolProtocol {
    func runCommand(command: String, withReply reply: @escaping (Bool, String) -> Void)
    func runThinning(atPath: String, withReply reply: @escaping (Bool, String) -> Void)
    func runBundleThinning(bundlePath: String, withReply reply: @escaping (Bool, String, [String: UInt64]) -> Void)
}

// XPC Communication setup
class HelperToolDelegate: NSObject, NSXPCListenerDelegate, HelperToolProtocol {
    private var activeConnections = Set<NSXPCConnection>()
    private let connectionsLock = NSLock()
    
    override init() {
        super.init()
    }
    

    
    // Accept new XPC connections by setting up the exported interface and object.
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        guard isValidClient(connection: newConnection) else {
            print("❌ Rejected connection from unauthorized client")
            return false
        }
        newConnection.exportedInterface = NSXPCInterface(with: HelperToolProtocol.self)
        newConnection.exportedObject = self
        newConnection.invalidationHandler = { [weak self] in
            guard let self else { return }
            self.connectionsLock.lock()
            self.activeConnections.remove(newConnection)
            let isEmpty = self.activeConnections.isEmpty
            self.connectionsLock.unlock()
            if isEmpty {
                exit(0) // Exit when no active connections remain
            }
        }
        connectionsLock.lock()
        activeConnections.insert(newConnection)
        connectionsLock.unlock()
        newConnection.resume()
        return true
    }
    
    // Execute the shell command and reply with output.
    func runCommand(command: String, withReply reply: @escaping (Bool, String) -> Void) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-c", command]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            reply(false, "Failed to run command: \(error.localizedDescription)")
            return
        }
        try? pipe.fileHandleForWriting.close()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let success = (process.terminationStatus == 0) // Check if process exited successfully
        reply(success, output.isEmpty ? "No output" : output)
    }
    
    // Execute app lipo using privileges for apps owned by root
    func runThinning(atPath: String, withReply reply: @escaping (Bool, String) -> Void) {
        guard isSafeThinningPath(atPath, requireAppBundle: false) else {
            reply(false, "Rejected unsafe thinning path")
            return
        }
        let success = thinBinaryUsingMachO(executablePath: atPath)
        reply(success, success ? "Success" : "Failed")
    }
    
    func runBundleThinning(bundlePath: String, withReply reply: @escaping (Bool, String, [String: UInt64]) -> Void) {
        guard isSafeThinningPath(bundlePath, requireAppBundle: true) else {
            reply(false, "Rejected unsafe bundle path", [:])
            return
        }
        let bundleURL = URL(fileURLWithPath: bundlePath)
        let result = thinAppBundle(at: bundleURL)
        
        let success = result.0
        let message = success ? "Bundle thinning completed successfully" : "Bundle thinning failed"
        let sizes = result.1 ?? [:]
        
        reply(success, message, sizes)
    }

    private func isSafeThinningPath(_ rawPath: String, requireAppBundle: Bool) -> Bool {
        guard rawPath.hasPrefix("/"), !rawPath.contains("\0") else { return false }
        let url = URL(fileURLWithPath: rawPath).standardizedFileURL
        let path = url.path
        let lower = path.lowercased()
        guard !lower.hasPrefix("/system/"),
              !lower.hasPrefix("/usr/bin"),
              !lower.hasPrefix("/bin"),
              !lower.hasPrefix("/sbin"),
              url.resolvingSymlinksInPath().standardizedFileURL.path == path else {
            return false
        }
        if requireAppBundle {
            return url.pathExtension.lowercased() == "app"
        }
        return path.contains(".app/")
    }

    // Check that the codesigning matches between the main app and the helper app using audit token
    private func isValidClient(connection: NSXPCConnection) -> Bool {
        do {
            return try CodesignCheck.codeSigningMatches(connection: connection)
        } catch {
            print("Helper code signing check failed with error: \(error)")
            return false
        }
    }
}

// Set up and start the XPC listener.
let delegate = HelperToolDelegate()
let listener = NSXPCListener(machServiceName: "com.alienator88.Pearcleaner.PearcleanerHelper")
listener.delegate = delegate
listener.resume()
RunLoop.main.run()
