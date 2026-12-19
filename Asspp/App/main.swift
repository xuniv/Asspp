//
//  main.swift
//  Asspp
//
//  Created by 秋星桥 on 2024/7/11.
//

import ApplePackage
import Digger
import Logging
import SwiftUI

LoggingSystem.bootstrap { label in
    LogManagerHandler(label: label)
}

let logger = {
    var logger = Logger(label: "wiki.qaq.asspp")
    logger.logLevel = .debug
    return logger
}()

APLogger.verbose = false
APLogger.logger = Logger(label: "wiki.qaq.asspp.applepackage")

let version = [
    Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
    Bundle.main.infoDictionary?["CFBundleVersion"] as? String,
]
.compactMap { $0 ?? "?" }
.joined(separator: " ")

let bundleIdentifier = Bundle.main.bundleIdentifier!
logger.info("Asspp \(bundleIdentifier) \(version) starting up...")
logger.info("Platform: \(ProcessInfo.processInfo.operatingSystemVersionString)")

#if os(iOS)
    let libraryDirectory = SharedIPAs.storage.library
    do {
        try SharedIPAs.storage.prepareLibrary()
    } catch {
        // Do not initialize the download store against an empty replacement.
        LibraryRecoveryApp.main()
        exit(EXIT_FAILURE)
    }
#else
    let libraryDirectory = URL.documentsDirectory.appendingPathComponent("Asspp")
#endif
let temporaryDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
    .appendingPathComponent(bundleIdentifier)

// The directories must exist before module-scope singletons touch them, so
// these stay on the launch path.
try? FileManager.default.createDirectory(at: libraryDirectory, withIntermediateDirectories: true)
try? FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)

// Pruning empty leftover directories and warming up hostName are not needed
// before the first frame; keep the recursive scans off the launch path.
Task.detached(priority: .background) {
    for base in [libraryDirectory, temporaryDirectory] {
        let enumerator = FileManager.default.enumerator(atPath: base.path)
        while let file = enumerator?.nextObject() as? String {
            let path = base.appendingPathComponent(file)
            if let content = try? FileManager.default.contentsOfDirectory(atPath: path.path),
               content.isEmpty
            {
                try? FileManager.default.removeItem(at: path)
            }
        }
    }
    _ = ProcessInfo.processInfo.hostName
}

DiggerManager.shared.maxConcurrentTasksCount = 3
DiggerManager.shared.startDownloadImmediately = true

Task { @MainActor in
    _ = ImportedIPAStore.shared
    _ = UnfairPlayArtifactStore.shared
    #if os(iOS)
        SharedIPAs.shared.refresh()
    #endif
}

App.main()

private struct App: SwiftUI.App {
    #if canImport(UIKit)
        @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    #endif

    #if canImport(AppKit) && !canImport(UIKit)
        @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    #endif

    var body: some Scene {
        #if os(macOS)
            WindowGroup(id: "main-window") {
                MainView()
            }
            .windowResizability(.contentSize)
            .commands { SidebarMenuCommands() }
        #else
            WindowGroup(id: "main-window") {
                if #available(iOS 26.0, *) {
                    NewMainView()
                } else {
                    MainView()
                }
            }
        #endif
    }
}

#if os(iOS)
    private struct LibraryRecoveryApp: SwiftUI.App {
        var body: some Scene {
            WindowGroup {
                ContentUnavailableView {
                    Label("Could Not Open Library", systemImage: "folder.badge.questionmark")
                } description: {
                    Text("Asspp could not move its library to private storage. Keep the existing files, check free space and reopen Asspp.")
                }
            }
        }
    }
#endif
