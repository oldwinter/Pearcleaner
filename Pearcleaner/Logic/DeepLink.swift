//
//  DeepLink.swift
//  Pearcleaner
//
//  Created by Alin Lupascu on 11/9/23.
//

import Foundation
import SwiftUI
import AlinFoundation

class DeeplinkManager {
    private var urlQueue: [URL] = []
    private var isProcessing = false
    let updater: Updater
    let fsm: FolderSettingsManager
    @AppStorage("settings.general.oneshot") private var oneShotMode: Bool = false
    private let windowController = WindowManager()

    init(updater: Updater, fsm: FolderSettingsManager) {
        self.updater = updater
        self.fsm = fsm
        if AppState.shared.currentPage != .applications && AppState.shared.canSwitchAppOrPage {
            updateOnMain {
                AppState.shared.currentPage = .applications
            }
        }
    }

    struct DeepLinkActions {
        static let openPearcleaner = "openPearcleaner"
        static let openSettings = "openSettings"
        static let openPermissions = "openPermissions"
        static let uninstallApp = "uninstallApp"
        static let checkOrphanedFiles = "checkOrphanedFiles"
        static let checkDevEnv = "checkDevEnv"
        static let appLipo = "appLipo"
        static let checkUpdates = "checkUpdates"
        static let appsPaths = "appsPaths"
        static let orphanedPaths = "orphanedPaths"
        static let refreshAppsList = "refreshAppsList"
        static let resetSettings = "resetSettings"

        static let allActions = [
            openPearcleaner,
            openSettings,
            openPermissions,
            uninstallApp,
            checkOrphanedFiles,
            checkDevEnv,
            appLipo,
            checkUpdates,
            appsPaths,
            orphanedPaths,
            refreshAppsList,
            resetSettings
        ]
    }

    /// Validates an external `.app` target supplied by Finder, Sentinel, drop, or `pear://` deep links.
    static func validatedExternalAppURL(for rawPath: String) -> URL? {
        guard let canonical = DeletionSafety.canonicalPathPreservingFinalSymlink(rawPath) else {
            return nil
        }
        let url = URL(fileURLWithPath: canonical)
        guard url.pathExtension.lowercased() == "app",
              !DeletionSafety.isSymbolicLink(atPath: canonical),
              FileManager.default.fileExists(atPath: canonical),
              !isRestricted(atPath: url),
              FileManagerUndo.shared.validatePath(canonical) else {
            return nil
        }
        return url
    }

    func manage(url: URL, appState: AppState, locations: Locations) {
        guard let scheme = url.scheme, scheme == "pear" else {
            guard !url.path.isEmpty else {
                printOS("DLM: URL path is empty.")
                return
            }
            updateOnMain {
                appState.externalMode = true
            }
            handleAsPathOrDropped(url: url, appState: appState, locations: locations)
            return
        }

        if let host = url.host, DeepLinkActions.allActions.contains(host) {
            switch host {
            case DeepLinkActions.uninstallApp:
                updateOnMain {
                    appState.externalMode = true
                }
                handleAsPathOrDropped(url: url, appState: appState, locations: locations)
            default:
                if let components = URLComponents(url: url, resolvingAgainstBaseURL: true),
                   let queryItems = components.queryItems {
                    handleAppFunctions(action: host, queryItems: queryItems, appState: appState, fsm: fsm)
                } else {
                    handleAppFunctions(action: host, queryItems: [], appState: appState, fsm: fsm)
                }
            }
        } else {
            // Host is nil or not in actions, treat as dropped/path scenario (FinderOpen / Sentinel)
            updateOnMain {
                appState.externalMode = true
            }
            handleAsPathOrDropped(url: url, appState: appState, locations: locations)
        }
    }

    private func handleAsPathOrDropped(url: URL, appState: AppState, locations: Locations) {
        urlQueue.append(url)
        processQueue(appState: appState, locations: locations)
    }

    private func processQueue(appState: AppState, locations: Locations) {
        guard !isProcessing, let nextURL = urlQueue.first else { return }

        isProcessing = true

        // Process the next URL in the queue
        if nextURL.pathExtension.lowercased() == "app" {
            handleDroppedApps(url: nextURL, appState: appState, locations: locations)
        } else if nextURL.scheme == "pear" {
            handleDeepLinkedApps(url: nextURL, appState: appState, locations: locations)
        }

        // Remove processed URL and set up for the next one
        urlQueue.removeFirst()
        isProcessing = false

        // Process the next URL if there are any left in the queue
        if !urlQueue.isEmpty {
            processQueue(appState: appState, locations: locations)
        }
    }

    private func enqueueExternalApp(_ validatedURL: URL, appState: AppState, locations: Locations) {
        updateOnMain {
            if !appState.externalPaths.contains(validatedURL) {
                appState.externalPaths.append(validatedURL)
            }
            if appState.appInfo.isEmpty && appState.canSwitchAppOrPage {
                self.loadNextAppInfo(appState: appState, locations: locations)
            }
        }
    }

    private func handleDroppedApps(url: URL, appState: AppState, locations: Locations) {
        guard let validatedURL = Self.validatedExternalAppURL(for: url.path) else {
            printOS("DLM: Rejected unsafe or non-app drop path: \(url.path)")
            return
        }
        enqueueExternalApp(validatedURL, appState: appState, locations: locations)
    }

