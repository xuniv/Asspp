import Foundation

private final class UpdateDeviceDouble: IPAUpdateDevice {
    typealias Version = IPAUpdate.Version

    var installedVersions: [Version?]
    var failure: IPAUpdateError?
    var cancelDuringTransfer = false
    var path: String?
    var closed = 0
    var removed = 0
    var upgrades = 0
    var installs = 0
    var bytes = Data()
    var writes = 0

    init(_ versions: [Version?]) {
        installedVersions = versions
    }

    func installed(_ bundleID: String) throws -> Version? {
        precondition(bundleID == "example.app")
        return installedVersions.removeFirst()
    }

    func open(_ path: String) {
        precondition(self.path == nil && path.hasPrefix("PublicStaging/Asspp-") && path.hasSuffix(".ipa"))
        self.path = path
    }

    func write(_ data: Data) throws {
        precondition(closed == 0 && data.count <= IPAUpdate.chunkSize)
        if failure == .staging { throw IPAUpdateError.staging }
        if cancelDuringTransfer { throw CancellationError() }
        writes += 1
        bytes.append(data)
    }

    func close() { closed += 1 }

    func submit(_ action: IPAUpdate.Action, path: String, bundleID: String) throws {
        precondition(closed == 1 && path == self.path && bundleID == "example.app")
        if action == .upgrade { upgrades += 1 } else { installs += 1 }
        if failure == .rejected { throw IPAUpdateError.rejected }
    }

    func removeStagingFile(_ path: String) {
        precondition(closed == 1 && path == self.path)
        removed += 1
    }
}

func checkIPAUpdates(in directory: URL) throws {
    typealias Version = IPAUpdate.Version
    let old = Version(version: "1.9", build: "116")
    let target = Version(version: "1.10", build: "2")
    let newer = Version(version: "1.11", build: "1")
    precondition(target.isNewer(than: old))
    precondition(!old.isNewer(than: target))
    precondition(!target.isNewer(than: target))
    precondition(Version(version: "1.10.0", build: "3").isNewer(than: target))
    precondition(!Version(version: nil, build: "1").isNewer(than: target))
    precondition(IPAUpdate.productURL(id: 123, country: "KR")?.absoluteString == "https://apps.apple.com/kr/app/id123")
    precondition(IPAUpdate.productURL(id: 123, country: "//")?.absoluteString == "https://apps.apple.com/app/id123")
    precondition(IPAUpdate.productURL(id: 0, country: nil) == nil)

    let metadata = try InstallationProtocol.importedMetadata([
        "CFBundleIdentifier": "example.app", "CFBundleVersion": "2", "CFBundleShortVersionString": "1.10",
        "CFBundleSupportedPlatforms": ["iPhoneOS"],
    ])
    let file = directory.appendingPathComponent("update.ipa")
    let bytes = Data(repeating: 42, count: 2 * IPAUpdate.chunkSize + 7)
    try bytes.write(to: file)

    let success = UpdateDeviceDouble([old, old, target])
    var events: [IPAUpdate.Stage] = []
    try IPAUpdate.run(file: file, metadata: metadata, device: success) { events.append($0) }
    precondition(success.writes >= 3 && success.bytes == bytes && success.upgrades == 1 && success.removed == 1)
    precondition(events.first == .checking && events.contains(.transferring(100)))
    precondition(events.suffix(3) == [.upgrading, .verifying, .completed])

    let first = UpdateDeviceDouble([nil, nil, target])
    events = []
    try IPAUpdate.run(file: file, metadata: metadata, device: first, intent: .installOrUpdate) { events.append($0) }
    precondition(first.bytes == bytes && first.installs == 1 && first.upgrades == 0 && first.removed == 1)
    precondition(events.suffix(3) == [.installing, .verifying, .completed])
    let upgrade = UpdateDeviceDouble([old, old, target])
    try IPAUpdate.run(file: file, metadata: metadata, device: upgrade, intent: .installOrUpdate) { _ in }
    precondition(upgrade.installs == 0 && upgrade.upgrades == 1 && upgrade.removed == 1)

    func expect(_ error: IPAUpdateError, _ versions: [Version?], uploads: Int = 0, upgrades: Int = 0,
                installs: Int = 0, intent: IPAUpdate.Intent = .updateOnly) throws {
        let device = UpdateDeviceDouble(versions)
        device.failure = error
        do {
            try IPAUpdate.run(file: file, metadata: metadata, device: device, intent: intent) { precondition($0 != .completed) }
            fatalError("An unsafe or unverified update was accepted")
        } catch let failure as IPAUpdateError { precondition(error == failure) }
        precondition(device.closed == uploads && device.removed == uploads && device.upgrades == upgrades && device.installs == installs)
    }

    try expect(.notInstalled, [nil])
    try expect(.notNewer, [newer], intent: .installOrUpdate)
    try expect(.installationChanged, [nil, old], uploads: 1, intent: .installOrUpdate)
    try expect(.notInstalled, [old, nil], uploads: 1, intent: .installOrUpdate)
    try expect(.rejected, [nil, nil], uploads: 1, installs: 1, intent: .installOrUpdate)
    try expect(.unconfirmed, [nil, nil, nil], uploads: 1, installs: 1, intent: .installOrUpdate)
    try expect(.notNewer, [target])
    try expect(.notNewer, [newer])
    try expect(.staging, [old], uploads: 1)
    try expect(.notNewer, [old, newer], uploads: 1)
    try expect(.notInstalled, [old, nil], uploads: 1)
    try expect(.rejected, [old, old], uploads: 1, upgrades: 1)
    try expect(.unconfirmed, [old, old, old], uploads: 1, upgrades: 1)
    try expect(.unconfirmed, [old, old, nil], uploads: 1, upgrades: 1)
    try expect(.unconfirmed, [old, old, Version(version: "1.9", build: "2")], uploads: 1, upgrades: 1)

    let cancelled = UpdateDeviceDouble([old])
    cancelled.cancelDuringTransfer = true
    do {
        try IPAUpdate.run(file: file, metadata: metadata, device: cancelled) { _ in }
        fatalError("Cancellation ignored")
    } catch is CancellationError {}
    precondition(cancelled.closed == 1 && cancelled.removed == 1 && cancelled.upgrades == 0)
    let original = try Data(contentsOf: file)
    precondition(original == bytes)
    print("Paired IPA install and in-place update, version guards, transfer cleanup and build verification checks passed.")
}
