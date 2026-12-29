//
//  Downloads.swift
//  Asspp
//
//  Created by 秋星桥 on 2024/7/11.
//

import ApplePackage
@preconcurrency import Digger
import Foundation
import Logging

@Observable
@MainActor
class Downloads {
    static let this = Downloads()

    @ObservationIgnored
    private var _manifests = Persist<[PackageManifest]>(key: "DownloadRequests", defaultValue: [])

    @ObservationIgnored
    private var lastProgressUpdates: [UUID: CFAbsoluteTime] = [:]

    /// A suspended transfer keeps its callbacks. A restart needs a new ID
    /// because callbacks and asynchronous preparation can outlive cancellation.
    private struct Attempt {
        let id = UUID()
        var finishing = false
    }

    @ObservationIgnored private var attempts: [UUID: Attempt] = [:]
    @ObservationIgnored private(set) var libraryGeneration = UUID()

    private static let speedFormatter: ByteCountFormatter = {
        let fmt = ByteCountFormatter()
        fmt.allowedUnits = .useAll
        fmt.countStyle = .file
        return fmt
    }()

    var manifests: [PackageManifest] {
        get {
            access(keyPath: \.manifests)
            return _manifests.wrappedValue
        }
        set {
            withMutation(keyPath: \.manifests) {
                _manifests.wrappedValue = newValue
            }
        }
    }

    /// Stored, not computed: a computed property would read each manifest's
    /// `state`, so every download progress tick would invalidate the badge,
    /// sidebar, and AppDelegate observers and re-render the whole TabView.
    /// Refresh it only when a status actually transitions.
    private(set) var runningTaskCount: Int = 0

    private func refreshRunningTaskCount() {
        runningTaskCount = manifests.count(where: { $0.state.status == .downloading })
    }

    private init() {
        for idx in manifests.indices {
            manifests[idx].state.resetIfNotCompleted()
        }
        refreshRunningTaskCount()
    }

    func saveManifests() {
        _manifests.save()
    }

    func downloadRequest(
        forArchive archive: AppStore.AppPackage, accountID: String, country: String, expectingLatest: Bool = false,
    ) -> PackageManifest? {
        let target = DownloadTarget(package: archive, accountID: accountID, country: country)
        return manifests.reversed().first { request in
            guard request.package.software.id == target.appID,
                  DownloadTarget(request) == target,
                  DownloadVersion.matches(
                      version: request.version, externalID: request.package.externalVersionID,
                      requestedVersion: archive.software.version, requestedID: archive.externalVersionID,
                      expectingLatest: expectingLatest,
                  ) else { return false }
            switch request.state.status {
            case .completed: return request.fileSize != nil
            case .pending, .downloading, .paused: return true
            case .failed: return false
            }
        }
    }

    func add(request: PackageManifest) -> PackageManifest {
        logger.info("adding download request \(request.id) - \(request.package.software.name)")
        manifests.removeAll { $0.id == request.id }
        manifests.append(request)
        return request
    }

    func suspend(request: PackageManifest) {
        guard manifests.contains(request), attempts[request.id]?.finishing != true else { return }
        logger.info("suspending download request id: \(request.id)")
        DiggerManager.shared.stopTask(for: request.url)
        request.state.resetIfNotCompleted()
        refreshRunningTaskCount()
        saveManifests()
    }

