//
//  main.swift
//  PearcleanerSentinel
//
//  Created by Alin Lupascu on 11/9/23.
//


import AppKit

main()

var globalFileWatcher: FileWatcher?

func startGlobalFileWatcher() {
    stopGlobalFileWatcher()
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let watcher = FileWatcher(["\(home)/.Trash"])
    watcher.queue = DispatchQueue.global()
    watcher.callback = { event in
        checkApp(file: event.path)
    }
    globalFileWatcher = watcher
    watcher.start()
}

func stopGlobalFileWatcher() {
    globalFileWatcher?.stop()
    globalFileWatcher = nil
}

func setupNotificationListener() {
    let notificationCenter = DistributedNotificationCenter.default()
    notificationCenter.addObserver(forName: Notification.Name("Pearcleaner.StartFileWatcher"), object: nil, queue: nil) { notification in
        print("Received start notification")
        startGlobalFileWatcher()
    }
    notificationCenter.addObserver(forName: Notification.Name("Pearcleaner.StopFileWatcher"), object: nil, queue: nil) { notification in
        print("Received stop notification")
        stopGlobalFileWatcher()
    }
}

func main() {
    setupNotificationListener()
    startGlobalFileWatcher()
    RunLoop.main.run()
}


func checkApp(file: String) {
    let app = URL(fileURLWithPath: file)
    guard app.pathExtension.lowercased() == "app" else { return }
    if let values = try? app.resourceValues(forKeys: [.isSymbolicLinkKey]),
       values.isSymbolicLink == true {
        return
    }
    // Only act on apps placed directly in ~/.Trash (ignore Pearcleaner's own timestamped Trash bundles).
    let homeTrash = URL(fileURLWithPath: FileManager.default.homeDirectoryForCurrentUser.path)
        .appendingPathComponent(".Trash")
        .standardizedFileURL.path
    guard app.deletingLastPathComponent().standardizedFileURL.path == homeTrash else {
        return
    }
    if let appBundle = Bundle(url: app) {
        if appBundle.bundleIdentifier == "com.alienator88.Pearcleaner" {
            return
        }
        if FileManager.default.isInTrash(app) {
            var components = URLComponents()
            components.scheme = "pear"
            components.host = "openApp"
            components.queryItems = [URLQueryItem(name: "path", value: app.path)]
            if let url = components.url {
                NSWorkspace.shared.open(url)
            }
        }
    } else {
        print("Error: Unable to get bundle information for \(file)")
    }
}



// --- Trash Relationship ---
extension FileManager {
    public func isInTrash(_ file: URL) -> Bool {
        var relationship: URLRelationship = .other
        do {
            try getRelationship(&relationship, of: .trashDirectory, in: .userDomainMask, toItemAt: file)
            return relationship == .contains
        } catch {
            return false
        }
    }
}
