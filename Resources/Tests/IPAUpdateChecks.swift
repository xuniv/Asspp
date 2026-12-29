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
    var receivedMetadata: Data?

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

    func submit(_ action: IPAUpdate.Action, path: String, bundleID: String, storeMetadata: Data?) throws {
        precondition(closed == 1 && path == self.path && bundleID == "example.app")
        receivedMetadata = storeMetadata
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
                installs: Int = 0, intent: IPAUpdate.Intent = .updateOnly, source: StorePurchase.Source? = nil) throws {
        let device = UpdateDeviceDouble(versions)
        device.failure = error
        do {
            try IPAUpdate.run(file: file, metadata: metadata, device: device, intent: intent, source: source) { precondition($0 != .completed) }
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

    // Synthetic authenticated downloads. The submitted option is separate
    // from the original IPA and the current Media & Purchases login.
    let dsid: UInt64 = 9_876_543_210
    let date = Date(timeIntervalSince1970: 1_750_000_000)
    let fields: [String: Any] = [
        "softwareVersionBundleId": "example.app", "itemId": "123", "softwareVersionExternalIdentifier": 654,
        "apple-id": "test@example.invalid", "purchaseDate": date, "bundleVersion": "2",
        "passwordToken": "discard", "cookies": ["discard"], "downloadURL": "discard",
        "authenticationToken": "discard", "unknown": ["password": "discard"],
    ]
    func source(_ changes: [String: Any] = [:], format: PropertyListSerialization.PropertyListFormat = .binary) throws -> StorePurchase.Source {
        let data = try PropertyListSerialization.data(fromPropertyList: fields.merging(changes) { _, new in new },
                                                      format: format, options: 0)
        return .init(metadata: data, bundleID: "example.app", itemID: 123, email: "test@example.invalid",
                     appleID: "test@example.invalid", dsid: String(dsid), storefront: "143466", downloaded: Date())
    }
    let download = try source()
    guard let purchase = try StorePurchase.prepare(download, for: metadata),
          let record = StorePurchase.dictionary(purchase.data),
          let downloadInfo = record[StorePurchase.infoKey] as? [String: Any],
          let purchaser = downloadInfo["accountInfo"] as? [String: Any],
          let verified = StorePurchase.Record.read(purchase.data)
    else { fatalError("Missing Store purchase metadata") }
    precondition(purchase.data.starts(with: Data("bplist00".utf8)))
    precondition(record["itemId"] as? Int == 123 && record["purchaseDate"] as? Date == date)
    precondition(downloadInfo["purchaseDate"] as? String == ISO8601DateFormatter().string(from: date))
    precondition(purchaser["AccountStoreFront"] as? String == "143466")
    precondition(purchaser["AppleID"] as? String == "test@example.invalid")
    for name in ["DSPersonID", "DownloaderID", "PurchaserID"] { precondition(purchaser[name] as? UInt64 == dsid) }
    for name in ["DSPersonID", "downloader-id", "purchaser-id"] { precondition(record[name] as? UInt64 == dsid) }
    precondition(verified.itemID == 123 && verified.accountID == dsid && verified.versionID == 654)
    precondition(purchase.data.range(of: Data("discard".utf8)) == nil)
    precondition(StorePurchase.number(true) == nil && StorePurchase.number(-1) == nil)
    precondition(StorePurchase.Record.read(Data(repeating: 0, count: StorePurchase.limit + 1)) == nil)
    var wrongVersion = download
    wrongVersion.externalVersionID = "655"
    do {
        _ = try StorePurchase.prepare(wrongVersion, for: metadata)
        fatalError("A mismatched historical build was accepted")
    } catch IPAUpdateError.purchaseMismatch {}
    let xml = try source(format: .xml)
    let fromXML = try StorePurchase.prepare(xml, for: metadata)
    precondition(fromXML?.versionID == 654)
    for changes: [String: Any] in [["itemId": 999], ["softwareVersionBundleId": "another.app"],
                                   ["DSPersonID": 43], ["apple-id": "other@example.invalid"],
                                   [StorePurchase.infoKey: ["accountInfo": ["PurchaserID": 42]]],
                                   [StorePurchase.infoKey: ["accountInfo": ["AccountStoreFront": "143441-1,29"]]],
                                   ["enterpriseInstallURL": "discard"]] {
        do {
            _ = try StorePurchase.prepare(source(changes), for: metadata)
            fatalError("Mismatched purchase accepted")
        } catch IPAUpdateError.purchaseMismatch {}
    }

    let linked = Version(version: target.version, build: target.build, record: verified)
    let ota = Version(version: target.version, build: target.build,
                      record: .init(itemID: nil, accountID: nil, versionID: nil, hasDownloadInfo: false, manifestInstall: true))
    let conflict = Version(version: target.version, build: target.build,
                           record: .init(itemID: 123, accountID: 777, versionID: 654, hasDownloadInfo: true, manifestInstall: false))
    let inspect = UpdateDeviceDouble([ota, target, linked, conflict])
    for status in [StorePurchase.Status.manifest, .unknown, .present, .mismatch] {
        let result = try IPAUpdate.run(file: file, metadata: metadata, device: inspect, intent: .checkRecord, source: download) { _ in }
        precondition(result.status == status && result.canRestore == (status == .manifest || status == .unknown))
    }
    precondition(inspect.path == nil && inspect.installs == 0 && inspect.upgrades == 0)
    for (intent, before): (IPAUpdate.Intent, Version?) in [(.installOrUpdate, nil), (.updateOnly, old), (.restoreRecord, ota)] {
        let service = UpdateDeviceDouble([before, before, linked])
        let result = try IPAUpdate.run(file: file, metadata: metadata, device: service, intent: intent, source: download) { _ in }
        precondition(result.status == .present && !result.canRestore && service.bytes == bytes)
        precondition(service.installs == (before == nil ? 1 : 0) && service.upgrades == (before == nil ? 0 : 1))
        precondition(service.removed == 1 && service.receivedMetadata.flatMap(StorePurchase.Record.read) == verified)
    }
    let unresolved = UpdateDeviceDouble([ota, ota, target])
    let report = try IPAUpdate.run(file: file, metadata: metadata, device: unresolved, intent: .restoreRecord, source: download) { _ in }
    precondition(report.status == .unknown)
    precondition(first.receivedMetadata == nil && success.receivedMetadata == nil)
    try expect(.purchaseMismatch, [target], intent: .restoreRecord)
    try expect(.notInstalled, [nil], intent: .checkRecord)
    try expect(.notInstalled, [nil], intent: .restoreRecord, source: download)
    try expect(.alreadyLinked, [linked], intent: .restoreRecord, source: download)
    try expect(.recordConflict, [conflict], intent: .restoreRecord, source: download)
    try expect(.differentBuild, [newer], intent: .restoreRecord, source: download)
    try expect(.differentBuild, [old], intent: .restoreRecord, source: download)
    try expect(.differentBuild, [ota, newer], uploads: 1, intent: .restoreRecord, source: download)
    try expect(.alreadyLinked, [ota, linked], uploads: 1, intent: .restoreRecord, source: download)
    try expect(.recordConflict, [ota, conflict], uploads: 1, intent: .restoreRecord, source: download)
    try expect(.notNewer, [ota], intent: .installOrUpdate, source: download)
    print("Purchase metadata, record inspection, exact-build restore and account isolation checks passed.")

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
