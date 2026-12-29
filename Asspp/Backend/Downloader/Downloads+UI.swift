//
//  Downloads+UI.swift
//  Asspp
//
//  Created by 秋星桥 on 2024/7/13.
//

import ApplePackage
import Foundation

enum DownloadAction: Hashable {
    case suspend
    case resume
    case restart
    case delete
}

@MainActor
extension Downloads {
    func performDownloadAction(for request: PackageManifest, action: DownloadAction) {
        switch action {
        case .suspend:
            suspend(request: request)
        case .resume:
            resume(request: request)
        case .restart:
            restart(request: request)
        case .delete:
            delete(request: request)
        }
    }

    func getAvailableActions(for request: PackageManifest) -> [DownloadAction] {
        switch request.state.status {
        case .pending, .downloading:
            [.suspend, .delete]
        case .paused:
            [.resume, .delete]
        case .failed:
            [.restart, .delete]
        case .completed:
            [.delete]
        }
    }

    func getActionLabel(for action: DownloadAction) -> (title: String, systemImage: String, isDestructive: Bool) {
        switch action {
        case .suspend:
            (String(localized: "Pause"), "stop.fill", false)
        case .resume:
            (String(localized: "Resume"), "play.fill", false)
        case .restart:
            (String(localized: "Restart Download"), "arrow.clockwise", false)
        case .delete:
            (String(localized: "Delete"), "trash", true)
        }
    }
}

extension Downloads {
    @discardableResult
    func startDownload(
        for package: AppStore.AppPackage, accountID: String, country: String, expectingLatest: Bool = false,
    ) async throws -> PackageManifest {
        let generation = libraryGeneration
        func reuseRequest() throws -> PackageManifest? {
            try Task.checkCancellation()
            guard libraryGeneration == generation else { throw CancellationError() }
            guard AppStore.this.eligibleAccounts(for: country).contains(where: { $0.id == accountID }) else {
                throw DownloadUpdateError.accountUnavailable
            }
            let request = downloadRequest(
                forArchive: package, accountID: accountID, country: country, expectingLatest: expectingLatest,
            )
            if let request, request.state.status == .paused { resume(request: request) }
            return request
        }

        if let existing = try reuseRequest() { return existing }
        return try await AppStore.this.withAccount(id: accountID) { account in
            guard account.storefront == country.uppercased() else { throw DownloadUpdateError.accountUnavailable }
            let downloadOutput = try await StoreDownloadService.download(account: &account.account, package: package)
            guard account.id == accountID, account.storefront == country.uppercased() else {
                throw DownloadUpdateError.accountUnavailable
            }
            // A second tap can finish its Store request while this one is suspended.
            if let existing = try reuseRequest() { return existing }
            if expectingLatest,
               downloadOutput.bundleShortVersionString.isEmpty ||
               DownloadVersion.compare(downloadOutput.bundleShortVersionString, package.software.version) == .orderedAscending
            {
                throw DownloadUpdateError.latestUnavailable
            }
            let request = try Downloads.this.add(request: .init(
                account: account,
                package: package,
                downloadOutput: downloadOutput,
            ))
            Downloads.this.resume(request: request)
            return request
        }
    }
}