    func resume(request: PackageManifest) {
        logger.info("resuming download request id: \(request.id)")
        guard manifests.contains(request), attempts[request.id]?.finishing != true else { return }
        request.state.start()
        if attempts[request.id] != nil {
            DiggerManager.shared.startTask(for: request.url)
            saveManifests()
            return
        }

        let attempt = Attempt()
        attempts[request.id] = attempt
        DiggerManager.shared.download(with: request.url)
            .speed { speedBytes in
                Task { @MainActor in
                    guard self.attempts[request.id]?.id == attempt.id, self.attempts[request.id]?.finishing == false,
                          request.state.status == .downloading || request.state.status == .pending else { return }
                    let wasDownloading = request.state.status == .downloading
                    var newState = request.state
                    newState.status = .downloading
                    newState.speed = Self.speedFormatter.string(fromByteCount: Int64(speedBytes))
                    request.state = newState
                    if !wasDownloading {
                        self.refreshRunningTaskCount()
                    }
                }
            }
            .progress { progress in
                Task { @MainActor in
                    guard self.attempts[request.id]?.id == attempt.id, self.attempts[request.id]?.finishing == false,
                          request.state.status == .downloading || request.state.status == .pending else { return }
                    let now = CFAbsoluteTimeGetCurrent()
                    let fraction = progress.fractionCompleted
                    let last = self.lastProgressUpdates[request.id] ?? 0
                    guard fraction >= 1.0 || (now - last) >= 0.2 else { return }
                    self.lastProgressUpdates[request.id] = now

                    let wasDownloading = request.state.status == .downloading
                    var newState = request.state
                    newState.status = .downloading
                    newState.percent = fraction
                    request.state = newState
                    if !wasDownloading {
                        self.refreshRunningTaskCount()
                    }
                }
            }
            .completion { completion in
                Task { @MainActor in
                    guard self.attempts[request.id]?.id == attempt.id, self.attempts[request.id]?.finishing == false else { return }
                    self.attempts[request.id]?.finishing = true
                    do {
                        let url: URL
                        switch completion {
                        case let .success(file): url = file
                        case let .failure(error): throw error
                        }
                        try await self.finalize(manifest: request, preparedContentAt: url, attempt: attempt.id)
                        guard self.attempts[request.id]?.id == attempt.id else { return }
                        request.state.complete()
                        #if os(iOS)
                            SharedIPAs.shared.refresh()
                        #endif
                    } catch {
                        guard self.attempts[request.id]?.id == attempt.id else { return }
                        let failure = error as NSError
                        if error is CancellationError || (failure.domain == NSURLErrorDomain && failure.code == NSURLErrorCancelled) {
                            request.state.resetIfNotCompleted()
                        } else {
                            request.state.error = error.localizedDescription
                        }
                    }
                    self.attempts.removeValue(forKey: request.id)
                    self.lastProgressUpdates.removeValue(forKey: request.id)
                    self.refreshRunningTaskCount()
                    self.saveManifests()
                }
            }
        DiggerManager.shared.startTask(for: request.url)
        saveManifests()
    }

    private func finalize(manifest: PackageManifest, preparedContentAt downloadedFile: URL, attempt: UUID) async throws {
        // Verify the main bundle identity and platform before signature injection.
        try StorePackageValidator.validate(at: downloadedFile, package: manifest.package)
        try? FileManager.default.createDirectory(
            at: manifest.targetLocation.deletingLastPathComponent(),
            withIntermediateDirectories: true,
        )
        try? FileManager.default.removeItem(at: manifest.targetLocation)

        let tempFile = manifest.targetLocation
            .deletingLastPathComponent()
            .appendingPathComponent(".\(attempt.uuidString).unsigned")
        try? FileManager.default.removeItem(at: tempFile)

        logger.info("preparing signature: \(manifest.id)")
        try FileManager.default.moveItem(at: downloadedFile, to: tempFile)
        defer { try? FileManager.default.removeItem(at: tempFile) }

        logger.info("injecting signatures: \(manifest.id)")
        try await SignatureInjector.inject(
            sinfs: manifest.signatures,
            iTunesMetadata: manifest.iTunesMetadata,
            into: tempFile.path,
        )

        guard attempts[manifest.id]?.id == attempt else { throw CancellationError() }
        logger.info("moving finalized file: \(manifest.id)")
        try FileManager.default.moveItem(at: tempFile, to: manifest.targetLocation)
    }

    private func invalidate(_ request: PackageManifest) {
        let active = attempts.removeValue(forKey: request.id)
        lastProgressUpdates.removeValue(forKey: request.id)
        request.state.resetIfNotCompleted()
        if active?.finishing == false { DiggerManager.shared.cancelTask(for: request.url) }
    }

    func delete(request: PackageManifest) {
        logger.info("deleting download request id: \(request.id)")
        invalidate(request)
        request.delete()
        manifests.removeAll(where: { $0.id == request.id })
        #if os(iOS)
            SharedIPAs.shared.refresh()
        #endif
        refreshRunningTaskCount()
    }

    func restart(request: PackageManifest) {
        logger.info("restarting download request id: \(request.id)")
        invalidate(request)
        request.delete()
        request.state = .init()
        #if os(iOS)
            SharedIPAs.shared.refresh()
        #endif
        resume(request: request)
    }

    func removeAll() {
        libraryGeneration = UUID()
        for request in manifests {
            invalidate(request)
            request.delete()
        }
        manifests.removeAll()
        #if os(iOS)
            SharedIPAs.shared.refresh()
        #endif
        refreshRunningTaskCount()
    }
}
