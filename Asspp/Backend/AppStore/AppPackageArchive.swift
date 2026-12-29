//
//  AppPackageArchive.swift
//  Asspp
//
//  Created by luca on 15.09.2025.
//

import ApplePackage
import Foundation
import OrderedCollections

@MainActor
@Observable
class AppPackageArchive {
    @ObservationIgnored
    let accountIdentifier: String?
    @ObservationIgnored
    let region: String

    var package: AppStore.AppPackage

    typealias VersionIdentifier = String
    @ObservationIgnored
    private var _versionIdentifiers: Persist<[VersionIdentifier]>

    var versionIdentifiers: [VersionIdentifier] {
        get {
            access(keyPath: \.versionIdentifiers)
            return _versionIdentifiers.wrappedValue
        }
        set {
            withMutation(keyPath: \.versionIdentifiers) {
                _versionIdentifiers.wrappedValue = newValue
            }
        }
    }

    @ObservationIgnored
    private var _versionItems: Persist<OrderedDictionary<VersionIdentifier, VersionMetadata>>

    var versionItems: OrderedDictionary<VersionIdentifier, VersionMetadata> {
        get {
            access(keyPath: \.versionItems)
            return _versionItems.wrappedValue
        }
        set {
            withMutation(keyPath: \.versionItems) {
                _versionItems.wrappedValue = newValue
            }
        }
    }

    var isVersionItemsFullyLoaded: Bool {
        let loaded = versionItems
        return versionIdentifiers.allSatisfy { loaded[$0] != nil }
    }

    var error: String?
    var loading = false
    var shouldDismiss = false

    init(accountID: String?, region: String, package: AppStore.AppPackage) {
        accountIdentifier = accountID
        self.region = region
        self.package = package

        let packageIdentifier = [String(package.software.id), package.software.bundleID, region, (package.entityType ?? .iPhone).rawValue]
            .joined(separator: ".")
            .lowercased()
        _versionItems = Persist(key: "\(packageIdentifier).versions", defaultValue: [:])
        _versionIdentifiers = Persist(key: "\(packageIdentifier).versionNumbers", defaultValue: [])
    }

    func package(for externalVersion: String) -> AppStore.AppPackage? {
        if let metadata = versionItems[externalVersion] {
            var pkg = package
            pkg.software.version = metadata.displayVersion
            pkg.externalVersionID = externalVersion
            return pkg
        } else {
            return nil
        }
    }

    func populateVersionIdentifiers() {
        guard let accountIdentifier, !loading else { return }
        let requestedPackage = package
        loading = true
        error = nil

        Task {
            do {
                let versions = try await AppStore.this.withAccount(id: accountIdentifier) { userAccount in
                    try await StoreDownloadService.versions(account: &userAccount.account, package: requestedPackage)
                }
                // Keep the previous list on failed refreshes. Reuse metadata
                // for builds still listed, including rows opened out of order.
                let identifiers = DownloadVersion.uniqueIDs(versions.reversed())
                let previous = self.versionItems
                var retained: OrderedDictionary<VersionIdentifier, VersionMetadata> = [:]
                for id in identifiers {
                    if let metadata = previous[id] { retained[id] = metadata }
                }
                self.versionIdentifiers = identifiers
                self.versionItems = retained
                self.loading = false
                self.populateNextVersionItems()
            } catch {
                if case .licenseRequired = error as? ApplePackageError {
                    self.shouldDismiss = true
                }
                self.error = error.localizedDescription
                self.loading = false
            }
        }
    }

    func populateNextVersionItems(count: Int = 3) {
        guard let accountIdentifier, !loading else { return }
        let missing = DownloadVersion.nextIDs(versionIdentifiers, loaded: Set(versionItems.keys), count: count)
        guard !missing.isEmpty else { return }
        loading = true
        error = nil

        Task {
            do {
                for version in missing {
                    let requestedPackage = self.package

                    let metadata = try await AppStore.this.withAccount(id: accountIdentifier) { userAccount in
                        try await StoreDownloadService.versionMetadata(account: &userAccount.account, package: requestedPackage, versionID: version)
                    }
                    self.versionItems[version] = metadata
                }
            } catch {
                self.error = error.localizedDescription
            }
            self.loading = false
        }
    }

    func populateVersionItem(for versionID: String) {
        guard let accountIdentifier, !loading, versionIdentifiers.contains(versionID), versionItems[versionID] == nil else { return }
        loading = true
        error = nil

        Task {
            do {
                let requestedPackage = self.package
                let metadata = try await AppStore.this.withAccount(id: accountIdentifier) { userAccount in
                    try await StoreDownloadService.versionMetadata(account: &userAccount.account, package: requestedPackage, versionID: versionID)
                }
                self.versionItems[versionID] = metadata
            } catch {
                self.error = error.localizedDescription
            }
            self.loading = false
        }
    }
}

extension AppPackageArchive {
    var version: String {
        package.software.version
    }

    var releaseDate: Date? {
        package.releaseDate
    }

    var releaseNotes: String? {
        package.software.releaseNotes
    }

    var formattedPrice: String? {
        package.software.formattedPrice
    }

    var price: Double? {
        package.software.price
    }

    var downloadOutput: DownloadOutput? {
        get { package.downloadOutput }
        set { package.downloadOutput = newValue }
    }
}