    func handleDeepLinkedApps(url: URL, appState: AppState, locations: Locations) {
        if let components = URLComponents(url: url, resolvingAgainstBaseURL: true),
           let queryItems = components.queryItems {

            // Check for "path" query item first
            if let path = queryItems.first(where: { $0.name == "path" })?.value {
                guard let validatedURL = Self.validatedExternalAppURL(for: path) else {
                    printOS("DLM: Rejected invalid, restricted, symlink, or non-app deep link path: \(path)")
                    return
                }
                enqueueExternalApp(validatedURL, appState: appState, locations: locations)
            }
            // If "path" is not available, check for "name" query item
            else if let name = queryItems.first(where: { $0.name == "name" })?.value?.lowercased() {
                reloadAppsList(appState: appState, fsm: fsm) {
                    let matchType = queryItems.first(where: { $0.name == "matchType" })?.value?.lowercased() ?? "exact"

                    if let matchedApp = appState.sortedApps.first(where: { appInfo in
                        let appNameLowercased = appInfo.appName.lowercased()
                        switch matchType {
                        case "contains":
                            return appNameLowercased.contains(name)
                        case "exact":
                            return appNameLowercased == name
                        default:
                            return false
                        }
                    }), let validatedURL = Self.validatedExternalAppURL(for: matchedApp.path.path) {
                        self.enqueueExternalApp(validatedURL, appState: appState, locations: locations)
                    } else {
                        printOS("DLM: No app found matching the name '\(name)' with matchType: \(matchType)")
                    }
                }

            } else {
                printOS("DLM: No valid query items for 'path' or 'name' found in the URL.")
            }
        } else {
            printOS("DLM: URL does not match the expected scheme pear://")
        }
    }


    private func loadNextAppInfo(appState: AppState, locations: Locations) {
        guard appState.canSwitchAppOrPage else { return }
        while let nextPath = appState.externalPaths.first {
            if let validated = Self.validatedExternalAppURL(for: nextPath.path),
               let appInfo = AppInfoFetcher.getAppInfo(atPath: validated) {
                showAppInFiles(appInfo: appInfo, appState: appState, locations: locations)
                return
            }
            // Drop dead/unreadable head-of-line entry so the queue never wedges.
            printOS("DLM: Removing unreadable or unsafe queued path: \(nextPath.path)")
            appState.externalPaths.removeFirst()
        }
        appState.externalMode = false
        appState.multiMode = false
    }

    private func handleAppFunctions(action: String, queryItems: [URLQueryItem], appState: AppState, fsm: FolderSettingsManager) {
        updateOnMain {
            switch action {
            case DeepLinkActions.openPearcleaner:
                if appState.canSwitchAppOrPage {
                    appState.currentPage = .applications
                }
            case DeepLinkActions.openSettings:
                if let page = queryItems.first(where: { $0.name == "name" })?.value {
                    let search = page.lowercased()
                    let allPages = CurrentTabView.allCases
                    if let matchedPage = allPages.first(where: { $0.title.lowercased().contains(search) }) {
                        openAppSettingsWindow(tab: matchedPage, updater: self.updater)
                    }
                } else {
                    openAppSettingsWindow(updater: self.updater)
                }
            case DeepLinkActions.openPermissions:
                self.windowController.open(with: PermissionsSheetView().ignoresSafeArea(), width: 300, height: 250, material: .hudWindow)
            case DeepLinkActions.checkOrphanedFiles:
                if appState.canSwitchAppOrPage {
                    appState.currentPage = .orphans
                }
            case DeepLinkActions.checkDevEnv:
                if let envName = queryItems.first(where: { $0.name == "name" })?.value {
                    let search = envName.lowercased()
                    let allEnvs = PathLibrary.getPaths()
                    if let matchedEnv = allEnvs.first(where: { $0.name.lowercased().contains(search) }) {
                        appState.selectedEnvironment = matchedEnv
                    }
                }
                if appState.canSwitchAppOrPage {
                    appState.currentPage = .development
                }
            case DeepLinkActions.appLipo:
                if appState.canSwitchAppOrPage {
                    appState.currentPage = .lipo
                }
            case DeepLinkActions.checkUpdates:
                self.updater.checkForUpdates(sheet: true)
            case DeepLinkActions.appsPaths:
                if let actionType = queryItems.first(where: { $0.name == "add" || $0.name == "remove" })?.name,
                   let pathValue = queryItems.first(where: { $0.name == "path" })?.value {
                    switch actionType {
                    case "add":
                        fsm.addPath(pathValue)
                    case "remove":
                        fsm.removePath(pathValue)
                    default:
                        printOS("DLM: Invalid action type for appsPaths: \(actionType)")
                    }
                } else {
                    printOS("DLM: Missing 'add' or 'remove' action, or 'path' query item for appsPaths.")
                }
            case DeepLinkActions.orphanedPaths:
                if let actionType = queryItems.first(where: { $0.name == "add" || $0.name == "remove" })?.name,
                   let pathValue = queryItems.first(where: { $0.name == "path" })?.value {
                    switch actionType {
                    case "add":
                        fsm.addPathZ(pathValue)
                    case "remove":
                        fsm.removePathZ(pathValue)
                    default:
                        printOS("DLM: Invalid action type for orphanedPaths: \(actionType)")
                    }
                } else {
                    printOS("DLM: Missing 'add' or 'remove' action, or 'path' query item for orphanedPaths.")
                }
            case DeepLinkActions.refreshAppsList:
                if appState.canSwitchAppOrPage {
                    reloadAppsList(appState: appState, fsm: fsm)
                }
            case DeepLinkActions.resetSettings:
                showCustomAlert(
                    title: String(localized: "Reset Settings"),
                    message: String(localized: "An external link requested resetting all Pearcleaner settings and exclusions. Continue?"),
                    okText: String(localized: "Reset"),
                    style: .warning,
                    onOk: {
                        DispatchQueue.global(qos: .background).async {
                            UserDefaults.standard.dictionaryRepresentation().keys.forEach(UserDefaults.standard.removeObject(forKey:))
                        }
                    }
                )
            default:
                break
            }
        }
    }

}
